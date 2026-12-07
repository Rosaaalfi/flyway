import os;
import std;

extern fn flyway_exec(args: const u8[:]) -> i32;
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
            if !valid_package_name(name) || source.len == 0 ||
               find(source, "\"") >= 0 || find(source, "\\") >= 0 {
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

fn update_lockfile(locked: const u8[:]) {
    var expected: u8[>..] = [];
    expected.append("flyway-lock 1\n");
    expected.append(locked);
    var current: u8[>..] = [];
    if file_exists("flyway.lock") {
        if !read_file("flyway.lock", current) { fail("cannot read flyway.lock"); }
        if current == expected { return; }
    }
    if !write_file("flyway.lock", expected) { fail("cannot write flyway.lock"); }
    print("updated flyway.lock");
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
       !write_file(str(dir, "/src/main.goose"), source) {
        fail(str("cannot write project files under ", dir));
    }
}

fn print_help() {
    print("Flyway - build and run Goose projects\n\n",
          "Commands:\n",
          "  new <name>       Create a project directory\n",
          "  init <name>      Initialize the current directory\n",
          "  fetch            Fetch dependencies, including dev-require\n",
          "  update           Refresh dependency refs\n",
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
    if file_exists(generated) {
        var old_root: u8[>..] = [];
        if !read_file(generated, old_root) ||
           !starts_with(old_root, "// flyway-generated-root\n") {
            fail(str(generated, " already exists; refusing to overwrite it"));
        }
        if !delete_file(generated) { fail(str("cannot remove stale ", generated)); }
    }
    if file_exists(generated_sidecar) {
        var old_sidecar: u8[>..] = [];
        if !read_file(generated_sidecar, old_sidecar) ||
           !starts_with(old_sidecar, "// flyway-generated-root-sidecar\n") {
            fail(str(generated_sidecar, " already exists; refusing to overwrite it"));
        }
        if !delete_file(generated_sidecar) {
            fail(str("cannot remove stale ", generated_sidecar));
        }
    }

    var root: u8[>..] = [];
    root.append("// flyway-generated-root\n");
    root.append(imports);
    var source: u8[>..] = [];
    if !read_file(str("src/", target, ".goose"), source) {
        fail(str("cannot read src/", target, ".goose"));
    }
    append_without_bom(root, source);
    if !write_file(generated, root) {
        fail(str("cannot write ", generated));
    }

    let source_sidecar = str("src/", target, ".build");
    var has_generated_sidecar = false;
    if file_exists(source_sidecar) {
        var sidecar: u8[>..] = [];
        if !read_file(source_sidecar, sidecar) {
            fail(str("cannot read ", source_sidecar));
        }
        var generated_content: u8[>..] = [];
        generated_content.append("// flyway-generated-root-sidecar\n");
        append_without_bom(generated_content, sidecar);
        if !write_file(generated_sidecar, generated_content) {
            fail(str("cannot write ", generated_sidecar));
        }
        has_generated_sidecar = true;
    }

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

    let result = flyway_exec(command);
    var cleanup_ok = delete_file(generated);
    if has_generated_sidecar && !delete_file(generated_sidecar) {
        cleanup_ok = false;
    }
    if !cleanup_ok {
        write_stderr(str("flyway: warning: could not remove ", generated, "\n"));
        if result == 0 { return 1; }
    }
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
        write_stderr("usage: flyway <new|init|build|check|fetch|update|run|test|clean> [name|app-name] [options]\n");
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
    if action == "clean" || (action == "build" && args.len >= 3 && args[2] == "clean") {
        if action == "build" && args.len != 3 { fail("build clean does not accept additional arguments"); }
        if action == "clean" && args.len != 2 { fail("clean does not accept additional arguments"); }
        if flyway_clean_dist() != 0 { fail("could not clean dist"); }
        print("cleaned dist");
        return;
    }
    if action != "build" && action != "check" && action != "fetch" && action != "run" && action != "test" {
        fail("unknown command; expected new, init, build, check, fetch, update, run, test, or clean");
    }

    var release = false;
    var update = requested_update;
    var offline = false;
    var after_separator = false;
    var selected: const u8[:] = "";
    var run_args: u8[>..] = [];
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
    if action != "build" && action != "run" && action != "test" && release { fail("--release is only valid with build, run, or test"); }
    if selected.len > 0 && !valid_name(selected) {
        fail("app name may contain only letters, numbers, '_' and '-'");
    }

    var manifest: u8[>..] = [];
    if !read_file("flyway.gm", manifest) { fail("cannot read flyway.gm"); }
    var locked: u8[>..] = [];
    let imports = requirements(manifest, locked, action == "test" || action == "fetch");
    update_lockfile(locked);

    if action == "fetch" {
        if !make_dir("src") { fail("cannot create src"); }
        let generated = "src/.flyway-root.goose";
        if file_exists(generated) { fail(str(generated, " already exists; refusing to overwrite it")); }
        var root: u8[>..] = [];
        root.append("// flyway-generated-root\n");
        root.append(imports);
        if !write_file(generated, root) { fail(str("cannot write ", generated)); }
        var command: u8[>..] = [];
        add_arg(command, "goose");
        add_arg(command, "fetch");
        if update { add_arg(command, "--update"); }
        if offline { add_arg(command, "--offline"); }
        add_arg(command, generated);
        let result = flyway_exec(command);
        if !delete_file(generated) { write_stderr(str("flyway: warning: could not remove ", generated, "\n")); }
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
