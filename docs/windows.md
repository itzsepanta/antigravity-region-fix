# Windows notes and limitations

This page covers the parts that behave differently from the upstream Unix
instructions, and the places where a Windows check can produce a misleading
answer.

---

## Requirements

| Item | Supported |
|---|---|
| Windows | Windows 10 or 11. Windows 11 x64 was tested; Windows 10 and ARM64 were not tested |
| PowerShell | Windows PowerShell 5.1, or PowerShell 7+ (tested with Windows PowerShell 5.1.26100.9492 and PowerShell 7.4.7) |
| Python / Node / Bash | Not required |
| Administrator | Not required; helpful for process names |
| Proxy client | Any HTTP(S) proxy on a local port; Clash / mihomo HTTP(S) controller optional |

The scripts are tested on Windows PowerShell 5.1 and PowerShell 7.4.7. They
avoid syntax that only exists in PowerShell 7 (`??`, ternary `? :`,
`-Parallel`), so the same files run on both editions.

---

## Getting the scripts to run

### Execution policy

The recommended entry point is the unified CLI `.\arf.ps1`. It dispatches to
the same tool scripts and has the same requirements. `Setup.ps1` is an
optional environment check, not a prerequisite.

A fresh Windows installation usually blocks unsigned scripts:

```
...\arf.ps1 cannot be loaded because running scripts is disabled on this system.
```

Use a per-process bypass — this does not change the machine configuration:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\arf.ps1 doctor
```

If you run many commands, either start one session with the bypass and work
inside it:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass
```

or set a per-user policy once:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

`RemoteSigned` runs local scripts and requires a signature only for files
downloaded from the Internet.

### Mark-of-the-Web

Files extracted from a ZIP may carry an alternate data stream that makes
PowerShell treat them as downloaded. Review the files first, then unblock:

```powershell
Get-ChildItem -Recurse -Include *.ps1, *.psm1 | Unblock-File
```

### Folder structure

`arf.ps1`, `tools\AntigravityRegionFix.psm1`, and `tools\lib\*.ps1` (the module
dot-sources the library files). Copy or clone the whole repository; copying a
single script out of the folder will fail with a module-not-found error.

Paths containing spaces, brackets or non-ASCII characters are supported. The
test suite creates a temporary directory whose name contains all three and
loads a rule file from it.

---

## Which proxy setting does a program read?

Windows has at least four different proxy mechanisms. They are not
synchronised.

| Mechanism | Where it lives | Who reads it |
|---|---|---|
| Environment variables | Process environment | Go, Rust, Node (with support), curl, many CLIs |
| WinINET (per-user) | `HKCU\...\Internet Settings` | Internet Explorer, Edge, .NET `WebRequest` defaults, apps using `WinHttpGetIEProxyConfigForCurrentUser` |
| WinHTTP (machine) | `netsh winhttp` | Services and some system components |
| In-application setting | Application config | That application only, highest precedence |

`doctor.ps1` (or `.\arf.ps1 doctor`) reads the environment variables and the
per-user WinINET value, and prints both (proxy values are displayed with
credentials, paths, queries and fragments stripped). It does **not** change
either. Use `netsh winhttp show proxy` yourself when a service is involved;
`doctor` `-SkipWinHttp` suppresses its informational WinHTTP output.

Consequences:

- Setting the Windows Settings proxy does **not** automatically affect a Go
  language server or a Node helper.
- Setting `HTTPS_PROXY` in one terminal does **not** affect an application
  started from the Start menu or a desktop shortcut. That process gets a fresh
  environment from Explorer.
- TUN mode captures traffic below all of these mechanisms, which is why it is
  the most reliable option — and why it needs bypass rules for local and LAN
  traffic.

---

## Process-level observation

`netmon.ps1` (or `.\arf.ps1 monitor`) uses `Get-NetTCPConnection`. Notes:

- **Existing logs are protected.** `-OutputFile` / `--output` pointing at an
  existing file is rejected (exit code `2`) unless `-Force` / `--force` is
  given. Logs are not overwritten silently.
- **Established TCP only by default.** Listening sockets are not interesting
  for this diagnosis; the tool filters to established connections.
- **Process names need access rights.** Without elevation, the owning process
  of some connections cannot be resolved; the tool still reports the remote
  address and PID. Run an elevated window if names matter.
- **UDP/QUIC is not attributed.** `Get-NetUDPEndpoint` returns local endpoints
  only; Windows exposes no remote UDP peer through the documented cmdlets or
  through `netstat -ano`. If a client uses HTTP/3, you will see no TCP
  connection even though traffic is flowing. **Absence of direct TCP evidence
  is not proof that no direct connection exists.**
- **Sampling is not continuous.** The loop targets roughly 250 ms between
  samples; CIM queries can take longer under load. A TLS connection that lives
  for 300 ms can be missed. Sample longer, and trigger the request yourself so
  the timing is known.
- **Classify by PID.** Two processes of the same product can have different
  proxy behaviour (main process via WinINET, helper via environment).

`netmon.ps1` writes a pipe-delimited UTF-8 log (`timestamp|pid|process|remote`)
so you can re-analyse a capture later without re-running it.

---

## Clash / mihomo controller

`proxy-chains.ps1`, live `rule-match.ps1` and `exit-probe.ps1` (via
`.\arf.ps1 proxy`, `.\arf.ps1 rules`, and `.\arf.ps1 proxy probe`) talk to the
**HTTP(S) external controller**. `proxy-chains.ps1 -Json` and
`rule-match.ps1 -Json` (CLI `--json`) emit one JSON object for automation.

```powershell
$env:CLASH_API = "http://127.0.0.1:9090"
$env:CLASH_SECRET = "your-controller-secret"
```

- Only `http://` and `https://` controllers are implemented. Controller URLs
  must be root URLs with no embedded credentials, query string, fragment, or
  non-root path; invalid URLs are rejected without echoing their value. Unix
  domain sockets (common on macOS and Linux) and Windows named pipes are
  **not** supported.
- Client defaults differ. Clash Verge, Clash for Windows and mihomo GUI builds
  do not all use port 9090; read the port from the client's settings and set
  `CLASH_API` accordingly.
- Keep the controller bound to loopback. Do not expose it on `0.0.0.0`. A plain
  `http://` controller sends its bearer secret unencrypted; use loopback or
  `https://` when the controller is not local.
- The controller requests deliberately bypass the proxy; otherwise a broken
  proxy would also break the diagnostic.

`exit-probe.ps1` switches nodes in a `Selector` group one at a time and
restores the original selection in a `finally` block when a switch or probe
fails, and on a normal exit. If restoration itself fails (for example the
original selection was empty or the controller returned an error), the tool
warns and exits `1`. If the process is killed outright, re-select the node
manually in the proxy client.

`exit-probe.ps1 -ListGroups` (CLI `.\arf.ps1 proxy list`) unwraps the
controller's `{"proxies": {...}}` response before printing groups.

---

## Differences from the upstream Unix tools

| Upstream | This port | Reason |
|---|---|---|
| manual workflow | `arf.ps1` unified CLI + interactive menu | One entry point with consistent options, help and exit codes; dispatches to the same tools |
| `doctor.sh` (bash + curl) | `tools\doctor.ps1` | No Bash dependency; uses `System.Net.Http` |
| `netmon.sh` (`lsof`/`ss` parsing) | `tools\netmon.ps1` (`Get-NetTCPConnection`) | Those tools do not exist on Windows |
| `proxy-chains.sh` | `tools\proxy-chains.ps1` | Same controller API, PowerShell HTTP client |
| `exit-probe.sh` | `tools\exit-probe.ps1` | Same A/B method, PowerShell HTTP client |
| `rule-match.py` (PyYAML) | `tools\rule-match.ps1` | No Python or YAML module; a strict subset parser |
| `curl -x` examples | `Invoke-HttpRequest -Proxy` | One code path for proxy and direct requests |

The rule parser intentionally understands only the top-level `rules:` list of
a Clash-style configuration, with block-style `- ` entries. Double-quoted
fields may contain commas; trailing ` #` comments are ignored. **Inline YAML
objects, anchors, and aliases are not supported**, and rules with an empty
policy are skipped. It reports rule types it cannot evaluate offline
(`GEOIP`, `GEOSITE`, `RULE-SET`, `IP-CIDR`, `PROCESS-NAME`, and so on) instead
of guessing their result; a malformed regular expression in a regex rule is
treated as a non-match (`$false`). For a definitive answer, use the live mode
that asks the running core, or read `proxy-chains.ps1` output after a real
request.

The launcher `tools\launch-with-proxy.ps1` (`.\arf.ps1 launch`) sets
`HTTP_PROXY`, `HTTPS_PROXY` and `NO_PROXY` in its own environment while
starting the application, then restores them. Existing `NO_PROXY` entries are
preserved, merged with `localhost,127.0.0.1,::1`, trimmed and deduplicated.

---

## Common Windows-specific failures

| Symptom | Cause | Fix |
|---|---|---|
| `running scripts is disabled` | Execution policy | `-ExecutionPolicy Bypass` for the process, or `RemoteSigned` per user |
| `... is not recognized as the name of a cmdlet` | Script copied without `tools\lib` | Keep the repository layout |
| `Access is denied` while resolving process names | Not elevated | Run an elevated window, or accept PID-only output |
| Proxy works in the terminal, app still fails | App started from a shortcut, not from the terminal | TUN mode, in-app proxy setting, or `.\arf.ps1 launch "C:\path\to\app.exe"` |
| `doctor` says proxy OK, `proxy` cannot connect | Controller disabled or on a different port | Enable the HTTP(S) controller and set `CLASH_API` |
| `proxy list` lists no groups | No groups, or controller unreachable | Create a `select` group for the nodes you test |
| `proxy probe` cannot switch nodes | Group is `URLTest` / `Fallback`, not `Selector` | Create or choose a `Selector` group; the core manages automatic groups |
| All checks pass, Google still returns 400 | Exit ASN rejected, or account-region restriction | A/B test nodes; test the account on another network |

---

## Privacy and safety

- The tools read local configuration and make outbound requests. They do not
  upload logs anywhere and contain no telemetry.
- `check-api-region.ps1` / `.\arf.ps1 region` sends **your** key in the
  `x-goog-api-key` header to the configured API base URL, which defaults to
  `https://generativelanguage.googleapis.com`. A custom `-BaseUrl` /
  `--base-url` sends the key to that host instead; only use hosts you trust.
  The key is never written to disk, never placed in a URL, and is redacted
  from output (including echoed server messages).
- `.\arf.ps1 region` rejects `--api-key` so the key stays off the command
  line; prefer `GEMINI_API_KEY` (or `GOOGLE_API_KEY`). Prefer `CLASH_SECRET`
  over `--clash-secret` for the same reason.
- `proxy-chains.ps1` may print destination hostnames from your own traffic;
  `monitor` raw logs contain timestamps, PIDs, process names, and remote
  endpoints. Treat output and logs as sensitive when sharing screenshots.
- No script modifies the registry, system proxy, WinHTTP configuration,
  firewall, application files, or account data. `exit-probe.ps1` temporarily
  changes the selected node of a `Selector` group and restores it;
  `launch-with-proxy.ps1` sets proxy environment variables in its own process
  only while starting the child application and restores them afterward.
