# Antigravity Region Fix — Windows diagnostics

[![Windows CI](https://github.com/itzsepanta/antigravity-region-fix/actions/workflows/windows-ci.yml/badge.svg)](https://github.com/itzsepanta/antigravity-region-fix/actions/workflows/windows-ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> Typical symptom:
> `HTTP 400 FAILED_PRECONDITION — User location is not supported for the API use.`
>
> Seen with Antigravity, Gemini Code Assist, the Gemini API, and IDE plugins
> that use Google AI backends.

This repository is a **Windows PowerShell port** of
[`jqlong17/antigravity-region-fix`](https://github.com/jqlong17/antigravity-region-fix).
It is a diagnostic toolkit: it helps you tell apart a process that is not using
the proxy, a proxy-rule gap, and a Google-side region or account restriction.
It contains no proxy nodes, subscriptions, accounts, patches, or bypass
techniques, and it never changes your execution policy, system proxy, firewall,
registry, or application files.

## Table of contents

- [Introduction](#introduction)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Quick Start](#quick-start)
- [CLI Usage](#cli-usage)
  - [Option syntax and global exit codes](#option-syntax-and-global-exit-codes)
  - [Interactive menu](#interactive-menu)
  - [`doctor`](#doctor)
  - [`network`](#network)
  - [`proxy`](#proxy)
  - [`rules`](#rules)
  - [`monitor`](#monitor)
  - [`region`](#region)
  - [`launch`](#launch)
  - [`help` and `version`](#help-and-version)
  - [Direct tool scripts and `Setup.ps1`](#direct-tool-scripts-and-setupps1)
- [Common Workflows](#common-workflows)
- [Troubleshooting](#troubleshooting)
- [Limitations](#limitations)
- [Security & Privacy](#security--privacy)
- [Contributing](#contributing)
- [License & Attribution](#license--attribution)

## Introduction

Google AI services can reject a request because of the **exit region** they
associate with the connection, or because of the account or project. That error
looks similar to local failures: a proxy that is not being used, a process that
ignores the Windows proxy, or a rule that never matched the domain.

The repository gives you two things:

1. A **method** to diagnose the failure in layers: process, transport, region.
2. **PowerShell tools** that make each check repeatable and evidence-based.

The project deliberately separates observations that are often confused:

- A credential error (`API_KEY_INVALID`, `401`) means the location check was
  **not evaluated**. It is not proof that the region is accepted.
- Third-party GeoIP and node names are opinions, not Google's decision.
- A configuration file on disk is not proof that the running proxy core loaded
  it.

The Windows implementation targets **Windows PowerShell 5.1** and
**PowerShell 7+** without Python, Node, Bash, or Pester.

## Features

- **Unified CLI** (`.\arf.ps1`) for every diagnostic, with `--kebab-case`
  options, `--help` for each command, JSON output for `proxy chains` and
  `rules`, and an interactive menu when run without arguments.
- **Read-only diagnostics**:
  - `doctor` checks proxy environment variables, per-user WinINET settings,
    WinHTTP information, proxy reachability, exit IP/GeoIP, and rule matches for
    key Google AI domains.
  - `network` runs the proxy and network checks without rule matching.
- **Proxy controller inspection** for Clash / mihomo over the HTTP(S) external
  controller:
  - `proxy chains` shows active connections with host, matched rule, and chain.
  - `proxy list` lists proxy groups and their selected nodes.
  - `proxy probe` temporarily switches a `Selector` group node by node, records
    each exit IP/country/ASN, and restores the original selection.
- **Rule matching** (`rules`): first-match evaluation offline from a YAML file
  or live from the running controller, with explicit reporting of rule types
  that cannot be evaluated offline.
- **Process-level sampling** (`monitor`): samples established TCP connections,
  resolves owning processes, and separates proxied traffic from direct public
  Internet connections. Raw logs use a pipe-delimited format.
- **Real region check** (`region`): sends one minimal `models.list` request
  with your own Gemini API key, never prints the key, and classifies the result
  conservatively.
- **Process-scoped launcher** (`launch`): starts an application with
  `HTTP_PROXY`, `HTTPS_PROXY`, and a merged loopback `NO_PROXY` for that process
  tree only.
- **Input hardening**: rejects proxy/controller URLs containing credentials,
  redacts displayed proxy values, refuses to overwrite logs without `-Force`,
  and never accepts an API key as a CLI option in `arf.ps1`.
- **Dependency-free test suite** with a local loopback HTTP server and
  child-process tool tests, plus Windows CI for Windows PowerShell 5.1 and
  PowerShell 7.

## Requirements

| Item | Requirement |
|---|---|
| Operating system | Windows 10 or 11. Tested on Windows 11 x64; ARM64 is not verified |
| PowerShell | Windows PowerShell 5.1, or PowerShell 7+ |
| Python / Node / Bash | Not required |
| Administrator rights | Not required. Elevation helps `monitor` resolve more process names |
| Proxy | An HTTP(S) proxy endpoint (for example `127.0.0.1:7897`). SOCKS-only endpoints are not supported |
| Controller (optional) | Clash / mihomo **HTTP(S) external controller** for `proxy`, live `rules`, and probe switching |
| API key (optional) | Your own Gemini API key in `GEMINI_API_KEY` (or `GOOGLE_API_KEY`) for `region` |

The scripts avoid PowerShell 7-only syntax (`??`, ternary operators, parallel
pipelines) so the same files run on both editions.

## Installation

Clone the repository. Keep the folder structure intact: the scripts load the
shared module in `tools\`.

```powershell
git clone https://github.com/itzsepanta/antigravity-region-fix.git
cd antigravity-region-fix
```

No install step is required. `Setup.ps1` is an optional environment check; it
is **not** a prerequisite for `.\arf.ps1` or the tools in `tools\`.

### If PowerShell blocks scripts

A fresh Windows installation may block unsigned scripts. Use a per-process
bypass that does not modify the machine:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\arf.ps1 doctor
```

Or start one session with the bypass and run commands inside it:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass
```

The scripts never change the execution policy themselves. If you prefer a
persistent per-user setting, review it and set it yourself:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

### If files were extracted from a ZIP

Downloaded files may carry the Mark-of-the-Web. Review them first, then
unblock:

```powershell
Get-ChildItem -Recurse -Include *.ps1, *.psm1 | Unblock-File
```

### Optional environment check

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Setup.ps1 -SkipNetwork
```

`Setup.ps1` validates Windows, PowerShell, TLS 1.2, `HttpClient`,
`Get-NetTCPConnection`, the required files, the module self-test, and optional
configuration such as `CLASH_API`. It exits `0` on success, `1` when a required
check fails, and `2` when a required file/module is missing or the proxy
endpoint cannot be parsed.

## Quick Start

The simplest safe workflow is a single read-only command:

```powershell
.\arf.ps1 doctor
```

If script execution is blocked, use the per-process bypass:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\arf.ps1 doctor
```

Other common entry points:

```powershell
# Interactive menu (no arguments)
.\arf.ps1

# See all commands or one command's help
.\arf.ps1 --help
.\arf.ps1 help proxy

# Check proxy connectivity and exit IP without rule matching
.\arf.ps1 network

# Check the version
.\arf.ps1 --version
```

Nothing is changed by `doctor`, `network`, `proxy chains`, `proxy list`,
`rules`, `monitor`, or `region`. `proxy probe` temporarily switches a Selector
group and restores it; `launch` sets proxy variables only for the process it
starts.

## CLI Usage

Run `.\arf.ps1` for the unified command-line interface. Direct tool scripts in
`tools\` remain available; see [Direct tool scripts](#direct-tool-scripts-and-setupps1).

### Option syntax and global exit codes

```text
.\arf.ps1 <command> [options]
.\arf.ps1                      Interactive menu
.\arf.ps1 --help | -Help       Show general help
.\arf.ps1 --version            Show the version
.\arf.ps1 help [command]       Show general or command help
```

- Options use `--kebab-case` (for example `--proxy-url`, not `-ProxyUrl`).
- Values may be written as `--option value` or `--option=value`. When calling
  through `pwsh -File`, prefer `--option value` for URLs or paths containing
  `:`: PowerShell 7's native `-File` argument handling can split
  `--option=http://...` at the colon before `arf.ps1` receives it. Both forms
  are parsed identically once the script receives the tokens.
- `--` ends option parsing for commands that accept positional arguments
  (`proxy`, `rules`, `launch`). Use it before a keyword, domain, or executable
  that starts with `-`.
- `--help`, `-Help`, `-h`, `-?`, and `/?` show help. A single-dash unknown
  option is rejected with a hint to use `--kebab-case`.
- Default proxy endpoint: `HTTPS_PROXY`, then `HTTP_PROXY`, then
  `127.0.0.1:7897`.
- Default controller URL: `CLASH_API`, then `http://127.0.0.1:9090`.
- Controller secret: `CLASH_SECRET` (or `--clash-secret`; prefer the
  environment variable).
- API key: `GEMINI_API_KEY`, then `GOOGLE_API_KEY`. `arf.ps1 region` rejects
  `--api-key` so the key is not exposed on the command line.

Global exit codes, propagated from the underlying tool:

| Code | Meaning |
|---|---|
| `0` | Success |
| `1` | Diagnostic or runtime failure (for example proxy check failed, controller unreachable, no supported rule matched for `rules`) |
| `2` | Usage error, invalid input, invalid endpoint, or region auth/credential/permission problem |
| `3` | `region` only: quota, invalid request, precondition without a location message, or another unrecognized HTTP result |
| `4` | `region` only: network failure |
| any | With `launch --wait`, the started application's own exit code is returned |

Usage errors print `[fail] ...`, suggest `.\arf.ps1 help`, and exit `2`.

### Interactive menu

Running `.\arf.ps1` with no arguments opens a menu. It is a convenience wrapper
around the same commands; it does not ask for options beyond the ones needed
for the selected action.

| Choice | Action |
|---|---|
| `1` | Full diagnostics (`doctor`) |
| `2` | Proxy and network check (`network`) |
| `3` | Active proxy chains (prompts for an optional host keyword) |
| `4` | Match a domain against rules (prompts for domain and optional rule file) |
| `5` | List proxy groups |
| `6` | Probe exit nodes of a group (prompts for a Selector group) |
| `7` | Start connection monitor (duration, default 30 seconds) |
| `8` | Check API exit region (`region`) |
| `9` | Launch an application with proxy (prompts for executable and optional proxy) |
| `H` | Show general help |
| `0`, `q`, `Q` | Exit |

Blank input repeats the menu. After an action, press Enter to return to the
menu, or enter `0`/`q` to exit. End-of-input (EOF) exits cleanly.

### `doctor`

**Purpose:** full read-only diagnostic pass.

**When to use it:** first step whenever a Google AI request fails with a
location, authentication, timeout, or connection error.

**What it checks, in order:**

1. Proxy environment variables in the current process.
2. Per-user Windows (WinINET) proxy setting; prints WinHTTP configuration too.
3. Proxy reachability to `https://www.gstatic.com/generate_204` (expects 204).
4. Exit IP, country/region/city, and ASN/org from third-party GeoIP.
5. Rule matches for `generativelanguage.googleapis.com`,
   `daily-cloudcode-pa.googleapis.com`, and `cloudaicompanion.googleapis.com`.
6. A short next-step legend for the findings above.

**Options:**

| Option | Description |
|---|---|
| `--proxy-url <url>` | Proxy endpoint (default: `HTTPS_PROXY`, `HTTP_PROXY`, `127.0.0.1:7897`) |
| `--config <path>` | Offline Clash / mihomo YAML file for rule matching |
| `--clash-api <url>` | Controller URL (default: `CLASH_API` or `http://127.0.0.1:9090`) |
| `--clash-secret <value>` | Controller secret (prefer `CLASH_SECRET`) |
| `--skip-network` | Skip proxy reachability and exit-region lookups |
| `--skip-winhttp` | Do not run `netsh winhttp show proxy` |
| `--skip-rules` | Skip rule matching |
| `--help` | Show command help |

**Example:**

```powershell
.\arf.ps1 doctor
.\arf.ps1 doctor --config .\config.yaml --skip-network --skip-winhttp
.\arf.ps1 doctor --proxy-url 127.0.0.1:7890 --skip-rules
```

**Expected output (abridged):**

```text
Antigravity Region Fix 1.0.0 - Windows diagnostics
  PowerShell: 5.1.26100.9492 (Desktop)
  ...
=== 1. Proxy environment variables ===
  [ok]   HTTPS_PROXY=127.0.0.1:7897
...
=== 3. Proxy connectivity ===
  [ok]   Proxy reached gstatic.com/generate_204 (HTTP 204) in 123 ms.
=== 4. Exit region ===
  IP:      203.0.113.10
  Country: US / California / ...
  ASN/Org: AS64500 Example
...
=== 5. Rule matches for key Google AI domains ===
  [ok]   daily-cloudcode-pa.googleapis.com  =>  rule #4: DOMAIN-KEYWORD,cloudcode-pa -> AI-ONLY
...
```

Warnings (for example no running controller, unavailable exit GeoIP, or a
disabled system proxy) are informational and do not change exit code `0` by
themselves.

**Exit codes:** `0` checks completed without a proxy connectivity failure;
`1` proxy connectivity check failed; `2` invalid proxy endpoint or the rule
configuration file could not be loaded.

**Common errors:**

- `[fail] Invalid proxy endpoint ...` → exit `2`; correct `--proxy-url` or the
  proxy environment variable.
- `[fail] Rule configuration file not found: ...` → exit `2`; correct
  `--config`.
- `[bad] / [fail]` on check 3 → exit `1`; start the proxy client or use the
  port it actually listens on.
- `Option --json is not supported by the doctor command.` → remove `--json`
  (use `rules --json` or `proxy --json` for JSON output).

### `network`

**Purpose:** run the `doctor` proxy and network checks without rule matching
(equivalent to `doctor --skip-rules`).

**When to use it:** quick connectivity and exit-IP check, or when you do not
have a controller or rule file available.

**Options:**

| Option | Description |
|---|---|
| `--proxy-url <url>` | Proxy endpoint (default: `HTTPS_PROXY`, `HTTP_PROXY`, `127.0.0.1:7897`) |
| `--help` | Show command help |

`network` does not accept `--config`, `--clash-api`, `--clash-secret`,
`--skip-*`, or `--json`.

**Example:**

```powershell
.\arf.ps1 network
.\arf.ps1 network --proxy-url 127.0.0.1:7890
```

**Expected output:** the same six sections as `doctor`, with section 5 marked
`Skipped because -SkipRules was specified.`

**Exit codes:** `0` checks completed, `1` proxy connectivity check failed,
`2` invalid proxy endpoint or usage error.

**Common errors:** invalid endpoint → exit `2`; proxy not listening → exit `1`;
unsupported option → exit `2`.

### `proxy`

**Purpose:** inspect the running Clash / mihomo controller, or probe exit nodes
of a Selector group.

**Usage:**

```text
.\arf.ps1 proxy [chains] [keyword] [options]
.\arf.ps1 proxy list [options]
.\arf.ps1 proxy probe <group> [nodes...] [options]
```

The default subcommand is `chains`. The words `chains`, `list`, and `probe`
are recognized as the first positional argument; to use one as a keyword, pass
`--keyword <text>` instead.

#### `proxy chains` (default)

Shows active connections reported by the controller, with destination host,
matched rule, and chain. The last chain entry is the policy group; the entry
before it is the node that carried the connection. Use it to verify which
group and node actually carried traffic.

**Options:**

| Option | Description |
|---|---|
| `--keyword <text>` | Only show hosts containing this text (case-insensitive). May also be passed as the single positional keyword |
| `--clash-api <url>` | Controller URL (default: `CLASH_API` or `http://127.0.0.1:9090`) |
| `--clash-secret <value>` | Controller secret (prefer `CLASH_SECRET`) |
| `--timeout <seconds>` | Controller request timeout, 1–60 (default: 6) |
| `--json` | Emit one JSON object instead of the table |
| `--help` | Show command help |

**Examples:**

```powershell
.\arf.ps1 proxy
.\arf.ps1 proxy cloudcode-pa
.\arf.ps1 proxy --keyword list
.\arf.ps1 proxy --json
.\arf.ps1 proxy chains --clash-api http://127.0.0.1:9091 --timeout 10
```

**Expected output (text):**

```text
Controller: http://127.0.0.1:9090
Filter: cloudcode-pa

HOST                                           RULE                         CHAIN
daily-cloudcode-pa.googleapis.com              DomainKeyword(cloudcode-pa)  AI-ONLY > US node 01

1 connection row(s), 1 unique host(s).
If the chain is not the group you expected, fix rule order/coverage (docs\clash-notes.md).
```

With `--json`, stdout is one JSON object and contains no banners:

```json
{"Ok":true,"Controller":"http://127.0.0.1:9090","Keyword":"","ConnectionCount":1,"UniqueHosts":1,"Rows":[{"Host":"daily-cloudcode-pa.googleapis.com","Rule":"DomainKeyword(cloudcode-pa)","Chain":"AI-ONLY > US node 01"}],"Error":""}
```

**Exit codes:** `0` completed (including zero matching connections or no
active connections); `1` controller unreachable, credentials rejected
(401/403), controller URL rejected, invalid JSON, or timeout.

**Common errors:**

- `Cannot reach the proxy controller at ...` → enable the HTTP external
  controller in your proxy client, check its port, and set `CLASH_API`.
- `The proxy controller rejected the credentials (HTTP 401)` → check
  `CLASH_SECRET`.
- `Use either --config or --clash-api/--clash-secret...` is a `rules` error;
  for `proxy chains`, an unsupported option such as positional second keyword
  exits `2`.

#### `proxy list`

Lists proxy groups and their currently selected nodes. Needs only the
controller.

**Options:** `--clash-api <url>`, `--clash-secret <value>`, `--help`.

**Example:**

```powershell
.\arf.ps1 proxy list
```

**Expected output:**

```text
Controller: http://127.0.0.1:9090

GROUP                            TYPE         SELECTED                         NODES
AI-ONLY                          Selector     US node 01                       3
AUTO                             URLTest      US node 02                       3
```

**Exit codes:** `0` completed; `1` controller unreachable, rejected, or
returned invalid data; `2` usage error.

**Common errors:** controller disabled/port mismatch or no Selector group
listed (create a `select`/Selector group if you want to probe manually).

#### `proxy probe`

**Purpose:** temporarily switch each node in a Clash / mihomo `Selector` group,
record the exit IP, country, and ASN through the proxy, then restore the
original selection. The restore runs in a `finally` block.

**When to use it:** building a node table before checking real Google AI
responses, especially when automatic latency testing keeps moving traffic.

**Usage:**

```powershell
.\arf.ps1 proxy probe <group> [node ...] [options]
```

**Options:**

| Option | Description |
|---|---|
| `--clash-api <url>` | Controller URL |
| `--clash-secret <value>` | Controller secret |
| `--proxy-url <url>` | Proxy endpoint used for exit-IP probes |
| `--settle-ms <ms>` | Wait after switching a node before probing, 0–10000 (default: 700) |
| `--help` | Show command help |

**Example:**

```powershell
.\arf.ps1 proxy probe "AI-ONLY" "US node 01" "US node 02"
```

**Expected output:**

```text
Group: AI-ONLY    Original selection: US node 02
Proxy: 127.0.0.1:7897

NODE                     EXIT_IP            CC    ASN / ORG
US node 01               203.0.113.10       US    AS64500 Example

Restored original selection: US node 02

GeoIP data is a third-party opinion. Confirm the node with a real request:
  .\tools\check-api-region.ps1
A node that looks correct in GeoIP can still be rejected by Google.
```

**Exit codes:** `0` every switch and the restore succeeded (an individual exit
IP probe can still print `FAIL`); `1` controller/API failure during probing or
the original selection could not be restored; `2` invalid input, missing group
(HTTP 404), non-`Selector` group, empty group, or invalid proxy endpoint.

**Common errors:**

- `Group '...' was not found by the proxy controller.` → exit `2`; check the
  group name and controller.
- `Group '...' has type 'URLTest'. Manual node switching is only supported for
  Selector groups.` → exit `2`; create or choose a Selector group.
- `[warn] Could not restore the original selection ...` → exit `1`; set the
  original node manually in the proxy client.
- Ctrl+C or a killed process may skip restoration; re-select the node in the
  proxy client.

### `rules`

**Purpose:** find which Clash / mihomo rule matches a domain (or URL), using
first-match semantics. Rules are read from a YAML file offline or from the
running controller's loaded rule list.

**When to use it:** after editing rules, or when some domains work and others
fail. A saved file is not proof that the running core loaded it; live mode asks
the core.

**Usage:**

```powershell
.\arf.ps1 rules <domain> [options]
```

**Options:**

| Option | Description |
|---|---|
| `--config <path>` | Offline Clash / mihomo YAML file |
| `--clash-api <url>` | Controller URL (default: `CLASH_API` or `http://127.0.0.1:9090`) |
| `--clash-secret <value>` | Controller secret (prefer `CLASH_SECRET`) |
| `--timeout <seconds>` | Controller request timeout, 1–60 (default: 6) |
| `--json` | Emit one JSON object instead of the text report |
| `--help` | Show command help |

Use either `--config` or `--clash-api`/`--clash-secret`, not both.

**Examples:**

```powershell
.\arf.ps1 rules daily-cloudcode-pa.googleapis.com --config .\config.yaml
.\arf.ps1 rules https://generativelanguage.googleapis.com/v1beta/models --json
```

**Expected output (text):**

```text
Rules loaded: 7
Source:       .\config.yaml
Domain:       daily-cloudcode-pa.googleapis.com

Matched rule #4: DOMAIN-KEYWORD,cloudcode-pa -> AI-ONLY
Skipped rules that need live routing data: GEOIP (2)

Reminder: the running rule list is authoritative. A file that was saved
is not proof that the proxy core loaded or applied it.
```

When no supported offline-evaluable rule matches, the text reports
`No offline-evaluable rule matched; the final MATCH/final policy applies.` and
exits `2`.

With `--json`, stdout is one JSON object:

```json
{"Ok":true,"Domain":"daily-cloudcode-pa.googleapis.com","Source":".\\config.yaml","RuleCount":7,"Matched":true,"Rule":{"Index":4,"Type":"DOMAIN-KEYWORD","Payload":"cloudcode-pa","Policy":"AI-ONLY"},"SkippedTypes":{"GEOIP":2},"Message":""}
```

On errors with `--json`, the object has `"Ok":false`, an empty or partial set
of fields, and a `Message`; `SkippedTypes` is `{}` and `Rule` is `null` when
unavailable.

**Exit codes:** `0` a supported offline-evaluable rule matched; `2` invalid or
empty domain, source contains zero rules, or no supported rule matched; `1`
rule source could not be read (missing file, controller unreachable/rejected,
invalid data). CLI usage errors exit `2`.

**Common errors:**

- `Invalid or empty domain.` → exit `2`; pass a hostname or full URL.
- `Rule configuration file not found: ...` → exit `1`.
- `No rules were found in the source.` → exit `2`; check that the file
  contains block-style `rules:` entries. Inline YAML objects, anchors, and
  aliases are not supported by the built-in parser.
- Controller errors → exit `1`; run `.\arf.ps1 proxy list` to confirm the
  controller.

### `monitor`

**Purpose:** sample established TCP connections for a chosen duration,
resolve the owning process, and classify remote endpoints as proxied, direct
to the public Internet, or local.

**When to use it:** determine whether an application and its helpers actually
use the proxy, or connect directly.

**Options:**

| Option | Description |
|---|---|
| `--duration <seconds>` | Sampling duration, 1–3600 (default: 120) |
| `--process <regex>` | Case-insensitive regex applied to process names when the summary is built, for example `antigravity\|language_server` |
| `--proxy-url <url>` | Proxy endpoint used for comparison (default: `HTTPS_PROXY`, `HTTP_PROXY`, `127.0.0.1:7897`) |
| `--output <path>` | Raw log path (default: `netmon-<timestamp>.log` in the temp folder) |
| `--force` | Overwrite an existing file at `--output` |
| `--help` | Show command help |

The log format is `timestamp|pid|process|remote` (UTF-8, pipe-delimited). The
parent directory of `--output` is created when needed.

**Example:**

```powershell
.\arf.ps1 monitor --duration 30 --process "antigravity|language_server"
.\arf.ps1 monitor --duration 30 --output .\connections.log --force
```

**Expected output (abridged):**

```text
Antigravity Region Fix - process-level connection sampler
Sampling 30s, proxy endpoint 127.0.0.1:7897
Now let the target application make a real request...

== Proxied (remote endpoint equals the proxy endpoint) ==
  pid=1234    language_server.exe                           samples=12

== Direct to public Internet (investigate only the target process) ==
  pid=5678    helper.exe                                    -> 203.0.113.25:443

Lines: 48  Considered: 24  Skipped: 16
Raw log: C:\Users\you\AppData\Local\Temp\netmon-20261218-120000.log
```

**Exit codes:** `0` completed (partial tick failures print a warning but stay
`0`); `1` every sampling tick failed; `2` invalid duration/proxy/output,
output path is a directory, output file already exists without `--force`, or
`Get-NetTCPConnection` is unavailable.

**Common errors:**

- `Output file already exists: ...` → exit `2`; pass `--force` to overwrite or
  choose another `--output`.
- `Packet`/tick failures → non-elevated session; run an elevated PowerShell if
  needed. Some protected process names appear as `?`.
- No direct TCP evidence does **not** prove no direct traffic exists; UDP/QUIC
  is not attributed.

### `region`

**Purpose:** verify the current exit region with one real minimal Google AI
API request (`GET` to `models.list`).

**When to use it:** after the proxy path works and credentials are known valid,
to test whether Google rejects the current exit region.

**Options:**

| Option | Description |
|---|---|
| `--proxy-url <url>` | Proxy endpoint (default: `HTTPS_PROXY`, `HTTP_PROXY`, `127.0.0.1:7897`) |
| `--no-proxy` | Send the request directly without a proxy |
| `--base-url <url>` | API base URL (default: `https://generativelanguage.googleapis.com`). Must be absolute `http://` or `https://`, with no credentials, query string, or fragment |
| `--path <path>` | Request path (default: `/v1beta/models`). Must not contain whitespace or control characters; a leading `/` is added if missing |
| `--timeout <seconds>` | Request timeout, 1–120 (default: 15) |
| `--help` | Show command help |

`--proxy-url` and `--no-proxy` cannot be combined. The API key is read from
`GEMINI_API_KEY`, then `GOOGLE_API_KEY`; `--api-key` is rejected with exit `2`
to keep the key off the command line.

**Example:**

```powershell
$env:GEMINI_API_KEY = "your-own-key"
.\arf.ps1 region
.\arf.ps1 region --proxy-url 127.0.0.1:7890
.\arf.ps1 region --no-proxy --timeout 30
```

**Expected output (abridged, accepted case):**

```text
Antigravity Region Fix - real API region check
Proxy: 127.0.0.1:7897
Target: https://generativelanguage.googleapis.com/v1beta/models

HTTP 200 OK in 412 ms
[ok] Request accepted; 42 model(s) are visible to this key.
     This request was not rejected for location. Account or project-level
     restrictions can still apply to other endpoints.
```

Classification and exit codes:

| Outcome | Exit |
|---|---|
| HTTP 200 → accepted (not location-rejected for this request) | `0` |
| Explicit location rejection (`location is not supported`) | `1` |
| Invalid/missing input, missing API key, invalid `API_KEY_INVALID` credential, 401 auth, 403 permission | `2` |
| Quota/rate limit (429), `INVALID_ARGUMENT`, `FAILED_PRECONDITION` without a location message, or unknown HTTP result | `3` |
| Network failure (timeout, connection error, proxy error) | `4` |

Credential, authentication, permission, quota, and invalid-request failures
mean the location check was **not evaluated**; the region remains unknown. The
API key is sent in the `x-goog-api-key` header, never placed in the URL, and is
never printed; if a server message echoes it, the echoed occurrence is masked.

**Common errors:**

- `[fail] No API key provided.` → set `GEMINI_API_KEY` or `GOOGLE_API_KEY`.
- `[fail] Request failed: ...` → exit `4`; check the proxy and network first
  with `.\arf.ps1 network`.
- `API keys are not accepted as CLI options.` → remove `--api-key` and set the
  environment variable.
- `Use either --proxy-url or --no-proxy, not both.` → exit `2`.

### `launch`

**Purpose:** start an application with `HTTP_PROXY`, `HTTPS_PROXY`, and a
merged loopback `NO_PROXY` in its environment for that process tree only. The
launcher restores its own environment afterward and writes nothing to the
registry or application files.

**When to use it:** when a GUI application started from a terminal, or an
Electron/Go/Node helper, does not inherit your terminal variables or ignores
the Windows system proxy.

**Usage:**

```powershell
.\arf.ps1 launch [options] <executable> [application arguments...]
```

Options for `launch` must appear **before** the executable. Everything after
the executable is passed to the application unchanged, including arguments that
start with `--`.

**Options:**

| Option | Description |
|---|---|
| `--proxy-url <url>` | Proxy endpoint (default: `HTTPS_PROXY`, `HTTP_PROXY`, `127.0.0.1:7897`) |
| `--no-proxy-check` | Skip the quick TCP reachability check |
| `--wait` | Wait for the application to exit and return its exit code |
| `--working-dir <dir>` | Working directory for the new process (default: the application folder) |
| `--help` | Show command help |

The launcher only does a quick TCP check on the proxy endpoint. It merges
existing `NO_PROXY` entries with `localhost,127.0.0.1,::1`, trims entries, and
deduplicates them.

**Examples:**

```powershell
.\arf.ps1 launch "C:\Program Files\Antigravity\Antigravity.exe"
.\arf.ps1 launch --proxy-url 127.0.0.1:7890 "C:\Tools\app.exe" --app-flag
.\arf.ps1 launch --wait --working-dir "C:\Work" "C:\Tools\app.exe"
```

**Expected output:**

```text
Antigravity Region Fix - proxy launcher
Executable: C:\Program Files\Antigravity\Antigravity.exe
Proxy:      127.0.0.1:7897
NO_PROXY:   localhost,127.0.0.1,::1

Starting the application with these variables in its environment...
[ok] Started PID 1234.
     Verify with tools\netmon.ps1 and a real request in the application.

Note: only this process tree inherits the variables. A shortcut started
      later from the Start menu will not.
```

If nothing is listening on the proxy port, it prints `[warn] Nothing is
listening on ... yet.` and still launches the application.

**Exit codes:** `0` started; `1` proxy warning (application was still started);
`2` invalid input, invalid proxy endpoint, missing executable, missing working
directory, or launch failure. With `--wait`, the application's exit code is
returned.

**Common errors:**

- `Executable not found: ...` → exit `2`; pass a quoted full path or a command
  name on `PATH`.
- `Working directory not found: ...` → exit `2`.
- `[warn] Nothing is listening on ...` → start the proxy client; exit `1`
  unless `--wait` returns the app's exit code first.
- A shortcut started later from the Start menu will not inherit these
  variables; run `launch` again or use TUN mode/in-app proxy settings.

### `help` and `version`

- `.\arf.ps1 help [command]` / `.\arf.ps1 --help` / `-Help` / `-h` / `-?` /
  `/?`: show general help or the help for one command (`doctor`, `network`,
  `proxy`, `rules`, `monitor`, `region`, `launch`, `help`, `version`). Exit
  `0`; an unknown help topic exits `2`.
- `.\arf.ps1 version` / `.\arf.ps1 --version` / `.\arf.ps1 -Version`: print
  `antigravity-region-fix <version>` (read from the repository `VERSION` file,
  currently `1.0.0`). Exit `0`.

### Direct tool scripts and `Setup.ps1`

`arf.ps1` is a dispatcher; the tool scripts can also be run directly with
PowerShell named parameters. Keep the `tools\` folder intact. Use
`Get-Help .\tools\<script>.ps1 -Detailed` for full parameter help.

| Script | PowerShell parameters | `arf.ps1` equivalent |
|---|---|---|
| `tools\doctor.ps1` | `-ProxyUrl`, `-ConfigPath`, `-ClashApi`, `-ClashSecret`, `-SkipNetwork`, `-SkipWinHttp`, `-SkipRules` | `doctor` |
| `tools\proxy-chains.ps1` | `-Keyword`, `-ClashApi`, `-ClashSecret`, `-TimeoutSeconds`, `-Json` | `proxy`, `proxy chains` |
| `tools\exit-probe.ps1` | `-Group`, `-Nodes`, `-ProxyUrl`, `-ClashApi`, `-ClashSecret`, `-SettleMilliseconds`, `-ListGroups` | `proxy list`, `proxy probe` |
| `tools\rule-match.ps1` | `-Domain`, `-ConfigPath`, `-ClashApi`, `-ClashSecret`, `-TimeoutSeconds`, `-Json` | `rules` |
| `tools\netmon.ps1` | `-DurationSeconds`, `-ProcessFilter`, `-ProxyUrl`, `-OutputFile`, `-Force` | `monitor` |
| `tools\check-api-region.ps1` | `-ApiKey`, `-ProxyUrl`, `-NoProxy`, `-BaseUrl`, `-Path`, `-TimeoutSeconds` | `region` |
| `tools\launch-with-proxy.ps1` | `-Executable`, `-Arguments`, `-ProxyUrl`, `-NoProxyCheck`, `-Wait`, `-WorkingDirectory` | `launch` |
| `Setup.ps1` | `-ProxyUrl`, `-SkipNetwork` | no direct equivalent; optional check |

When invoking direct scripts with application arguments that start with `-`,
use `--%` or pass an array, for example:

```powershell
.\tools\launch-with-proxy.ps1 "C:\Tools\app.exe" -Arguments @('--proxy-server=http://127.0.0.1:7897')
```

Controller-based scripts use the Clash / mihomo HTTP(S) external controller:

```powershell
$env:CLASH_API = "http://127.0.0.1:9090"   # default
$env:CLASH_SECRET = "your-controller-secret"
```

Only HTTP(S) controllers are supported; Unix domain sockets and Windows named
pipes are not used. Controller URLs with embedded credentials, a non-root path,
a query string, or a fragment are rejected.

## Common Workflows

### 1. Ten-minute triage

1. Run `.\arf.ps1 doctor` and record whether the proxy check returns 204, the
   exit IP/GeoIP, and the matched rules.
2. If the proxy check fails, fix the proxy client/port first. See
   [docs/checklist.md](docs/checklist.md).
3. While sampling with `.\arf.ps1 monitor --duration 120 --process "your-app|language_server"`,
   make the application perform a real request.
4. If `monitor` shows direct public connections for the target PID, read
   [docs/fixes.md](docs/fixes.md) (process layer).
5. Check the transport layer with:

   ```powershell
   .\arf.ps1 rules daily-cloudcode-pa.googleapis.com
   .\arf.ps1 proxy cloudcode-pa
   ```

6. Check the region with a real key:

   ```powershell
   $env:GEMINI_API_KEY = "your-own-key"
   .\arf.ps1 region
   ```

### 2. Work offline without a controller

```powershell
.\arf.ps1 doctor --config .\config.yaml --skip-network --skip-winhttp
.\arf.ps1 rules daily-cloudcode-pa.googleapis.com --config .\config.yaml
```

### 3. Verify which node carries traffic

```powershell
$env:CLASH_API = "http://127.0.0.1:9090"
.\arf.ps1 proxy list
.\arf.ps1 proxy cloudcode-pa
.\arf.ps1 proxy probe "AI-ONLY" "US node 01" "US node 02"
```

`proxy probe` restores the original selection before exiting. If the process is
killed, re-select the original node manually in the proxy client.

### 4. Automation with JSON output

```powershell
.\arf.ps1 proxy --json | ConvertFrom-Json
.\arf.ps1 rules generativelanguage.googleapis.com --json | ConvertFrom-Json
```

`--json` commands print exactly one JSON object to stdout and keep the same
exit codes as text mode. `Ok` is `true` for completed queries (including
unmatched rule results) and `false` for source/controller errors; check both
the exit code and the fields.

### 5. Launch an app with process-scoped proxy variables

```powershell
.\arf.ps1 launch "C:\Program Files\Antigravity\Antigravity.exe"
```

Then verify with `.\arf.ps1 monitor --duration 60 --process "Antigravity|language_server"`.
Only the started process tree inherits the variables.

### 6. Test an exit region

```powershell
$env:GEMINI_API_KEY = "your-own-key"
.\arf.ps1 region
```

- Exit `0`: this request was not location-rejected.
- Exit `1`: Google explicitly rejected the exit region for this request.
- Exit `2`: credential/auth/permission or input problem; the region was not
  evaluated.
- Exit `3`: quota/invalid request/unrecognized HTTP result; inspect the
  printed status and message.
- Exit `4`: network failure; check `.\arf.ps1 network` first.

## Troubleshooting

| Symptom | Likely cause | What to do |
|---|---|---|
| `running scripts is disabled on this system` | Execution policy blocks unsigned scripts | Use the per-process bypass: `powershell -NoProfile -ExecutionPolicy Bypass -File .\arf.ps1 ...` |
| `... cannot be loaded because ... not digitally signed` or Mark-of-the-Web | Downloaded files | Review and run `Get-ChildItem -Recurse -Include *.ps1, *.psm1 | Unblock-File` |
| `The term '.\arf.ps1' is not recognized` | Wrong folder or execution directly from another shell | `cd` to the repository root; run `.\arf.ps1` from PowerShell |
| `Module not found` / tool not found | Files copied individually or folder structure broken | Clone or copy the whole repository (keep `tools\lib\` and `tools\AntigravityRegionFix.psm1`) |
| `Unknown option '-ProxyUrl'. Options use --kebab-case` | PowerShell-style single-dash option passed to `arf.ps1` | Use `--proxy-url`; or invoke the tool script directly with `-ProxyUrl` |
| `Option --json is not supported by ...` | JSON requested for a command without JSON output | Use `--json` only with `proxy chains` and `rules` |
| `Cannot reach the proxy controller at ...` | Controller disabled, wrong port, or wrong URL | Enable the HTTP external controller, set `CLASH_API`, verify with `.\arf.ps1 proxy list` |
| `The proxy controller rejected the credentials (HTTP 401)` | Wrong controller secret | Set `CLASH_SECRET` to the controller's secret |
| `[fail] Invalid proxy endpoint ...` | Proxy URL malformed, contains credentials, or port outside 1–65535 | Pass a plain `host:port`, `http://host:port`, or `https://host:port` without credentials/query/fragment |
| `doctor` reports proxy error but terminal curl works | Terminal proxy variable differs from the application's environment, or the port is wrong | Compare the printed proxy endpoint; run `.\arf.ps1 network --proxy-url ...` |
| `proxy probe` cannot switch nodes | Group type is not `Selector` | Use a Selector/`select` group; URL-test/fallback groups are managed by the core |
| `proxy probe` warns it could not restore | Original selection was empty or a controller error occurred | Re-select the original node manually in the proxy client |
| `monitor` refuses to write output | Existing `--output` file without `--force` | Add `--force` or choose a new `--output` path |
| `monitor` shows no direct connections but traffic still bypasses | UDP/QUIC or short-lived flow was not sampled | Read [Limitations](#limitations); sample longer and trigger real traffic |
| `region` exits `2` with `No API key provided` | Key not in environment | Set `$env:GEMINI_API_KEY = "your-own-key"` in the same session |
| `region` exits `3` or `4` | Quota/invalid request/other HTTP or network failure | Inspect the printed status/message; for `4`, check the proxy with `doctor`/`network` |
| `rules` says no rule matched offline but live traffic uses a group | The running config differs from the file, or only skipped rule types can decide | Run `.\arf.ps1 rules <domain>` against the live controller; see [docs/clash-notes.md](docs/clash-notes.md) |
| `Setup.ps1` warns about a proxy but exits `0` | Nothing listening on the optional probe port | Start the proxy or pass `-ProxyUrl`; warnings are informational |
| Menu keeps asking for input in a script | Interactive menu expects a terminal | Pass an explicit command instead of running with no arguments; EOF exits cleanly |

For detailed error-code interpretation, see [docs/symptoms.md](docs/symptoms.md)
and [docs/diagnosis.md](docs/diagnosis.md).

## Limitations

- **HTTP(S) proxies only.** SOCKS-only endpoints are rejected with a clear
  message. Most proxy clients expose a mixed HTTP port; use that.
- **Controller transport.** `proxy`, live `rules`, and probe switching require
  the Clash / mihomo HTTP(S) external controller. Unix domain sockets and
  Windows named pipes are not supported. Controller URLs must be root URLs
  without credentials, query strings, or fragments.
- **UDP/QUIC is not attributed.** Windows does not expose remote UDP peers
  through `Get-NetUDPEndpoint` or `netstat`, so `monitor` samples established
  TCP connections only. Absence of direct TCP evidence is not proof that no
  QUIC connection exists; a lack of proxy rows is not proof the proxy is used.
- **Sampling cadence.** The loop targets roughly 250 ms between samples, but
  CIM cmdlet latency can stretch ticks. Short-lived TLS connections may be
  missed. Sample longer and trigger the request yourself.
- **Process names may need elevation.** Without elevation, protected process
  names can appear as `?`; `monitor` still reports PID and remote endpoint.
- **Selector-only switching.** `proxy probe` / `exit-probe.ps1` switch nodes
  only in `Selector` groups. `URLTest`, `Fallback`, and similar groups are
  managed by the core. An exit-IP probe failure shows `FAIL` but does not by
  itself change the final exit code if switching and restoration succeeded.
- **YAML-lite rule parser.** `rules --config` reads block-style `- ` entries
  in the top-level `rules:` list (or every `- ` line when no `rules:` key is
  present). Double-quoted fields may contain commas, and trailing comments
  after whitespace before `#` are ignored. **Inline YAML objects, anchors, and
  aliases are not supported**, and rules with an empty policy are skipped.
  Rule types requiring live routing data (`GEOIP`, `GEOSITE`, `RULE-SET`,
  `IP-CIDR`, `PROCESS-NAME`, and so on) are counted as skipped and do not stop
  the first-match search. A malformed regular expression in a regex rule is
  treated as a non-match (`$false`), not as a skipped rule. For the loaded
  configuration, use live mode.
- **GeoIP is not Google's opinion.** Exit IP country/ASN comes from
  third-party databases. A node labelled "US" or showing "US" in GeoIP can
  still be rejected by Google.
- **Region results are request-specific.** `region` sends one request with your
  key to the configured base URL/path. An HTTP 200 means that request was not
  location-rejected; credential/auth/permission/quota/invalid-request errors
  leave the region unknown. A custom `--base-url` sends your key to that host;
  only use hosts you trust.
- **WinINET vs WinHTTP vs environment.** `doctor` reads the per-user WinINET
  setting and proxy environment variables; it prints WinHTTP configuration for
  information. Many Go/Node/Electron helpers read none of them.
- **Windows coverage.** Tested on Windows 11 x64 with Windows PowerShell 5.1
  and PowerShell 7 (see [docs/verification.md](docs/verification.md) for exact
  runs). Windows 10, ARM64, elevated runs, and live Google/controller
  integrations were not verified in this environment.
- **No access-control bypass.** Region and account entitlement decisions are
  made server-side and cannot be changed by this project.

## Security & Privacy

- **Secrets stay out of command lines where possible.** Prefer environment
  variables: `GEMINI_API_KEY` (or `GOOGLE_API_KEY`) for `region` and
  `CLASH_SECRET` for the controller. `.\arf.ps1 region` rejects `--api-key`
  without echoing its value. `--clash-secret` exists for direct tool use but is
  visible in process listings/shell history; use `CLASH_SECRET` instead.
- **API key handling.** `region` sends the key only in the `x-goog-api-key`
  request header to the configured base URL (default
  `https://generativelanguage.googleapis.com`), never in the URL. It never
  prints the key; if the server echoes the key in a message, the tool replaces
  it with `***`. A custom `--base-url` changes where the key is sent.
- **Proxy/controller input validation and redaction.** Proxy and controller
  URLs containing credentials (`user:pass@`) are rejected without echoing the
  value. Displayed proxy values and PAC URLs are stripped of credentials,
  paths, queries, and fragments. `NO_PROXY` is displayed as-is because it is a
  list of host patterns, not a secret.
- **Controller security.** The external controller is contacted directly
  (never through the proxy). Keep it bound to loopback, set a controller
  secret, and do not expose it on `0.0.0.0`. A plain `http://` controller
  transmits its bearer secret unencrypted over the network; loopback or HTTPS
  is strongly preferred.
- **Sensitive output.** `proxy chains` may print destination hostnames from
  your traffic; `monitor` raw logs contain process names, PIDs, and remote
  endpoints. Treat shared screenshots and log files as sensitive. No tool
  uploads logs or telemetry.
- **Minimal side effects.** Diagnostics do not modify the execution policy,
  system proxy, WinHTTP, firewall, registry, application files, account data,
  licensing, or authentication. The only temporary state changes are:
  - `proxy probe` / `exit-probe.ps1` switches a Selector group node by node and
    restores the original selection in a `finally` block (restore failure is
    reported and exits `1`);
  - `launch` / `launch-with-proxy.ps1` sets proxy variables in its own process
    while starting the child and restores them afterward; only the child
    process tree inherits them.
- **No bundled credentials or bypasses.** The repository contains no nodes,
  subscriptions, accounts, API keys, or access-control bypass techniques.
  Tests use only local loopback servers and dummy placeholder values.
- **Scope.** This is a diagnostic tool. If Google rejects a region or an
  account, the tool reports that finding; it does not circumvent it.

## Contributing

Contributions that keep the project dependency-free, diagnostic in scope, and
compatible with Windows PowerShell 5.1 are welcome.

Before opening a pull request:

1. Keep the repository layout intact; every shared function belongs in
   `tools\lib\*.ps1` and is exported by `tools\AntigravityRegionFix.psm1` as
   documented.
2. Keep all `.ps1` and `.psm1` files **UTF-8 with BOM** (`EF BB BF`), and use
   full-line endings consistent with the repository. Do not use PowerShell
   7-only syntax in shared code.
3. Add deterministic regression tests to `tests\run-tests.ps1` (no external
   network, no real credentials, no destructive system changes). Reuse the
   in-process loopback HTTP server and helper functions already in the suite.
4. Run the test suite on Windows PowerShell 5.1 and PowerShell 7 when
   available:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
   pwsh -NoProfile -File .\tests\run-tests.ps1
   ```

5. Update `README.md`, the relevant files in `docs\`, and `CHANGELOG.md` for
   user-visible changes. Update `docs\verification.md` only with results you
   actually ran, including PowerShell versions and test counts.
6. Do not add real proxy nodes, credentials, bypass logic, or unnecessary
   dependencies. Preserve upstream attribution and the MIT license.

The test suite currently documents **94 tests** on Windows PowerShell 5.1 and
PowerShell 7.4.7 (see [docs/verification.md](docs/verification.md) for the
recorded runs, PowerShell versions, and what was not verified). GitHub Actions
runs the same suite on Windows with Windows PowerShell 5.1 and PowerShell 7,
plus static parsing/BOM validation and an optional PSScriptAnalyzer step when
available.

Documentation map:

- [Symptoms and error codes](docs/symptoms.md)
- [Two-sided observation](docs/diagnosis.md)
- [Layered fixes: process / transport / region](docs/fixes.md)
- [Clash rule and configuration traps](docs/clash-notes.md)
- [Ten-minute checklist](docs/checklist.md)
- [Windows notes and limitations](docs/windows.md)
- [Verification and test results](docs/verification.md)
- [Changelog](CHANGELOG.md)
- [Notices and attribution](NOTICE.md)

## License & Attribution

MIT License. See [LICENSE](LICENSE).

This repository is a Windows port of
[`jqlong17/antigravity-region-fix`](https://github.com/jqlong17/antigravity-region-fix)
(MIT), based on upstream commit `b73c81a34017fd81088e3f5c778482212191cbf6`.
Upstream copyright and license text are preserved in [LICENSE](LICENSE).
Adapted material and changes made by this port are listed in
[NOTICE.md](NOTICE.md).

This project is not affiliated with, endorsed by, or sponsored by Google,
Anthropic, the upstream author, or any proxy client vendor. Product names are
used only to describe interoperability.

## Disclaimer

This repository discusses network configuration and fault diagnosis. It does
not include or encourage account sharing, cracking, paywall circumvention, or
violating service terms. Region and account entitlement decisions are made
server-side; no client-side configuration can change them. Follow the laws of
your jurisdiction and Google's terms of service.
