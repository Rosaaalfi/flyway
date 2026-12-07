#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#ifdef _WIN32
#include <windows.h>
#include <process.h>
#else
#include <dirent.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

typedef struct {
    const uint8_t *data;
    int64_t len;
} flyway_slice;

#ifdef _WIN32
static int remove_windows(const wchar_t *path, unsigned depth) {
    if (depth > 128) {
        fputs("flyway: dist directory is nested too deeply\n", stderr);
        return 0;
    }

    DWORD attrs = GetFileAttributesW(path);
    if (attrs == INVALID_FILE_ATTRIBUTES) {
        DWORD error = GetLastError();
        if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND) return 1;
        fputs("flyway: cannot inspect dist entry\n", stderr);
        return 0;
    }
    if (attrs & FILE_ATTRIBUTE_REPARSE_POINT) {
        if (depth == 0) {
            fputs("flyway: refusing to clean a linked dist directory\n", stderr);
            return 0;
        }
        return (attrs & FILE_ATTRIBUTE_DIRECTORY) ? RemoveDirectoryW(path) != 0 :
                                                   DeleteFileW(path) != 0;
    }
    if (!(attrs & FILE_ATTRIBUTE_DIRECTORY)) {
        if (depth == 0) {
            fputs("flyway: dist exists but is not a directory\n", stderr);
            return 0;
        }
        return DeleteFileW(path) != 0;
    }

    size_t path_len = wcslen(path);
    if (path_len > 32000) {
        fputs("flyway: dist path is too long\n", stderr);
        return 0;
    }
    wchar_t *pattern = (wchar_t *)malloc((path_len + 3) * sizeof(wchar_t));
    if (!pattern) {
        perror("flyway: cannot allocate dist path");
        return 0;
    }
    wcscpy(pattern, path);
    if (path_len && pattern[path_len - 1] != L'\\' && pattern[path_len - 1] != L'/') {
        pattern[path_len++] = L'\\';
    }
    pattern[path_len++] = L'*';
    pattern[path_len] = 0;

    WIN32_FIND_DATAW entry;
    HANDLE search = FindFirstFileW(pattern, &entry);
    free(pattern);
    if (search == INVALID_HANDLE_VALUE) {
        fputs("flyway: cannot list dist directory\n", stderr);
        return 0;
    }

    int ok = 1;
    do {
        if (!wcscmp(entry.cFileName, L".") || !wcscmp(entry.cFileName, L"..")) continue;
        size_t name_len = wcslen(entry.cFileName);
        wchar_t *child = (wchar_t *)malloc((path_len + name_len + 2) * sizeof(wchar_t));
        if (!child) {
            perror("flyway: cannot allocate dist path");
            ok = 0;
            break;
        }
        wcscpy(child, path);
        size_t child_len = wcslen(child);
        if (child_len && child[child_len - 1] != L'\\' && child[child_len - 1] != L'/') {
            child[child_len++] = L'\\';
        }
        wcscpy(child + child_len, entry.cFileName);
        if (!remove_windows(child, depth + 1)) ok = 0;
        free(child);
    } while (FindNextFileW(search, &entry));
    if (GetLastError() != ERROR_NO_MORE_FILES) ok = 0;
    FindClose(search);
    if (!ok) return 0;
    return RemoveDirectoryW(path) != 0;
}

int32_t flyway_clean_dist(void) {
    return remove_windows(L"dist", 0) ? 0 : 1;
}
#else
static int remove_posix(const char *path, unsigned depth) {
    if (depth > 128) {
        fputs("flyway: dist directory is nested too deeply\n", stderr);
        return 0;
    }
    struct stat info;
    if (lstat(path, &info) == -1) {
        if (errno == ENOENT) return 1;
        perror("flyway: cannot inspect dist entry");
        return 0;
    }
    if (!S_ISDIR(info.st_mode)) {
        if (depth == 0) {
            fputs(S_ISLNK(info.st_mode) ?
                  "flyway: refusing to clean a linked dist directory\n" :
                  "flyway: dist exists but is not a directory\n", stderr);
            return 0;
        }
        if (unlink(path) == -1) {
            perror("flyway: cannot remove dist entry");
            return 0;
        }
        return 1;
    }

    DIR *dir = opendir(path);
    if (!dir) {
        perror("flyway: cannot list dist directory");
        return 0;
    }
    int ok = 1;
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        size_t size = strlen(path) + strlen(entry->d_name) + 2;
        char *child = (char *)malloc(size);
        if (!child) {
            perror("flyway: cannot allocate dist path");
            ok = 0;
            break;
        }
        snprintf(child, size, "%s/%s", path, entry->d_name);
        if (!remove_posix(child, depth + 1)) ok = 0;
        free(child);
        if (!ok) break;
    }
    if (closedir(dir) == -1) ok = 0;
    if (!ok) return 0;
    if (rmdir(path) == -1) {
        perror("flyway: cannot remove dist directory");
        return 0;
    }
    return 1;
}

int32_t flyway_clean_dist(void) {
    return remove_posix("dist", 0) ? 0 : 1;
}
#endif

int32_t flyway_exec(flyway_slice packed_args) {
    if (!packed_args.data || packed_args.len < 2 ||
        packed_args.data[packed_args.len - 1] != 0) {
        fputs("flyway: invalid process arguments\n", stderr);
        return 2;
    }

    size_t argc = 0;
    for (int64_t i = 0; i < packed_args.len; i++) {
        if (packed_args.data[i] == 0) argc++;
    }
    if (argc == 0 || argc > (size_t)-1 / sizeof(char *) - 1) {
        fputs("flyway: invalid process arguments\n", stderr);
        return 2;
    }

    char **argv = (char **)malloc((argc + 1) * sizeof(char *));
    if (!argv) {
        perror("flyway: cannot allocate process arguments");
        return 127;
    }
    size_t arg = 0;
    argv[arg++] = (char *)packed_args.data;
    for (int64_t i = 1; i < packed_args.len; i++) {
        if (packed_args.data[i - 1] == 0) {
            argv[arg++] = (char *)packed_args.data + i;
        }
    }
    argv[argc] = NULL;

#ifdef _WIN32
    int result = _spawnvp(_P_WAIT, argv[0], (const char *const *)argv);
    if (result == -1) {
        perror("flyway: cannot start goose");
        result = 127;
    }
#else
    pid_t child = fork();
    if (child == -1) {
        perror("flyway: cannot start goose");
        free(argv);
        return 127;
    }
    if (child == 0) {
        execvp(argv[0], argv);
        perror("flyway: cannot start goose");
        _exit(127);
    }
    int status;
    while (waitpid(child, &status, 0) == -1) {
        if (errno != EINTR) {
            perror("flyway: cannot wait for goose");
            free(argv);
            return 127;
        }
    }
    result = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
#endif
    free(argv);
    return result;
}
