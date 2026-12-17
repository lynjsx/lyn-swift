# Hot Reloading

`lyns serve` builds the app again when a file changes, starts the new program in place of the old one, and brings the open pages up to date:

```text
[lyns] building
[lyns] built in 1.5 s
```

| You change | What happens |
| --- | --- |
| A `.lyns` file, a `.swift` file in `ui/` or `app/`, `lyn.json`, `.env` | The app is built and started again. Open pages swap in the new page: what is in `state()` and `context()` stays, and so does the scroll position |
| A `.css` file in `public/` | Only the style sheets are loaded again. Nothing is built |
| Another file in `public/` | Nothing. Reload the page |

A first build compiles the framework too and takes some seconds, with `lyns build` about a minute. After that a change takes one to three seconds.

## When a change doesn't compile

The last build keeps running. The terminal shows the errors, with the file and line in your source:

```text
/Users/ann/hello/ui/pages/index.lyns:21:80: This is a String, and 'name' is an Int
[lyns] not built: the last build keeps running, and its pages show this
```

Open pages show the same over their content, and go on when the next build works. If there is no earlier build, nothing answers until the error is fixed.

Errors from the Swift compiler always say column 1.

## What a new start loses

The program starts anew, so everything in its memory is gone: [sessions](auth-and-middleware.md#sessions), so you are signed out, the memory [cache](cache.md), counters of rate limits, and global
variables. The bootstrap file runs again. If that gets in the way of your work, sign in with the [admin console](admin.md#signing-in)'s or [Studio](studio.md)'s quick way in.

## When the app stops

Some mistakes in server code stop the whole program, as in any Swift program: an index out of range, `!` on a `nil`, an integer that overflows. The browser then gets no answer, and the terminal says why:

```text
App/index.lyns:14: Fatal error: Unexpectedly found nil while unwrapping an Optional value
[lyns] the app stopped (5): it starts again when a file changes
```

`xs[9]` of an array names a file of Swift itself instead of yours. Save a file to start the app again. See [Limits](limits.md#swift) for how to avoid this.

## Turning it off

`lyns serve --no-hot` builds once, and neither watches files nor updates pages. In [production mode](building-and-deploying.md#production-mode) it is always off.

With `navigationMode = "mpa"` ([Navigation](pages.md#navigation)) the pages don't update by themselves in 0.1.0, and the browser's console shows an error about it. Reload them.

## Behind it

Pages ask `/_lyn/hmr` about once a second for the state of the last build. It answers this machine only, and not at all in production.
