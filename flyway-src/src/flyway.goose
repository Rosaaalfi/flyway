import os;
import std;

extern fn flyway_exec(args: const u8[:]) -> i32;
extern fn flyway_exec_capture(args: const u8[:], output_path: const u8[:]) -> i32;
extern fn flyway_clean_dist() -> i32;

fn fail(message: const u8[:]) {
    write_stderr(str("flyway: ", message, "\n"));
    exit(1);
}

fn valid_name(name: const u8[:]) -> bool {
    if name.len == 0 { return false; }
    for c in name {
        if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
             (c >= '0' && c <= '9') || c == '_' || c == '-') {
            return false;
        }
    }
    return true;
}

fn valid_package_name(name: const u8[:]) -> bool {
    if name.len == 0 { return false; }
    for i in 0..name.len {
        let c = name[i];
        if i == 0 {
            if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_') {
                return false;
            }
        } else if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '_') {
            return false;
        }
    }
    return true;
}

fn valid_source(source: const u8[:]) -> bool {
    if source.len == 0 || find(source, "\"") >= 0 ||
       find(source, "\\") >= 0 || find(source, " ") >= 0 ||
       find(source, "\t") >= 0 || find(source, "\n") >= 0 ||
       find(source, "\r") >= 0 {
        return false;
    }
    if source == "." || source == ".." || starts_with(source, "./") ||
       starts_with(source, "../") || starts_with(source, "/") ||
       (source.len >= 3 && source[1] == ':') {
        return true;
    }
    let at = find(source, "@");
    return at > 0 && at + 1 < source.len;
}

fn requirements(manifest: const u8[:], locked: u8[>..]&, include_dev: bool) -> u8[>..] {
    var imports: u8[>..] = [];
    var in_require = false;
    var in_dev_require = false;
    each_split(manifest, '\n') {
        let line = trim(it);
        if line == "require (" {
            if in_require || in_dev_require { fail("nested dependency block in flyway.gm"); }
            in_require = true;
        } else if line == "dev-require (" {
            if in_require || in_dev_require { fail("nested dependency block in flyway.gm"); }
            in_dev_require = true;
        } else if line == ")" {
            if !in_require && !in_dev_require { fail("unexpected ')' in flyway.gm"); }
            in_require = false;
            in_dev_require = false;
        } else if (in_require || in_dev_require) && line.len > 0 {
            let quote = find(line, "\"");
            if quote <= 0 { fail(str("invalid dependency in flyway.gm: ", line)); }
            let rest = line[quote + 1..];
            let closing_quote = find(rest, "\"");
            if closing_quote < 0 {
                fail(str("invalid dependency in flyway.gm: ", line));
            }
            let name = trim(line[..quote]);
            let source = rest[..closing_quote];
            if trim(rest[closing_quote + 1..]).len > 0 {
                fail(str("invalid dependency in flyway.gm: ", line));
            }
            if !valid_package_name(name) || !valid_source(source) {
                fail(str("invalid dependency in flyway.gm: ", line));
            }
            let entry = str(name, " \"", source, "\"\n");
            if find(locked, str(name, " \"")) >= 0 {
                if find(locked, entry) < 0 {
                    fail(str("conflicting dependency sources in flyway.gm: ", name));
                }
            } else {
                locked.append(entry);
            }
            if in_require || include_dev {
                let declaration = str("import ", name, " from \"", source, "\";\n");
                if find(imports, str("import ", name, " from ")) >= 0 {
                    if find(imports, declaration) < 0 {
                        fail(str("conflicting dependency sources in flyway.gm: ", name));
                    }
                } else {
                    imports.append(declaration);
                }
            }
        }
    };
    if in_require || in_dev_require { fail("unclosed dependency block in flyway.gm"); }
    return imports;
}

fn update_lockfile(locked: const u8[:], allow_update: bool) {
    var expected: u8[>..] = [];
    expected.append("flyway-lock 1\n");
    expected.append(locked);
    var current: u8[>..] = [];
    if file_exists("flyway.lock") {
        if !read_file("flyway.lock", current) { fail("cannot read flyway.lock"); }
        if current == expected { return; }
        if !allow_update { fail("flyway.lock does not match flyway.gm; run flyway update"); }
    }
    if !write_file_atomic("flyway.lock", expected) { fail("cannot write flyway.lock"); }
    print("updated flyway.lock");
}

fn has_dependency(manifest: const u8[:], name: const u8[:], dev: bool) -> bool {
    var in_dependencies = false;
    var found = false;
    each_split(manifest, '\n') {
        let line = trim(it);
        if line == (if dev { "dev-require (" } else { "require (" }) {
            in_dependencies = true;
        } else if line == (if dev { "require (" } else { "dev-require (" }) {
            in_dependencies = false;
        } else if line == ")" {
            in_dependencies = false;
        } else if in_dependencies {
            let quote = find(line, "\"");
            if quote > 0 && trim(line[..quote]) == name { found = true; }
        }
    };
    return found;
}

fn commit_manifest(manifest: const u8[:]) {
    var locked: u8[>..] = [];
    requirements(manifest, locked, true);
    if !write_file_atomic("flyway.gm", manifest) { fail("cannot write flyway.gm"); }
    update_lockfile(locked, true);
}

fn append_dependency(name: const u8[:], source: const u8[:], dev: bool) {
    var manifest: u8[>..] = [];
    if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
    var updated: u8[>..] = [];
    updated.append(manifest);
    if manifest.len > 0 && manifest[manifest.len - 1] != '\n' { updated.push('\n'); }
    updated.append(if dev { "\ndev-require (\n    " } else { "\nrequire (\n    " });
    updated.append(str(name, " \"", source, "\"\n)\n"));
    commit_manifest(updated);
}

fn add_dependency(name: const u8[:], source: const u8[:], dev: bool) {
    if !valid_package_name(name) || !valid_source(source) {
        fail("usage: flyway add <package-name> <source> [--dev]");
    }
    var manifest: u8[>..] = [];
    if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
    if has_dependency(manifest, name, false) || has_dependency(manifest, name, true) {
        fail(str("dependency already exists: ", name));
    }
    append_dependency(name, source, dev);
    print("added ", name, if dev { " as a dev dependency" } else { "" });
}

fn promote_dependency(name: const u8[:], source: const u8[:]) {
    append_dependency(name, source, false);
    print("promoted ", name, " from dev-require to require");
}

fn remove_dependency(name: const u8[:], dev: bool) {
    if !valid_package_name(name) { fail("usage: flyway remove <package-name> [--dev]"); }
    var manifest: u8[>..] = [];
    if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
    var updated: u8[>..] = [];
    var in_selected = false;
    var found = false;
    each_split(manifest, '\n') {
        let line = trim(it);
        if line == (if dev { "dev-require (" } else { "require (" }) {
            in_selected = true;
            updated.append(it);
            updated.push('\n');
        } else if line == ")" {
            in_selected = false;
            updated.append(it);
            updated.push('\n');
        } else if in_selected {
            let quote = find(line, "\"");
            if quote > 0 && trim(line[..quote]) == name {
                found = true;
            } else {
                updated.append(it);
                updated.push('\n');
            }
        } else {
            updated.append(it);
            updated.push('\n');
        }
    };
    if !found { fail(str("dependency not found: ", name)); }
    commit_manifest(updated);
    print("removed ", name, if dev { " from dev-require" } else { "" });
}

fn append_without_bom(out: u8[>..]&, source: const u8[:]) {
    if source.len >= 3 && source[0] == 0xEF && source[1] == 0xBB && source[2] == 0xBF {
        out.append(source[3..]);
    } else {
        out.append(source);
    }
}

fn add_arg(args: u8[>..]&, value: const u8[:]) {
    args.append(value);
    args.push(0);
}

fn clear_generated(path: const u8[:], marker: const u8[:]) {
    if file_exists(path) {
        var content: u8[>..] = [];
        if !read_file(path, content) || !starts_with(content, marker) {
            fail(str(path, " already exists; refusing to overwrite it"));
        }
        if !delete_file(path) { fail(str("cannot remove stale ", path)); }
    }
}

fn write_generated_root(target: const u8[:], imports: const u8[:]) {
    let generated = "src/.flyway-root.goose";
    let generated_sidecar = "src/.flyway-root.build";
    clear_generated(generated, "// flyway-generated-root\n");
    clear_generated(generated_sidecar, "// flyway-generated-root-sidecar\n");

    var source: u8[>..] = [];
    if target.len > 0 && !read_file(str("src/", target, ".goose"), source) {
        fail(str("cannot read src/", target, ".goose"));
    }
    var source_sidecar: u8[>..] = [];
    if target.len > 0 { source_sidecar.append(str("src/", target, ".build")); }
    var sidecar: u8[>..] = [];
    if source_sidecar.len > 0 && file_exists(source_sidecar) &&
       !read_file(source_sidecar, sidecar) {
        fail(str("cannot read ", source_sidecar));
    }

    var root: u8[>..] = [];
    root.append("// flyway-generated-root\n");
    root.append(imports);
    append_without_bom(root, source);
    if !write_file(generated, root) { fail(str("cannot write ", generated)); }

    if sidecar.len > 0 {
        var generated_content: u8[>..] = [];
        generated_content.append("// flyway-generated-root-sidecar\n");
        append_without_bom(generated_content, sidecar);
        if !write_file(generated_sidecar, generated_content) {
            fail(str("cannot write ", generated_sidecar));
        }
    }
}

fn exec_captured(command: const u8[:], output: u8[>..]&) -> i32 {
    let path = "src/.flyway-process-output";
    let marker = "// flyway-generated-process-output\n";
    clear_generated(path, marker);
    if !write_file(path, marker) { fail(str("cannot write ", path)); }
    let result = flyway_exec_capture(command, path);
    var contents: u8[>..] = [];
    if !read_file(path, contents) || !starts_with(contents, marker) {
        fail(str("cannot read captured output from ", path));
    }
    output.append(contents[marker.len..]);
    if !delete_file(path) { fail(str("cannot remove ", path)); }
    return result;
}

fn add_missing_dependencies(output: const u8[:]) -> bool {
    var awaiting_import = false;
    var added = false;
    each_split(output, '\n') {
        let line = trim(it);
        if find(line, "needs the package ") >= 0 {
            awaiting_import = true;
        } else if awaiting_import && starts_with(line, "import ") {
            let name_end = find(line, " from ");
            let quote = find(line, "\"");
            if name_end > 7 && quote > name_end {
                let rest = line[quote + 1..];
                let closing_quote = find(rest, "\"");
                if closing_quote > 0 && trim(rest[closing_quote + 1..]) == ";" {
                    let name = line[7..name_end];
                    let source = rest[..closing_quote];
                    if !valid_package_name(name) || !valid_source(source) {
                        fail("Goose suggested an invalid dependency declaration");
                    }
                    var manifest: u8[>..] = [];
                    if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
                    if !has_dependency(manifest, name, false) {
                        if has_dependency(manifest, name, true) {
                            promote_dependency(name, source);
                            added = true;
                        } else {
                            add_dependency(name, source, false);
                            added = true;
                        }
                    }
                }
            }
            awaiting_import = false;
        }
    };
    return added;
}

fn current_imports(include_dev: bool) -> u8[>..] {
    var manifest: u8[>..] = [];
    if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
    var locked: u8[>..] = [];
    let imports = requirements(manifest, locked, include_dev);
    update_lockfile(locked, false);
    return imports;
}

fn verify_goose_version(manifest: const u8[:]) {
    var required: u8[>..] = [];
    each_split(manifest, '\n') {
        let line = trim(it);
        if starts_with(line, "goose ") {
            let value = trim(line[6..]);
            if value.len < 3 || value[0] != '"' || value[value.len - 1] != '"' {
                fail("invalid goose version in flyway.gm; expected goose \"version\"");
            }
            if required.len > 0 { fail("duplicate goose version in flyway.gm"); }
            required.append(value[1..value.len - 1]);
        }
    };
    if required.len == 0 { return; }

    var command: u8[>..] = [];
    add_arg(command, "goose");
    add_arg(command, "--version");
    var output: u8[>..] = [];
    let result = exec_captured(command, output);
    if result != 0 { fail("cannot read Goose compiler version; make sure goose is on PATH"); }
    let version_line = trim(output);
    if !starts_with(version_line, "goose ") {
        fail("unexpected output from goose --version");
    }
    let reported = trim(version_line[6..]);
    let end = find(reported, " ");
    let actual = if end < 0 { reported } else { reported[..end] };
    if actual != required {
        fail(str("project requires Goose ", required, " but PATH provides ", actual));
    }
}

fn print_tree() {
    var lock: u8[>..] = [];
    if !read_file("flyway.lock", lock) { fail("cannot read flyway.lock"); }
    print("dependency sources in flyway.lock:\n");
    each_split(lock, '\n') {
        if it.len > 0 && it != "flyway-lock 1" { print("  ", it); }
    };
}

fn create_project(dir: const u8[:], name: const u8[:], create_dir: bool) {
    if !valid_name(name) { fail("project name may contain only letters, numbers, '_' and '-'"); }
    if create_dir {
        var entries: u8[>..] = [];
        if list_dir(dir, entries) { fail(str("directory already exists: ", dir)); }
        if !make_dir(dir) { fail(str("cannot create directory ", dir)); }
    }
    if file_exists(str(dir, "/flyway.gm")) { fail("flyway.gm already exists"); }
    if file_exists(str(dir, "/src/main.goose")) { fail(str(dir, "/src/main.goose already exists")); }
    if !make_dir(str(dir, "/src")) { fail(str("cannot create ", dir, "/src")); }
    let manifest = str("project \"", name, "\"\ndescription \"A Goose application\"\nversion \"0.1.0\"\ngoose \"v2026.5\"\n");
    let source = str("import std;\n\nfn main() {\n    print(\"Hello from ", name, "!\");\n}\n");
    if !write_file(str(dir, "/flyway.gm"), manifest) ||
       !write_file(str(dir, "/src/main.goose"), source) ||
       (!file_exists(str(dir, "/.gitignore")) &&
        !write_file(str(dir, "/.gitignore"),
                    "dist/\nsrc/.flyway-root.goose\nsrc/.flyway-root.build\nsrc/.flyway-process-output\n")) {
           fail(str("cannot write project files under ", dir));
       }
}

fn print_help() {
    print("Flyway - build and run Goose projects\n\n",
          "Commands:\n",
          "  new <name>       Create a project directory\n",
          "  init <name>      Initialize the current directory\n",
          "  add <name> <src> Add a package; --dev adds a dev dependency\n",
          "  remove <name>    Remove a package; --dev selects dev-require\n",
          "  fetch            Fetch dependencies, including dev-require\n",
          "  update           Refresh dependency refs\n",
          "  tree             List locked dependency sources\n",
          "  fmt [--check]    Format Goose source files\n",
          "  check [app]      Type-check app sources\n",
          "  build [app]      Build app sources\n",
          "  run [app]        Build and run an app\n",
          "  test [test]      Build and run *_test.goose programs\n",
          "  clean            Remove dist\n\n",
          "Options: --release, --update, --offline; run forwards args after --\n");
}

fn run_target(action: const u8[:], target: const u8[:], imports: const u8[:],
              release: bool, update: bool, offline: bool,
              run_args: const u8[:]) -> i32 {
    let output_dir = if release { "dist/release" } else { "dist/debug" };
    let should_run = action == "run" || action == "test";
    if (action == "build" || should_run) &&
       (!make_dir("dist") || !make_dir(output_dir) ||
        !make_dir(str(output_dir, "/build")) ||
        !make_dir(str(output_dir, "/dependencies")) ||
        !make_dir(str(output_dir, "/incremental"))) {
           fail(str("cannot create build directories under ", output_dir));
       }

    let generated = "src/.flyway-root.goose";
    let generated_sidecar = "src/.flyway-root.build";
    var imports_now: u8[>..] = [];
    imports_now.append(imports);
    write_generated_root(target, imports_now);

    var command: u8[>..] = [];
    add_arg(command, "goose");
    add_arg(command, if should_run { "build" } else { action });
    add_arg(command, generated);
    if update { add_arg(command, "--update"); }
    if offline { add_arg(command, "--offline"); }
    if action == "build" || should_run {
        if !release { add_arg(command, "--debug"); }
        add_arg(command, "-o");
        add_arg(command, str(output_dir, "/build/", target));
    }

    var result: i32 = 1;
    while true {
        var output: u8[>..] = [];
        result = exec_captured(command, output);
        if result == 0 {
            write_stdout(output);
            break;
        }
        if !add_missing_dependencies(output) {
            write_stderr(output);
            break;
        }
        var refreshed_imports: u8[>..] = current_imports(action == "test");
        imports_now = copy(refreshed_imports);
        write_generated_root(target, imports_now);
    }
    clear_generated(generated, "// flyway-generated-root\n");
    clear_generated(generated_sidecar, "// flyway-generated-root-sidecar\n");
    if should_run && result == 0 {
        var run_command: u8[>..] = [];
        add_arg(run_command, str(output_dir, "/build/", target));
        run_command.append(run_args);
        return flyway_exec(run_command);
    }
    return result;
}

fn main() {
    let args = args();
    if args.len < 2 {
        write_stderr("usage: flyway <new|init|add|remove|build|check|fetch|update|tree|fmt|run|test|clean> [arguments] [options]\n");
        exit(2);
    }
    if args[1] == "help" || args[1] == "--help" || args[1] == "-h" {
        print_help();
        return;
    }
    if args[1] == "version" || args[1] == "--version" {
        print("flyway 0.1.0");
        return;
    }
    let action = if args[1] == "update" { "fetch" } else { args[1] };
    let requested_update = args[1] == "update";
    if action == "new" || action == "init" {
        if args.len != 3 { fail(str("usage: flyway ", action, " <project-name>")); }
        create_project(if action == "new" { args[2] } else { "." }, args[2], action == "new");
        print("created ", args[2]);
        return;
    }
    if action == "add" {
        if args.len != 4 && args.len != 5 { fail("usage: flyway add <package-name> <source> [--dev]"); }
        let dev = args.len == 5 && args[4] == "--dev";
        if args.len == 5 && !dev { fail("expected --dev"); }
        add_dependency(args[2], args[3], dev);
        return;
    }
    if action == "remove" {
        if args.len != 3 && args.len != 4 { fail("usage: flyway remove <package-name> [--dev]"); }
        let dev = args.len == 4 && args[3] == "--dev";
        if args.len == 4 && !dev { fail("expected --dev"); }
        remove_dependency(args[2], dev);
        return;
    }
    if action == "clean" || (action == "build" && args.len >= 3 && args[2] == "clean") {
        if action == "build" && args.len != 3 { fail("build clean does not accept additional arguments"); }
        if action == "clean" && args.len != 2 { fail("clean does not accept additional arguments"); }
        if flyway_clean_dist() != 0 { fail("could not clean dist"); }
        print("cleaned dist");
        return;
    }
    if action == "fmt" {
        if args.len > 3 || (args.len == 3 && args[2] != "--check") {
            fail("usage: flyway fmt [--check]");
        }
        var manifest: u8[>..] = [];
        if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
        verify_goose_version(manifest);
        var command: u8[>..] = [];
        add_arg(command, "goose");
        add_arg(command, "format");
        if args.len == 3 { add_arg(command, "--check"); }
        add_arg(command, "src");
        exit(flyway_exec(command));
    }
    if action != "build" && action != "check" && action != "fetch" && action != "run" && action != "test" && action != "tree" {
        fail("unknown command; expected new, init, add, remove, build, check, fetch, update, tree, fmt, run, test, or clean");
    }

    var release = false;
    var update = requested_update;
    var offline = false;
    var after_separator = false;
    var selected: const u8[:] = "";
    var run_args: u8[>..]     = [];
    for i in 2..args.len {
        if after_separator {
            if action != "run" { fail("arguments after '--' are only valid with run"); }
            run_args.append(args[i]);
            run_args.push(0);
        } else if args[i] == "--" {
            after_separator = true;
        } else if args[i] == "--release" {
            release = true;
        } else if args[i] == "--update" {
            update = true;
        } else if args[i] == "--offline" {
            offline = true;
        } else if selected.len == 0 {
            selected = args[i];
        } else {
            fail("only one app name is supported");
        }
    }
    if action == "fetch" && selected.len > 0 { fail("fetch does not accept an app name"); }
    if action == "tree" && selected.len > 0 { fail("tree does not accept an app name"); }
    if action != "build" && action != "run" && action != "test" && release { fail("--release is only valid with build, run, or test"); }
    if selected.len > 0 && !valid_name(selected) {
        fail("app name may contain only letters, numbers, '_' and '-'");
    }

    var manifest: u8[>..] = [];
    if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
    if action != "tree" { verify_goose_version(manifest); }
    var locked: u8[>..] = [];
    let imports = requirements(manifest, locked, action == "test" || action == "fetch");
    update_lockfile(locked, update);

    if action == "tree" {
        print_tree();
        return;
    }

    if action == "fetch" {
        if !make_dir("src") { fail("cannot create src"); }
        let generated = "src/.flyway-root.goose";
        write_generated_root("", imports);
        var command: u8[>..] = [];
        add_arg(command, "goose");
        add_arg(command, "fetch");
        if update { add_arg(command, "--update"); }
        if offline { add_arg(command, "--offline"); }
        add_arg(command, generated);
        var fetch_result: i32 = 1;
        while true {
            var output: u8[>..] = [];
            fetch_result = exec_captured(command, output);
            if fetch_result == 0 {
                write_stdout(output);
                break;
            }
            if !add_missing_dependencies(output) {
                write_stderr(output);
                break;
            }
            write_generated_root("", current_imports(true));
        }
        if fetch_result != 0 { exit(fetch_result); }

        var check_command: u8[>..] = [];
        add_arg(check_command, "goose");
        add_arg(check_command, "check");
        add_arg(check_command, generated);
        if update { add_arg(check_command, "--update"); }
        if offline { add_arg(check_command, "--offline"); }
        var result = 1;
        while true {
            var output: u8[>..] = [];
            result = exec_captured(check_command, output);
            if result == 0 {
                write_stdout(output);
                break;
            }
            if !add_missing_dependencies(output) {
                write_stderr(output);
                break;
            }
            write_generated_root("", current_imports(true));
        }
        clear_generated(generated, "// flyway-generated-root\n");
        clear_generated("src/.flyway-root.build", "// flyway-generated-root-sidecar\n");
        if result != 0 { exit(result); }
        print(if update { "updated dependencies" } else { "fetched dependencies" });
        return;
    }

    var targets: u8[>..] = [];
    if selected.len > 0 {
        let path = str("src/", selected, ".goose");
        var source: u8[>..] = [];
        if !read_file(path, source) { fail(str("cannot read ", path)); }
        if find(source, "fn main") < 0 { fail(str(path, " has no fn main")); }
        targets.append(selected);
        targets.push('\n');
    } else {
        var files: u8[>..] = [];
        if !list_dir("src", files) { fail("cannot list src"); }
        each_split(files, '\n') {
            if it != ".flyway-root.goose" && ends_with(it, ".goose") &&
               ((action == "test" && ends_with(it, "_test.goose")) ||
                (action != "test" && !ends_with(it, "_test.goose"))) {
                   var source: u8[>..] = [];
                   if read_file(str("src/", it), source) && find(source, "fn main") >= 0 {
                       targets.append(it[..it.len - 6]);
                       targets.push('\n');
                   }
               }
        };
        if targets.len == 0 {
            if action == "test" { print("no test files"); return; }
            fail("no app entry point found in src");
        }
    }

    each_split(targets, '\n') {
        if it.len > 0 {
            if action == "build" || action == "run" {
                print("building ", it, if release { " (release)" } else { " (debug)" });
            } else if action == "test" {
                print("testing ", it);
            } else {
                print("checking ", it);
            }
            let result = run_target(action, it, imports, release, update, offline, run_args);
            if result != 0 { exit(result); }
        }
    };
}
