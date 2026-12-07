# Flyway

Flyway is a small build manager for Goose projects using a `flyway.gm`
manifest and a `src/` directory.

Build the manager directly with Goose for the initial bootstrap:

```text
cd flyway-src
goose build src/flyway.goose -o flyway.exe
```

This produces the stage zero `flyway.exe`. From this directory, use it to
rebuild Flyway through its own build flow:

```text
flyway build flyway
```

Create a project with `flyway new app-name`, or initialize the current
directory with `flyway init app-name`. From a project directory:

```text
flyway fetch [--update] [--offline]
flyway update [--offline]
flyway check [app-name] [--offline]
flyway build [app-name] [--release] [--offline]
flyway run [app-name] [--release] [-- app-args...]
flyway test [test-name] [--release]
flyway clean
```

Flyway writes `flyway.lock` from dependency names and source refs in
`flyway.gm`. Goose handles package fetching and caching; `update` asks it to
refresh pinned tags or branches, and `--offline` prevents network fetches.
`dev-require` packages are fetched and included in tests, but not normal builds.

From a project directory containing `flyway.gm` and `src/`:

```text
flyway build
flyway build server
flyway build server --release
flyway build clean
```

Without an app name, Flyway builds each non-test Goose source file in `src/`
that declares `fn main`. Debug builds go under `dist/debug/build`; release
builds go under `dist/release/build`. Package declarations in `require` are
passed to Goose, which fetches and builds the packages. `dev-require` is
included by `fetch` and `test`, but not regular builds.
