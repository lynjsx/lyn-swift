/// What `lyns new` writes to `.vscode/`: options to run the app with a debugger for the server, the browser, or both.
enum VSCodeFiles {
    static let all = [("launch.json", launch), ("tasks.json", tasks), ("settings.json", settings)]

    static let launch = #"""
    {
      "version": "0.2.0",
      "configurations": [
        {
          "name": "Lyn: full stack (server + browser)",
          "type": "swift",
          "request": "launch",
          "program": "${workspaceFolder}/.lyn-cache/app/.build/debug/App",
          "args": ["--port", "8090"],
          "cwd": "${workspaceFolder}",
          "initCommands": ["settings set target.move-to-nearest-code false"],
          "preLaunchTask": "lyns build --debug",
          "serverReadyAction": {
            "pattern": "Lyn-Swift serving .* at (https?://\\S+)",
            "action": "startDebugging",
            "name": "Lyn: browser for full stack"
          }
        },
        {
          "name": "Lyn: server only",
          "type": "swift",
          "request": "launch",
          "program": "${workspaceFolder}/.lyn-cache/app/.build/debug/App",
          "args": ["--port", "8090"],
          "cwd": "${workspaceFolder}",
          "initCommands": ["settings set target.move-to-nearest-code false"],
          "preLaunchTask": "lyns build --debug"
        },
        {
          "name": "Lyn: browser only",
          "type": "chrome",
          "request": "launch",
          "url": "http://127.0.0.1:8080",
          "webRoot": "${workspaceFolder}",
          "sourceMapPathOverrides": {
            "file://*": "${workspaceFolder}/*"
          },
          "preLaunchTask": "lyns serve",
          "skipFiles": ["**/_lyn/**"]
        },
        {
          "name": "Lyn: browser for full stack",
          "type": "chrome",
          "request": "launch",
          "url": "http://127.0.0.1:8090",
          "webRoot": "${workspaceFolder}",
          "sourceMapPathOverrides": {
            "file://*": "${workspaceFolder}/*"
          },
          "presentation": { "hidden": true },
          "skipFiles": ["**/_lyn/**"]
        }
      ]
    }

    """#

    static let tasks = #"""
    {
      "version": "2.0.0",
      "tasks": [
        {
          "label": "lyns build --debug",
          "type": "shell",
          "command": "lyns build --debug",
          "options": { "cwd": "${workspaceFolder}" },
          "problemMatcher": {
            "owner": "lyns",
            "fileLocation": "absolute",
            "pattern": { "regexp": "^(?:Error: )?(/.+?):(\\d+):(\\d+): (.+)$", "file": 1, "line": 2, "column": 3, "message": 4 }
          },
          "presentation": { "reveal": "silent", "clear": true }
        },
        {
          "label": "lyns serve",
          "type": "shell",
          "command": "lyns serve --reuse",
          "options": { "cwd": "${workspaceFolder}" },
          "isBackground": true,
          "problemMatcher": {
            "owner": "lyns",
            "fileLocation": "absolute",
            "pattern": { "regexp": "^(/.+?):(\\d+):(\\d+): (.+)$", "file": 1, "line": 2, "column": 3, "message": 4 },
            "background": {
              "activeOnStart": true,
              "beginsPattern": "^\\[lyns\\] building",
              "endsPattern": "Lyn-Swift (serving .*|already running) at http"
            }
          }
        }
      ]
    }

    """#

    static let settings = """
    {
      "debug.allowBreakpointsEverywhere": true
    }

    """
}
