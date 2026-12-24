# Limits

What version 0.6.0 doesn't do, or does differently than you may expect.

## Platforms

- macOS 14 or newer, and Linux. On Linux it is tested on Ubuntu 24.04 with an x86-64 processor only. Not Windows, and not distributions without glibc, such as Alpine.
- A build is for the system and the processor it is made on: one made on a Mac doesn't run on a Linux server.
- Building needs the checkout of Lyn Swift. There is no package or installer.

## Swift

- The app is one module, with the system's frameworks (on Linux: Foundation) and Lyn. Other Swift packages can't be added.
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
- No `while` and `switch`, and no `break` and `continue` in a loop.
- A function inside a component can call those that stand above it.
- A handler doesn't wait for a Promise of the browser's own functions: follow it with `.then({ r in … })`, as in [Swift in the Browser](browser-stdlib.md#the-event-and-the-browser).

## Navigation and reloading

- A change starts the app anew, and what is in its memory is gone: [Hot Reloading](hot-reloading.md#what-a-new-start-loses).

## Requests

| | Limit |
| --- | --- |
| Server function call | 1 MB, 64 levels of JSON, 100 calls in a batch |
| JSON or plain form to an endpoint | 1 MB |
| Form with files | 50 MB and 1000 parts, read into memory; one file for each field name |
| Request headers | 64 KB |
| A body that is shorter than its `Content-Length` | 400. A chunked one is decoded, and has the same limits |
| Time to send a request | 15 seconds between two parts of it |
| Live channels | 32 in a page |
| Rate limit counters in memory | 10,000 |
| Integers for the browser | 2^53 |
| Requests in Studio's profiler | 80 |

- Answers are sent whole: no streams of your own and no WebSockets. [Live updates](live.md#at-once) can come over a connection that stays open.
- HTTP/1.1 without compression, range requests or connections that stay open, and IPv4 only. A web server in front can add most of that.
- Forms to endpoints need a `Request` parameter: [Endpoints](endpoints.md#the-request).

## Database

- SQLite only, over one connection that all requests share.
- No changing of tables in `Schema`: write an `ALTER TABLE` in a [migration](database.md#migrations).

## Jobs and mail

- A web server doesn't do jobs and tasks by itself: run [`queue:work`](queue-and-schedule.md#background-jobs) and [`schedule:work`](queue-and-schedule.md#schedules) beside it.
- Encrypted connections to mail servers and Redis speak TLS 1.2 on macOS, and 1.2 or 1.3 on Linux.

## Tools

- There is no library of components beyond the three of [`ui:add`](ui-components.md), and no search for those of others.
