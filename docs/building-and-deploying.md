# Building and Deploying

`lyns build` makes one program of your app: your Swift, the framework, and the browser's files in it.

```bash
lyns build
# Building /Users/ann/shop (optimized: this takes a minute or two the first time)
# Built /Users/ann/shop/dist/app. Run it in the project's folder, or with --dir: LYN_ENV=production /Users/ann/shop/dist/app --port 8080
```

The first build takes about a minute, later ones a few seconds. The program is about 6 MB and needs nothing but macOS 14 or newer: no Swift, no `lyns`, no Node.js. `--out=release` puts it into
another folder.

It runs on Macs with the processor of the one that built it. It doesn't run on Linux: see [Limits](limits.md#platforms).

## What to copy

| Copy | |
| --- | --- |
| `dist/app` | The program, under any name |
| `public/` | Your static files. They aren't in the program |
| `database/migrations/` | If the bootstrap file runs them |
| `.env` | One for that machine, with its own `APP_KEY`. Not yours |

Not needed: `ui/`, `app/`, `lyn.json` with the default folders, `.lyn-cache/`.

```bash
rsync -a dist/app public database/migrations server:/srv/shop/ --relative
ssh server 'cd /srv/shop && mv dist/app app && LYN_ENV=production ./app --port 8080'
```

The folder that the program is started in is the app's folder: there it looks for `public/` and `.env` and keeps `database/`. `--dir /srv/shop` names another one.

| Option | Default | |
| --- | --- | --- |
| `--port` | `8080` | |
| `--host` | `127.0.0.1` | `0.0.0.0` to be reachable from other machines. An IPv4 address |
| `--dir` | The current folder | The app's folder |
| `--admin` | Off | The [admin console](admin.md) |
| `--service` | | A node for [microservices](microservices.md) |

With a command instead of options it does one thing and ends: `./app queue:work`, `./app schedule:run` and the others of [Jobs and Schedules](queue-and-schedule.md).

## Production mode

`LYN_ENV=production` (or `APP_ENV`, or `prod`) turns it on. Set it wherever others can reach the app, on test sites too.

| | In production |
| --- | --- |
| Errors | `Internal Server Error`, without details |
| [Studio](studio.md), hot reloading | Off, and calling `app.hot()` or `app.enableStudio()` is an error |
| [Admin console](admin.md#who-gets-in) | Doesn't start unless you said who gets in |
| Secrets such as `APP_KEY` | At least 32 bytes, or what needs them fails: `Auth signing secret (APP_KEY) must be at least 32 bytes in production` |
| Session cookie | `Secure`, so signing in needs HTTPS |
| Mail | Must be [set up](mail.md#where-mail-goes) |

> **A line `APP_ENV=development` in `.env` wins over `APP_ENV=production` in the environment.** `lyns new` writes such a line. Use `LYN_ENV`, or take the line out on the server. The program says which it is when it
> starts: `Lyn-Swift serving /srv/shop at http://127.0.0.1:8080 (production)`.

## Behind a web server

The program speaks plain HTTP. Put Caddy, nginx or another web server in front for HTTPS, compression and cache headers, and let the app listen on `127.0.0.1` only.

```text
# Caddyfile
shop.example.com {
    encode gzip
    reverse_proxy 127.0.0.1:8080
}
```

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    client_max_body_size 50m;
}
```

**Tell the app to trust it**, in `.env`:

```text
LYN_TRUSTED_PROXIES=127.0.0.1
```

Without that line the app doesn't know that visitors come over HTTPS. Pages load, but every call of a server function is refused: `Cross-site RPC request refused` (403). Rate limits also count all visitors as one.

## Keeping it running

Some mistakes in server code [stop the whole program](limits.md#swift), so something has to start it again. macOS does that with launchd. Save this as `/Library/LaunchDaemons/com.example.shop.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>com.example.shop</string>
    <key>ProgramArguments</key>
    <array><string>/srv/shop/app</string><string>--port</string><string>8080</string></array>
    <key>WorkingDirectory</key><string>/srv/shop</string>
    <key>EnvironmentVariables</key><dict><key>LYN_ENV</key><string>production</string></dict>
    <key>UserName</key><string>shop</string>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>StandardOutPath</key><string>/srv/shop/shop.log</string>
    <key>StandardErrorPath</key><string>/srv/shop/shop.log</string>
</dict>
</plist>
```

```bash
sudo launchctl bootstrap system /Library/LaunchDaemons/com.example.shop.plist
sudo launchctl kickstart -k system/com.example.shop      # start it again, after copying a new version
```

A second file with `queue:work` as the argument does the [jobs](queue-and-schedule.md#background-jobs): with `KeepAlive` launchd starts it again whenever it has finished, at most every 10 seconds. One with `schedule:run` and
`<key>StartInterval</key><integer>60</integer>` instead of `KeepAlive` runs the schedule.

A new version ends all [sessions](auth-and-middleware.md#sessions), as they are in memory, and requests that are running.

## Several processes

One process handles requests side by side on all processor cores. If you start more than one, remember what is in the memory of each: sessions, the memory [cache](cache.md) and rate limits. Send a visitor always
to the same process, or use [tokens](auth-and-middleware.md#tokens), `FileCache` and `RateLimiter.useDirectory`. Jobs, live events and the database file are shared.

## How the build works

`lyns serve` and `lyns build` write a Swift package to `.lyn-cache/app` and compile it with `swift build`. Each `.lyns` file becomes a Swift file with the same lines, so the compiler's errors name your `.lyns` file and
line. To look at the Swift of a file:

```bash
lyns compile ui/pages/index.lyns
```

A build needs the Lyn Swift folder that `lyns` belongs to, or the one in `LYN_SWIFT_ROOT`:

```text
The app is compiled with Lyn-Swift, and its package isn't where this `lyns` is. Set LYN_SWIFT_ROOT to a checkout of lyn-swift
```

In CI, keep `.lyn-cache/app/.build` between runs: that saves compiling the framework.

## Check a release

```bash
curl -sI https://shop.example.com/ | grep -i 'strict-transport'     # HTTPS is recognized
curl -s -o /dev/null -w '%{http_code}\n' https://shop.example.com/_lyn/studio    # 404
```

Then click a button that calls the server.
