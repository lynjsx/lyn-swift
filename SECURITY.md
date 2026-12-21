# Security Policy

## Reporting a vulnerability

Please do not open a public issue for security problems.

Report vulnerabilities privately through GitHub's private vulnerability reporting:
open https://github.com/lynjsx/lyn-swift/security/advisories/new (or the **Security** tab of
the repository, then **Report a vulnerability**).

Include the affected version or commit, a description of the problem, and steps or a
proof of concept to reproduce it. We aim to acknowledge reports within 5 working days,
and to agree a disclosure date with you once a fix is ready.

## Supported versions

Security fixes are made on the latest release line only.

| Version | Supported |
|---------|-----------|
| 0.4.x   | Yes       |

## Scope

This policy covers the Swift package `LynSwift` (`Sources/LynSwift/`), the `lyns` CLI
(`Sources/LynCLI/`, `bin/lyns`), and the browser runtime (`runtime/`). The apps in
`examples/` are demos: report problems in them too, but they are not supported releases.

Security-relevant defaults and verification against the Lyn common hardening baseline
(H-01 through H-35) are documented in `feedback/hardening-baseline.md`.
