# Limits

What version 0.1.0 doesn't do, or does differently than you may expect. Known errors are marked **bug**.

## Platforms

- macOS 14 or newer only, for developing and for running the app. It doesn't build on Linux or Windows.
- A build is for the processor it is made on.
- Building needs the checkout of Lyn Swift. There is no package or installer.

## Swift

- The app is one module, with the system's frameworks and Lyn. Other Swift packages can't be added.
- `async` functions can't be components or server functions: `'async' functions are not supported in .lyns components/handlers; server RPCs auto-await`. To use an `async` API, wait for it in a `.swift` file, as [below](#waiting-for-async-code).
- The app is compiled in the Swift 6 language mode: a global `var` is an error, as requests run side by side. Keep shared values in a `Locked`: see [Getting Started](getting-started.md#plain-swift-files).
- **A trap stops the app for every visitor**, not only the request: `xs[i]` out of range, `value!` on a `nil`, an overflow, `fatalError()`. Swift can't catch these. Check what comes from outside first
  (`xs.indices.contains(i)`), use `guard let` and `throw`, and let something [start the app again](building-and-deploying.md#keeping-it-running).
- Server functions that handlers call can't be generic, and can't take the `Request`.

### Waiting for async code

```swift
// app/WaitFor.swift
import Foundation
import LynSwift

func waitFor<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
    let done = DispatchSemaphore(value: 0)
    let result = Locked<Result<T, any Error>?>(nil)
    Task {
        do { result.current = .success(try await work()) } catch { result.current = .failure(error) }
        done.signal()
    }
    done.wait()
    return try result.current!.get()
}

func fileSize(_ url: URL) throws -> Int { try waitFor { try await URLSession.shared.data(from: url).0.count } }
```

Call functions such as `fileSize` from `.lyns` files: the word `await` itself isn't allowed there. The request waits meanwhile, as it does for the database.

## Markup and state

- Event handlers can't be given to components: `<Card onClick={…}>` is an error. Share state with [`context()`](context.md).
- `children` can't be shown or hidden by state, only their container: [Components in markup that state changes](components.md#components-in-markup-that-state-changes).
- `live()` and `call()` can't be in a component that the browser renders, and `live()` can't depend on state.
- Attributes can't be spread: `Spread attributes ({...}) are not supported in Lyn JSX`.

## In the browser

- A part of Swift: the list is in [Swift in the Browser](browser-stdlib.md). The rest is a compile error.
- No timers, no event listeners of your own, no closures for the browser's functions. A [script of yours](browser-stdlib.md#your-own-javascript) can do that.
- `catch` has the message of an error only, not its status or data.
- `navigate()` ignores everything but the URL (**bug**).
- `window.confirm()` in an `if` is an error (**bug**): keep the answer in a `let`.

## Navigation and reloading

- `navigation` in `lyn.json` has no effect (**bug**): [Navigation](pages.md#navigation). With `mpa`, pages don't reload themselves while developing (**bug**).
- A change starts the app anew, which ends all sessions: [Hot Reloading](hot-reloading.md#what-a-new-start-loses).

## Requests

| | Limit |
| --- | --- |
| Server function call | 1 MB, 64 levels of JSON, 100 calls in a batch |
| JSON or plain form to an endpoint | 1 MB |
| Form with files | 50 MB and 1000 parts, read into memory; one file for each field name |
| Request headers | 64 KB |
| Time to send a request | 15 seconds between two parts of it |
| Live channels | 32 in a page |
| Rate limit counters in memory | 10,000 |
| Integers for the browser | 2^53 |
| Requests in Studio's profiler | 80 |

- Answers are sent whole: no streams, no WebSockets, no server-sent events that stay open. [Live updates](live.md) ask the server from time to time.
- HTTP/1.1 without compression, range requests or connections that stay open, and IPv4 only. A web server in front can add most of that.
- Forms to endpoints need a `Request` parameter: [Endpoints](endpoints.md#the-request).
- `.intValue` of a `LynValue` that a visitor sent isn't safe yet (**bug**): [Security](security.md#what-isnt-safe-yet).
- Errors aren't logged: [Logging errors](auth-and-middleware.md#logging-errors).

## Database

- SQLite only, over one connection that all requests share.
- A statement with a comment above it is skipped in a migration (**bug**): [Migrations](database.md#migrations).
- No nested conditions, no sums or averages in the query builder, no changing of tables in `Schema`.
- `hidden` and soft deletes of a model don't apply to rows loaded as a relation.

## Sessions and cache

- Sessions are in the memory of one process, and end 2 hours after they began, also when used (**bug**).
- No Redis store for the cache, but [a short one to copy](cache.md#where-it-is-kept).

## Jobs and mail

- `queue:work` ends when there is nothing to do, and `schedule:work` runs once: something has to start them again.
- A wrong cron expression in `Schedule.call(expression:)` runs every minute (**bug**): use `.cron(…)`.
- `Mailer.queue` only works in the process that called it (**bug**): [In the background](mail.md#in-the-background).
- SMTP without encryption. Mail services don't get `cc`, `bcc`, `replyTo` and attachments, and Mailgun gets unencoded text (**bug**).
- The Mercure hub gets unencoded text (**bug**).

## Microservices

- A function with `@Service` fails until its service has an address, also while developing: [Microservices](microservices.md).

## Tools

- The admin console's page can't run functions with `@Admin` (**bug**). `Admin.register` works: [Admin Console](admin.md#with-admin).
- `lyns lsp` stops answering after the first messages (**bug**): [Editors](editors.md#the-language-server).
- Parts of Studio's pages are empty (**bug**): [Studio](studio.md#what-doesnt-work-in-010).
- The ready-made `DataTable`, `VirtualList`, `CrudPanel` and `Pagination` are frames without rows: [UI Components](ui-components.md).
- `lyns new` overwrites an app that is there, `lyns list` shows no endpoints (**bug**), and `make:model` ignores a folder (**bug**): [Command Line](cli.md).
- `Outbound.mock` can't be used from an app (**bug**): its answer has no public initializer.
