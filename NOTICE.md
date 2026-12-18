# Notices and attribution

## Upstream project

This repository is a Windows port of
[`jqlong17/antigravity-region-fix`](https://github.com/jqlong17/antigravity-region-fix),
which is distributed under the MIT License. The port is based on upstream
commit `b73c81a34017fd81088e3f5c778482212191cbf6` (2026-12-12).

The upstream README and the documents in `docs/` were translated from Chinese
to English and adapted for Windows. The behaviour of the upstream shell and
Python tools was reimplemented in PowerShell. Upstream copyright and license
notices are preserved in `LICENSE`.

Upstream material adapted:

- `README.md`
- `docs/symptoms.md`
- `docs/diagnosis.md`
- `docs/fixes.md`
- `docs/clash-notes.md`
- `docs/checklist.md`
- the diagnostic logic of `tools/doctor.sh`, `tools/netmon.sh`,
  `tools/proxy-chains.sh`, `tools/rule-match.py` and `tools/exit-probe.sh`

## Changes in this port

- All tools are implemented in pure PowerShell, with no Python, Node or Bash
  dependency.
- The scripts target Windows PowerShell 5.1 and PowerShell 7+.
- `tools/check-api-region.ps1` was added to verify the exit region with a real
  Google AI request using the user's own API key. The key is sent in the
  `x-goog-api-key` header, never in the query string, and is never printed.
- `tools/launch-with-proxy.ps1` was added to start an application with proxy
  environment variables in its process environment.
- `Setup.ps1` was added as an optional read-only environment check; it is not
  required before running `arf.ps1` or the tools in `tools/`.
- `arf.ps1` unified CLI (with an interactive menu, `--help`, and
  `--version`) dispatches to the tool scripts with `--kebab-case` options.
  `proxy chains` and `rules` support `--json`; tool scripts expose the same
  `-Json` switch.
- Client-side hardening added by this port: proxy/controller URLs with
  embedded credentials are rejected without echoing the value; displayed
  proxy values redact credentials, paths, queries, and fragments; `monitor`
  refuses to overwrite an existing log without `-Force`; `region` rejects
  API-key command-line options in `arf.ps1` and masks the key in output.
- `tests/` and `.github/workflows/windows-ci.yml` were added. The tests use a
  local loopback HTTP server and require no external network access. CI runs
  on Windows PowerShell 5.1 and PowerShell 7, with static parse/BOM checks
  and an optional PSScriptAnalyzer step.
- An upstream inconsistency was corrected: a `400 API_KEY_INVALID` (or any
  `401`) response means the location check was **not evaluated**. It is not
  evidence that the region is supported. See `docs/symptoms.md`.
- Windows-specific limits are documented, including the inability of
  `Get-NetUDPEndpoint` to expose remote UDP peers (so QUIC evidence cannot be
  captured) and the lack of support for Unix-socket or named-pipe proxy
  controllers.

## Scope and non-affiliation

This project is not affiliated with, endorsed by, or sponsored by Google,
Anthropic, the upstream author, or any proxy client vendor. Product names are
used only to describe interoperability.

The project contains no proxy nodes, subscriptions, accounts, credentials,
patches, or access-control bypasses. It is a diagnostics manual and a set of
read-only checks that help identify where a configuration is wrong.
