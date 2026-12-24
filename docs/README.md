# Documentation

The guides for Lyn Swift 0.6.0. New here? Read [Getting Started](getting-started.md), then [Components](components.md) and [Pages](pages.md), and keep [Limits](limits.md) at hand: this is a preview.

## Start

| Guide | About |
| --- | --- |
| [Getting Started](getting-started.md) | Install, a first page, project layout, `lyn.json`, `.env` |
| [Project Structure](project-structure.md) | The layout and `lyn.json`, the same in every Lyn port; upgrading |
| [Snippets](snippets.md) | Short recipes to copy |
| [Command Line](cli.md) | Every `lyns` command, and checks for CI |

## Pages and components

| Guide | About |
| --- | --- |
| [Components](components.md) | Markup, state, `if`, events, server functions, `call()`, and what the page gets |
| [Pages, Layouts and Navigation](pages.md) | URLs, parameters, titles, layouts, 404 |
| [Shared Context](context.md) | State that several components share; layers |
| [Swift in the Browser](browser-stdlib.md) | What handlers can use, timers and listeners, and what to write instead of the rest |
| [UI Components](ui-components.md) | A table, pages of a list, a page over a table, sharing components |

## Server

| Guide | About |
| --- | --- |
| [JSON Endpoints and Validation](endpoints.md) | `@Route`, requests, responses, `validate()`, CORS |
| [Database](database.md) | SQLite, queries, migrations, models |
| [Cache](cache.md) | Memory, files, Redis |
| [Uploads and Storage](uploads-and-storage.md) | Checking files, progress, local disk and S3 |
| [Mail](mail.md) | Components as mail, services and SMTP |
| [Auth, Permissions and Middleware](auth-and-middleware.md) | Sign-in, guards, roles, sessions, tokens, OAuth |
| [Admin Console](admin.md) | `/_lyn/admin`, `@Admin`, Permission Objects |
| [Security](security.md) | What to check first, headers, proxies, secrets |

## Live and background

| Guide | About |
| --- | --- |
| [Live Updates](live.md) | `live()`, channels, who may listen |
| [Jobs and Schedules](queue-and-schedule.md) | Background jobs with progress, cron |
| [Microservices](microservices.md) | Running some functions in another process |

## Working with it

| Guide | About |
| --- | --- |
| [Hot Reloading](hot-reloading.md) | What `lyns serve` picks up |
| [Lyn Studio](studio.md) | Routes, database and requests while developing |
| [Editors](editors.md) | Colors and errors in VS Code, Neovim, Helix |
| [Testing](testing.md) | `AppTester`, and clicking through pages |
| [Building and Deploying](building-and-deploying.md) | One program, what to copy, production mode |
| [Limits](limits.md) | What it doesn't do |
