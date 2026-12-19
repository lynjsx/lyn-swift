# Cache

`Cache` keeps values for a while, in memory, in files or in Redis. `remember` is the usual way to use it: it gives the kept value, or computes
and keeps it.

```swift
// ui/pages/rates.lyns
func rates() throws -> LynValue {
    try Cache.remember("rates:eur", ttlSeconds: 600) {
        let res = try Outbound.request(method: "GET", url: "https://api.example.com/rates?base=EUR", timeout: 5)
        guard res.status == 200 else { throw RpcError("No rates right now", status: 502) }
        return try LynValue.parseJSON(res.body)
    }
}

func Rates() throws -> LynNode {
    let usd = try rates()["USD"]?.doubleValue ?? 0
    return (<p>1 EUR is {formatNumber(usd, 3)} USD</p>)
}
```

When the closure throws, nothing is kept.

| Call | Meaning |
| --- | --- |
| `Cache.get(key)` | The value, or `nil` |
| `Cache.put(key, value, ttlSeconds: 60)` | Without `ttlSeconds` it stays until something removes it |
| `Cache.remember(key, ttlSeconds: 60) { … }` | As above |
| `Cache.forget(key)`, `Cache.flush()` | Remove one, or all |

Values are `LynValue`s. For a type of your own, convert: `LynJson.encode(team)` and `LynJson.decode(value, as: Team.self)`.

Two requests that miss at the same time both compute. Put the user's id in the key of a value that isn't the same for everyone.

## Where it is kept

Choose in the bootstrap file. Without that it is memory: fast, gone after a restart, and separate in each process.

```swift
// app/bootstrap.swift
import Foundation
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Cache.use(FileCache(directory: "storage/cache"))
}
```

| Store | |
| --- | --- |
| `MemoryCache()` | The default. No limit on its size |
| `RedisCache(url:, prefix:)` | Shared by servers. `flush()` removes only the keys with this prefix |
| `FileCache(directory:)` | Survives a restart. Processes on one machine share it. Files that only this user can read |
| A class of yours | With `get`, `put`, `forget` and `flush`, as `CacheStoreProtocol` asks |

### Redis

```swift
// app/bootstrap.swift
import LynSwift

func bootstrap(_ app: LynApp) throws {
    Cache.use(try RedisCache(url: env("REDIS_URL", "redis://127.0.0.1:6379"), prefix: "shop:"))
}
```

`redis://:password@10.0.0.5:6379/2` has a password and a database number. `rediss://` is encrypted, and the server's certificate must be one this computer trusts, or be signed by
`caFile: "/etc/redis/ca.pem"`. When Redis can't be reached, values are computed again and the error is logged.

For other commands there is the client itself. It keeps one connection, which its callers share:

```swift
let redis = try RedisResp2Client(url: env("REDIS_URL", "redis://127.0.0.1:6379"))
let visits = try redis.command(["INCR", "visits"]).intValue ?? 0
print(visits)
```

## Groups of keys

A `MemoryCache` of your own can remove keys by tag:

```swift
// app/Pages.swift
import LynSwift

let pages = MemoryCache()

func keepProduct(_ id: Int, _ value: LynValue) {
    pages.putTagged("product:\(id)", value, tags: ["products"], ttlSeconds: 300)
}

func productsChanged() { pages.flushTag("products") }
```

## Requests to other servers

`Outbound.request(method:url:headers:body:timeout:)` is Lyn's HTTP client, as used above. It waits for the answer and gives `status`, `headers`
(names in small letters), `body` and `bodyString`. It never follows redirects, so keys in headers don't go to another site: a 302 is an answer
like any other. `timeout` is in seconds.
