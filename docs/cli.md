# Command Line

`lyns` with no arguments, or `lyns --help`, lists the commands. `[dir]` is the app's folder, and the current one if you leave it out.

## The app

| Command | Does |
| --- | --- |
| `lyns new <dir>` | Makes an app. `--minimal` leaves out the database migration, `--api` makes one endpoint and no pages. `--saas` makes the same as without an option |
| `lyns serve [dir]` | Builds the app, runs it, and does both again when a file changes: [Hot Reloading](hot-reloading.md) |
| `lyns build [dir]` | Makes one optimized program, `dist/app`: [Building and Deploying](building-and-deploying.md). `--out=release` for another folder |
| `lyns check [dir]` | Looks for mistakes: see [below](#check) |
| `lyns list [dir]` | The pages with their URLs. `--json` for tools |
| `lyns compile <file.lyns>` | Prints the Swift that a file becomes. `--out-swift=file`, `--out-js=file` write it, and the JavaScript, to files |
| `lyns clear [dir]` | Deletes `.lyn-cache/`. The next build compiles the framework again |

`lyns new` changes nothing if the folder has an app already: `hello has .env, lyn.json already: nothing was changed. …`

`lyns list` shows no endpoints in 0.1.0, and under "Server RPCs" every function with a small first letter, also those that can't be called from outside. [Studio](studio.md) lists the endpoints.

### serve

| Option | Default | |
| --- | --- | --- |
| `--port 3000` | `8080` | |
| `--host 0.0.0.0` | `127.0.0.1` | Where to listen. Studio answers this machine only, whatever the host |
| `--admin` | Off | The [admin console](admin.md) |
| `--no-hot` | | Build once, watch nothing |
| `--service analytics` | | Run as this [service](microservices.md) |

Options take their value after a space or `=`. If the port is taken: `Failed to bind 127.0.0.1:8080 (errno 48)`.

### check

```bash
lyns check
# /Users/ann/hello/ui/pages/index.lyns:9:15: Mismatched closing tag </div> for <p>
echo $?
# 1
```

It checks markup, guards, names, and the code that has to run in the browser. The Swift compiler's own errors, such as a wrong type on the server, only show in a build. A folder that doesn't exist counts as an app
without files: `OK: 0 .lyns file(s) checked with 0 errors.`

| `--format` | |
| --- | --- |
| `text` | As above |
| `github` | `::error file=…,line=9,col=15::…`, which GitHub Actions shows at the line |
| `json` | An array of `{"file", "line", "column", "message"}` |

## Checking in CI

```yaml
jobs:
  build:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v4
      - uses: actions/checkout@v4
        with: { repository: lynjsx/lyn-swift, path: lyn-swift }
      - run: swift build -c release --package-path lyn-swift
      - run: echo "$PWD/lyn-swift/bin" >> "$GITHUB_PATH"
      - run: lyns check --format=github
      - run: lyns build
      - run: RUN_TESTS=1 ./dist/app        # see Testing
```

## Database

| Command | Does |
| --- | --- |
| `lyns make:migration create_orders` | Makes an SQL file in `database/migrations/` |
| `lyns migrate` | Runs those that haven't run |
| `lyns migrate:status` | Lists them |
| `lyns migrate:rollback` | Undoes the last batch. `--steps=2` for two |

Run them in the app's folder. With another folder as `[dir]` the SQL files are found there, but `DB_DSN` is still relative to where you are, so another database may be changed. `--dir` names the folder with the
SQL files. See [Migrations](database.md#migrations) for what to watch.

## Writing files

| Command | Makes |
| --- | --- |
| `lyns make Card` | `ui/components/Card.lyns`. `--island`: one with state |
| `lyns make:model Post` | `app/Models/Post.swift`, in the current folder. `-m`: a migration too |
| `lyns make:crud Post` | `ui/pages/PostManager.lyns`: see [UI Components](ui-components.md#a-page-over-a-table) |
| `lyns ui:list`, `ui:add`, `ui:export`, `ui:install` | [UI Components](ui-components.md) |

`make` and `make:model` overwrite a file of the same name.

## Jobs, schedules, services

Jobs and tasks are in your code, so the built program runs them, not `lyns`:

```bash
./dist/app queue:work              # --queue mail, --max-jobs 10
./dist/app queue:status            # also queue:failed, queue:retry 4, queue:retry all
./dist/app schedule:run            # also schedule:list
```

While developing the program is `.lyn-cache/app/.build/debug/App`. See [Jobs and Schedules](queue-and-schedule.md). `lyns` takes these commands too, but without your app's jobs and database: `queue:work` says
`Database connection 'default' is not configured`.

`lyns split:plan` and `lyns service:keygen` are for [Microservices](microservices.md).

## Others

| Command | |
| --- | --- |
| `lyns version` | |
| `lyns lsp` | The [language server](editors.md#the-language-server) |
| `lyns cache` | Compiles the `.lyns` files to `.lyn-cache/generated/`, for a look. Nothing uses them |
| `lyns hmr` | Prints a line about hot reloading |
