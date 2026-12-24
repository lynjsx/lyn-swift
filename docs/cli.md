# Command Line

`lyns` with no arguments, or `lyns --help`, lists the commands; `lyns serve --help` shows one of them and runs nothing. `[dir]` is the app's folder, and the current one if you leave it out.

## The app

| Command | Does |
| --- | --- |
| `lyns new <dir>` | Makes an app. `--minimal` leaves out the database migration, `--api` makes endpoints and no pages. `--ext=lswift`: files that end in [`.lswift`](project-structure.md#file-extensions). `--saas` makes the same as without an option. See [Project Structure](project-structure.md#what-lyns-new-writes) |
| `lyns serve [dir]` | Builds the app, runs it, and does both again when a file changes: [Hot Reloading](hot-reloading.md) |
| `lyns build [dir]` | Makes one optimized program, `dist/app`: [Building and Deploying](building-and-deploying.md). `--out=release` for another folder |
| `lyns check [dir]` | Looks for mistakes: see [below](#check) |
| `lyns list [dir]` | The pages and endpoints with their guards, and the functions that browser code calls. `--json` for tools |
| `lyns compile <file.lyns>` | Prints the Swift that a file becomes. `--out-swift=file`, `--out-js=file` write it, and the JavaScript, to files |
| `lyns clear [dir]` | Deletes `.lyn-cache/`. Of a `cache` folder with another name only what Lyn made goes, and one that holds the app or one of its folders (`"cache": "app"`) is refused: nothing is deleted, and the command exits with `1`. The next build compiles the framework again |

`lyns new` changes nothing if the folder has an app already: `hello has lyn.json, .env already: nothing was changed. …`

### serve

| Option | Default | |
| --- | --- | --- |
| `--port 3000` | `port` in `lyn.json`, or `8080` | |
| `--host 0.0.0.0` | `127.0.0.1` | Where to listen. Studio answers this machine only, whatever the host |
| `--admin` | Off | The [admin console](admin.md) |
| `--no-hot` | | Build once, watch nothing |
| `--split` | Off | Start each [service](microservices.md) as a program of its own too. `--replicas 2`: each twice |
| `--service analytics` | | Run as this [service](microservices.md) |

Options take their value after a space or `=`. If the port is taken: `Port 8080 is in use: another program listens there. Stop it, or take another port with --port`.

### check

```bash
lyns check
# /Users/ann/hello/ui/pages/index.lyns:9:15: Mismatched closing tag </div> for <p>
echo $?
# 1
```

It checks markup, guards, names, and the code that has to run in the browser. The Swift compiler's own errors, such as a wrong type on the server, only show in a build.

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

On Linux, use `runs-on: ubuntu-24.04` with `container: swift:6.4-noble`, and install `libssl-dev` and `libsqlite3-dev` first.

## Database

| Command | Does |
| --- | --- |
| `lyns make:migration create_orders [dir]` | Makes an SQL file in the folder `migrations` of `lyn.json`, `database/migrations/` |
| `lyns migrate` | Runs those that haven't run |
| `lyns migrate:status` | Lists them |
| `lyns migrate:rollback` | Undoes the last batch. `--steps=2` for two |

They work on the database of the app in the current folder, or in `[dir]` or `--dir=…`. `--path=database/reports` takes the SQL files from another folder of the app. A built app does the same:
`./dist/app migrate`. See [Migrations](database.md#migrations) for what to watch.

## Writing files

| Command | Makes |
| --- | --- |
| `lyns make Card [dir]` | `ui/components/Card.lyns`. `--island`: one with state |
| `lyns make:model Post [dir]` | `app/models/Post.swift`. `-m`: a migration too |
| `lyns make:crud Post [dir]` | `ui/pages/PostManager.lyns`, a page over a table, without its columns of secrets and rights. `--virtual`, `--public`, `--fields=title,price:float`: see [UI Components](ui-components.md#a-page-over-a-table) |
| `lyns ui:list`, `ui:add`, `ui:export`, `ui:install` | [UI Components](ui-components.md) |

They go to the folders that `lyn.json` names, with the ending that its [`extension`](project-structure.md#file-extensions) says. A file that is there stays, unless you add `--force`; `Card.lswift` counts as `Card.lyns` does.

## Jobs, schedules, services

These run in your app, which `lyns` builds first. The program that `lyns build` makes takes them as well: `./dist/app queue:work`. See [Jobs and Schedules](queue-and-schedule.md).

| Command | Does |
| --- | --- |
| `lyns queue:work [dir]` | The jobs, until you stop it. `--queue high,default`, `--stop-when-empty`, `--max-jobs 100` |
| `lyns queue:status`, `queue:failed` | How many jobs there are, and the failed ones |
| `lyns queue:retry 4`, `queue:retry all` | Puts failed jobs back |
| `lyns schedule:work [dir]` | What is due, every minute. `--once`: now, and no more |
| `lyns schedule:run`, `schedule:list` | What is due now, and all tasks |

`lyns split:plan` and `lyns service:keygen` are for [Microservices](microservices.md).

## Others

| Command | |
| --- | --- |
| `lyns version` | |
| `lyns lsp` | The [language server](editors.md) |
| `lyns cache` | Compiles the `.lyns` and `.lswift` files to `.lyn-cache/generated/`, for a look. Nothing uses them |
| `lyns hmr` | Prints a line about hot reloading |
