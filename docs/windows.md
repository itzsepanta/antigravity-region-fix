# Windows notes and limitations

This page covers the parts that behave differently from the upstream Unix
instructions, and the places where a Windows check can produce a misleading
answer.

---

## Requirements

| Item | Supported |
|---|---|
| Windows | Windows 10 or 11. x64 was tested; ARM64 should work but was not tested |
| PowerShell | Windows PowerShell 5.1, or PowerShell 7+ |
| Python / Node / Bash | Not required |
| Administrator | Not required; helpful for process names |
| Proxy client | Any HTTP(S) proxy on a local port; Clash / mihomo controller optional |

The scripts are tested against Windows PowerShell 5.1. They avoid syntax that
only exists in PowerShell 7 (`??`, ternary `? :`, `-Parallel`), so the same
files run on both editions.

---

## Getting the scripts to run

### Execution policy

A fresh Windows installation usually blocks unsigned scripts:

```
...\Setup.ps1 cannot be loaded because running scripts is disabled on this system.
```

Use a per-process bypass — this does not change the machine configuration:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Setup.ps1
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

`tools\AntigravityRegionFix.psm1` dot-sources `tools\lib\*.ps1`. Copy or clone
the whole repository; copying a single script out of `tools\` will fail with a
module-not-found error.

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

`doctor.ps1` reads the environment variables and the per-user WinINET value,
and prints both. It does **not** change either. Use
`netsh winhttp show proxy` yourself when a service is involved.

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

`netmon.ps1` uses `Get-NetTCPConnection`. Notes:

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

`proxy-chains.ps1`, live `rule-match.ps1` and `exit-probe.ps1` talk to the
**HTTP external controller**:

```powershell
$env:CLASH_API = "http://127.0.0.1:9090"
$env:CLASH_SECRET = "your-controller-secret"
```

- Only `http://` controllers are implemented. Unix domain sockets (common on
  macOS and Linux) and Windows named pipes are **not** supported.
- Client defaults differ. Clash Verge, Clash for Windows and mihomo GUI builds
  do not all use port 9090; read the port from the client's settings and set
  `CLASH_API` accordingly.
- Keep the controller bound to loopback. Do not expose it on `0.0.0.0`.
- The controller requests deliberately bypass the proxy (`-NoProxy`); otherwise
  a broken proxy would also break the diagnostic.

`exit-probe.ps1` switches nodes in a `Selector` group one at a time and
restores the original selection in a `finally` block, including when you press
Ctrl+C. If the process is killed outright, re-select the node manually.

---

## Differences from the upstream Unix tools

| Upstream | This port | Reason |
|---|---|---|
| `doctor.sh` (bash + curl) | `tools\doctor.ps1` | No Bash dependency; uses `System.Net.Http` |
| `netmon.sh` (`lsof`/`ss` parsing) | `tools\netmon.ps1` (`Get-NetTCPConnection`) | Those tools do not exist on Windows |
| `proxy-chains.sh` | `tools\proxy-chains.ps1` | Same controller API, PowerShell HTTP client |
| `exit-probe.sh` | `tools\exit-probe.ps1` | Same A/B method, PowerShell HTTP client |
| `rule-match.py` (PyYAML) | `tools\rule-match.ps1` | No Python or YAML module; a strict subset parser |
| `curl -x` examples | `Invoke-HttpRequest -Proxy` | One code path for proxy and direct requests |

The rule parser intentionally understands only the top-level `rules:` list of
a Clash-style configuration. It reports rule types it cannot evaluate offline
(`GEOIP`, `GEOSITE`, `RULE-SET`, `IP-CIDR`, `PROCESS-NAME`, and so on) instead
of guessing their result. For a definitive answer, use the live mode that asks
the running core, or read `proxy-chains.ps1` output after a real request.

---

## Common Windows-specific failures

| Symptom | Cause | Fix |
|---|---|---|
| `running scripts is disabled` | Execution policy | `-ExecutionPolicy Bypass` for the process, or `RemoteSigned` per user |
| `... is not recognized as the name of a cmdlet` | Script copied without `tools\lib` | Keep the repository layout |
| `Access is denied` while resolving process names | Not elevated | Run an elevated window, or accept PID-only output |
| Proxy works in the terminal, app still fails | App started from a shortcut, not from the terminal | TUN mode, in-app proxy setting, or `launch-with-proxy.ps1` |
| `doctor.ps1` says proxy OK, `proxy-chains.ps1` cannot connect | Controller disabled or on a different port | Enable the HTTP controller and set `CLASH_API` |
| `exit-probe.ps1` lists no groups | No `Selector` groups, or controller unreachable | Create a `select` group for the nodes you test |
| All checks pass, Google still returns 400 | Exit ASN rejected, or account-region restriction | A/B test nodes; test the account on another network |

---

## Privacy and safety

- The tools read local configuration and make outbound requests. They do not
  upload logs anywhere.
- `check-api-region.ps1` sends **your** key only to
  `generativelanguage.googleapis.com`, in the `x-goog-api-key` header. It is
  never written to disk, never placed in a URL, and redacted from output.
- `proxy-chains.ps1` may print destination hostnames from your own traffic.
  Treat its output as sensitive when sharing screenshots.
- No script modifies the registry, the system proxy, application binaries, or
  account data. `exit-probe.ps1` is the only tool that changes proxy state, and
  it restores it.
