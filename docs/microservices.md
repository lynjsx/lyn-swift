# Microservices

`@Service` marks server functions that should run in another process, for example on a machine with more memory. Nothing else changes: the page calls them as
before, and the app passes the call on.

```swift
// ui/pages/stats.lyns
@Service("analytics")
func visits(days: Int) throws -> [Int] {
    guard (1...90).contains(days) else { throw RpcError("Between 1 and 90 days", status: 422) }
    return (0..<days).map { 100 + $0 * 7 }
}

func Stats() -> LynNode {
    var counts: [Int] = state([])
    return (
        <main>
            <button onClick={() => counts = try visits(days: 7)}>Last week</button>
            <p>{counts.map { "\($0)" }.joined(separator: ", ")}</p>
        </main>
    )
}
```

Both processes run the same program, with the same source. Each knows who it is and where the others are from its environment:

```bash
lyns split:plan
# Discovered @Service groups: analytics
# LYN_SPLIT_SERVICES={"analytics":["http://127.0.0.1:8081/_lyn/rpc"]}

export INTERNAL_SERVICE_KEY=$(openssl rand -hex 32)

# the service
LYN_ENV=production LYN_SERVICE=analytics ./dist/app --port 8081
# the app that visitors reach
LYN_ENV=production LYN_SPLIT_SERVICES='{"analytics":["http://127.0.0.1:8081/_lyn/rpc"]}' ./dist/app --port 8080
```

Without `LYN_SPLIT_SERVICES` the app isn't split, and runs these functions itself: so while developing, there is nothing to do. Once it names a service, calls to a service that it doesn't name fail:
`Service 'analytics' has no configured replica URLs` (502).

While developing, one command starts all of them, and starts them again when a file changes:

```bash
lyns serve --split                 # the app on 8080, and each service on a free port of 127.0.0.1
lyns serve --split --replicas 2    # each service twice
```

They end with `lyns serve`. The key is made for that run, unless `INTERNAL_SERVICE_KEY` is set.

| Variable | On | Meaning |
| --- | --- | --- |
| `LYN_SERVICE`, or the option `--service` | A service | Its name. It then accepts only signed calls |
| `LYN_SPLIT_SERVICES` | The app | Where the services are: JSON as above, or `analytics=http://a:8081/_lyn/rpc,http://b:8081/_lyn/rpc;mail=…` |
| `INTERNAL_SERVICE_KEY` | All | The shared secret. At least 32 bytes in production |

In code: `Mesh.register(name: "analytics", urls: ["http://10.0.0.5:8081/_lyn/rpc"], timeout: 5, retries: 1)`.

`lyns split:plan --replicas 2` prints two addresses for each service. It only prints: it starts nothing.

## What is passed on

- Only calls **from the browser**. When your own server code calls `visits(days: 7)`, also for the first value of a `state()` or `live()`, it runs where the caller runs.
- The signed-in user and the client's address go along. The [guards](auth-and-middleware.md#guards) of the function are asked on the service, with its own gates and
  roles. Nothing is asked before.
- With several addresses, calls take turns. When one can't be reached or answers with a 5xx, the next is tried. When none could be
  reached, the caller gets 502 (`Remote service 'analytics' unavailable`). Errors such as 403 or 422 are passed back, and the last 5xx.
- A service may call another one. After 4 steps that is taken for a loop, and refused with 508.

A service runs the whole app, so it needs the same source and its own connection to the database. **Its pages and endpoints still answer anyone**: only calls to functions
need a signature. Keep services off the public network.

## How calls are signed

Each call has a token, valid once and for 60 seconds, made for that service and that exact body. A service refuses others with 401:
`Missing service authorization token`, `Invalid service token signature`, `Service token replay detected`. `APP_KEY` is never used instead.

Used tokens are remembered in the system's folder for temporary files, so several processes of one user on one machine share them.

### A key pair

With a shared key every service can sign. With Ed25519 keys only the app can:

```bash
lyns service:keygen app
# LYN_SERVICE_SIGNING_KEY=zM8PpsBJ…      on the app
# LYN_SERVICE_PUBLIC_KEYS=app:6AMRXgUV…  on the services
```

The name before the colon is the caller's: `app`, unless the caller has a `LYN_SERVICE` of its own. Once a service has public keys it refuses tokens made with a shared
key.
