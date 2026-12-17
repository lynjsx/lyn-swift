# Editors

`.lyns` files are Swift with markup, so an editor that colors them as Swift is most of the way there. Errors come from `lyns check`, which is quick enough to run on every save, and from
the terminal of `lyns serve`.

## VS Code

In the app's `.vscode/settings.json`:

```json
{
  "files.associations": { "*.lyns": "swift" }
}
```

The Swift extension then also looks at these files, and reports the markup as mistakes. To have the colors without that, turn the extension off for this folder: VS Code colors Swift by itself.

This task in `.vscode/tasks.json` puts the errors of `lyns check` in the Problems panel and at their lines:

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

Run it with Cmd+Shift+B.

## Neovim

Version 0.11 or newer, in `init.lua`. Colors are Swift's, and `:make` fills the quickfix list with the errors:

```lua
vim.filetype.add({ extension = { lyns = "lyns" } })
vim.treesitter.language.register("swift", "lyns")

vim.api.nvim_create_autocmd("FileType", {
  pattern = "lyns",
  callback = function(ev)
    pcall(vim.treesitter.start, ev.buf, "swift")
    vim.bo[ev.buf].commentstring = "// %s"
    vim.bo[ev.buf].makeprg = "lyns check"
    vim.bo[ev.buf].errorformat = "%f:%l:%c: %m"
  end,
})
```

## Helix

In `~/.config/helix/languages.toml`:

```toml
[[language]]
name = "lyns"
scope = "source.lyns"
grammar = "swift"
file-types = ["lyns"]
comment-token = "//"
indent = { tab-width = 4, unit = "    " }
```

For colors, put a file `~/.config/helix/runtime/queries/lyns/highlights.scm` with the line `; inherits: swift`.

## Xcode

Xcode opens `.lyns` files as plain text. Choose Editor > Syntax Coloring > Swift for an open file. The plain `.swift` files in `app/` have no project of their own, so Xcode colors them but doesn't
complete names of Lyn.

## The language server

`lyns lsp` speaks the Language Server Protocol over standard input and output: errors as you type, completion, hover, go to definition and an outline.

**In 0.1.0 it stops answering after the first messages.** An editor gets the errors of the first file you open, and nothing after that. Until that is fixed, use `lyns check` as above.

## Checks elsewhere

`lyns check --format=github` prints mistakes so that GitHub shows them at their lines in a pull request, and `--format=json` is for tools: see [Command Line](cli.md#check).
