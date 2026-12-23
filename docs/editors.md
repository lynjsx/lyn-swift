# Editors

`.lyns` files are Swift with markup, so colors come from Swift. Errors, completion and the rest come from Lyn's language server, `lyns lsp`, which any editor with a language client can start. The examples assume that `lyns` is
on your `PATH`.

| The language server does | |
| --- | --- |
| Errors | What `lyns check` finds, as you type. When it finds nothing, the Swift compiler's errors too: see [below](#swift-errors) |
| Completion | HTML elements and components after `<`, guards after `@`, `Page.` and its calls, events, Lyn's functions, and what Swift has in the browser |
| Hover | Lyn's functions, and the components and functions of your app |
| Go to definition | Components and functions, also in other files |
| Outline | The components and functions of a file |

## VS Code

In the app's `.vscode/settings.json`:

```json
{
  "files.associations": { "*.lyns": "swift" }
}
```

The Swift extension then also looks at these files, and reports the markup as mistakes. To have the colors without that, turn the extension off for this folder: VS Code colors Swift by itself.

There is no extension for Lyn Swift yet. One for any language server can start it: command `lyns`, argument `lsp`. Or use this task in `.vscode/tasks.json`, which puts the errors of `lyns check` in the Problems panel and at their lines:

```json
{
  "version": "2.0.0",
  "tasks": [
    {
      "label": "lyns check",
      "type": "shell",
      "command": "lyns check",
      "group": { "kind": "build", "isDefault": true },
      "presentation": { "reveal": "silent" },
      "problemMatcher": {
        "owner": "lyns",
        "fileLocation": "absolute",
        "pattern": { "regexp": "^(/.+?):(\\d+):(\\d+): (.+)$", "file": 1, "line": 2, "column": 3, "message": 4 }
      }
    }
  ]
}
```

Run it with Cmd+Shift+B. (An app that `lyns new` made has a `tasks.json` already: add the task to its list.)

### Debug in VS Code

`lyns new` writes `.vscode/launch.json`, `tasks.json` and `settings.json`. Click left of a line in a `.lyns` file to set a breakpoint, choose one of
these in **Run and Debug**, and press F5:

| Option | Stops in | Address |
| --- | --- | --- |
| **Lyn: full stack (server + browser)** | Both | `http://127.0.0.1:8090` |
| **Lyn: server only** | What runs on the server: the body of a component, its markup, server functions, endpoints | `http://127.0.0.1:8090` |
| **Lyn: browser only** | Event handlers, and locals computed from state | `http://127.0.0.1:8080`, of `lyns serve` |

- The browser options need Chrome. `browser only` starts `lyns serve --reuse`: when your app is served there already, it uses that one.
- The server options need the [Swift extension](https://marketplace.visualstudio.com/items?itemName=swiftlang.swift-vscode), turned on for this
  folder. Without the line `"*.lyns": "swift"` above, it leaves `.lyns` files alone. They build the app with `lyns build --debug` and run it on a
  port of its own, next to `lyns serve`. After a change, start the option again.
- The body of a component runs on the server, and what depends on state runs again in the browser. A breakpoint there can stop in both.
- Put the code of a handler on lines of its own, as in `onClick={() => {`, a new line, `count += 1`. The line with `onClick` also holds markup.
- With Chrome's DevTools open as well, both stop, and you have to continue in both.
- Pages carry a source map only with hot reloading, never in production. Of your files, it has the text of the event handlers and the functions
  they call in the component.

A project without `.vscode` gets the files from a new one:

```bash
lyns new /tmp/new-app --minimal && cp -R /tmp/new-app/.vscode .
```

In a terminal, `lyns build --debug` and then `lldb .lyn-cache/app/.build/debug/App -- --port 8090` work too:
`breakpoint set -f index.lyns -l 12`.

## Neovim

Version 0.11 or newer, in `init.lua`. Colors are Swift's, if you have its parser (`:TSInstall swift`):

```lua
vim.filetype.add({ extension = { lyns = "lyns" } })
vim.treesitter.language.register("swift", "lyns")

vim.lsp.config("lyns", { cmd = { "lyns", "lsp" }, filetypes = { "lyns" }, root_markers = { "lyn.json" } })
vim.lsp.enable("lyns")

vim.api.nvim_create_autocmd("FileType", {
  pattern = "lyns",
  callback = function(ev)
    pcall(vim.treesitter.start, ev.buf, "swift")
    vim.bo[ev.buf].commentstring = "// %s"
  end,
})
```

## Helix

In `~/.config/helix/languages.toml`:

```toml
[language-server.lyns]
command = "lyns"
args = ["lsp"]

[[language]]
name = "lyns"
scope = "source.lyns"
grammar = "swift"
file-types = ["lyns"]
comment-token = "//"
indent = { tab-width = 4, unit = "    " }
roots = ["lyn.json"]
language-servers = ["lyns"]
```

For colors, put a file `~/.config/helix/runtime/queries/lyns/highlights.scm` with the line `; inherits: swift`.

## Xcode

Xcode opens `.lyns` files as plain text. Choose Editor > Syntax Coloring > Swift for an open file. The plain `.swift` files in `app/` have no project of their own, so Xcode colors them but doesn't
complete names of Lyn.

## Swift errors

When Lyn finds nothing wrong in a file, the language server has `swiftc` type-check the project's Swift a moment after you
stop typing, with the text in the editor, and shows its errors at their line of the `.lyns` file: names that aren't
declared, types that don't fit, Swift that doesn't parse. The project's other files are checked as they are saved, and
their errors are shown when you open them. It checks, and builds nothing, against the LynSwift module that
`lyns` was built with: two to four seconds for an app like `examples/coop`. The files it checks are in `.lyn-cache/lsp`. Without
`swiftc` or that module the server says so once in its log and shows Lyn's errors only. `LYN_LSP_SWIFTC=0` turns it off.

The code of event handlers runs in the browser and isn't Swift that `swiftc` sees: Lyn's own errors are about it.

## Is the language server running?

```bash
printf 'Content-Length: 58\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' | lyns lsp
# Content-Length: 327
#
# {"jsonrpc":"2.0","id":1,"result":{"capabilities":{…},"serverInfo":{"name":"lyn-swift-lsp","version":"0.5.0"}}}
```

## Checks elsewhere

`lyns check --format=github` prints mistakes so that GitHub shows them at their lines in a pull request, and `--format=json` is for tools: see [Command Line](cli.md#check).
