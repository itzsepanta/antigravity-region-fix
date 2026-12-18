# Google AI region-error diagnostics (Windows edition)

[![Windows CI](https://github.com/itzsepanta/antigravity-region-fix/actions/workflows/windows-ci.yml/badge.svg)](https://github.com/itzsepanta/antigravity-region-fix/actions/workflows/windows-ci.yml)

> Typical symptom:
> `HTTP 400 FAILED_PRECONDITION — User location is not supported for the API use.`
>
> Seen with Antigravity, Gemini Code Assist, the Gemini API, and IDE plugins
> that use Google AI backends.

This repository is a **Windows port** of
[`jqlong17/antigravity-region-fix`](https://github.com/jqlong17/antigravity-region-fix).
It keeps the upstream diagnostic method and reimplements the tools in pure
PowerShell for Windows PowerShell 5.1 and PowerShell 7+.

It deliberately contains **no nodes, subscriptions, accounts, patches, or
bypass techniques**. It provides two things:

1. **A way to tell the failures apart** — no proxy at all, wrong exit path, or
   an account/region entitlement limit — within about ten minutes.
2. **Command-line tools** that turn that reasoning into repeatable checks.

The tools are read-only. They do not change system proxy settings, application
files, account data, licensing, or binaries. The only exception is
`exit-probe.ps1`, which temporarily switches a proxy group and restores the
original selection.

---

## Quick start

Requirements: Windows 10 or 11, Windows PowerShell 5.1 or PowerShell 7+.
Python, Node and Bash are **not** required. Administrator rights are not
required, although an elevated window lets `netmon.ps1` resolve more process
names.

```powershell
git clone https://github.com/itzsepanta/antigravity-region-fix.git
cd antigravity-region-fix

# 1. Validate the environment (read-only)
.\Setup.ps1

# 2. First diagnostic pass
.\tools\doctor.ps1

# 3. While the application makes a request, sample connections for 2 minutes
.\tools\netmon.ps1 -DurationSeconds 120 -ProcessFilter "Antigravity|language_server"

# 4. Which node actually carries the traffic?
.\tools\proxy-chains.ps1 cloudcode-pa

# 5. Which rule matches this domain?
.\tools\rule-match.ps1 daily-cloudcode-pa.googleapis.com
```

If PowerShell refuses to run the scripts because of the execution policy, use
a per-process bypass:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\doctor.ps1
```

Or, if you prefer a persistent per-user setting, run once:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

Files downloaded as a ZIP may also carry the Mark-of-the-Web. If they are
blocked, review them first and then unblock the scripts:

```powershell
Get-ChildItem -Recurse -Include *.ps1, *.psm1 | Unblock-File
```

---

## What the symptom means

| Observation | More likely cause | Next step |
|---|---|---|
| Request times out, no response body | The process is not using the proxy at all | Check the process environment and rules |
| Returns `400` in about a second with `User location is not supported` | The request reached Google, and Google rejected the **exit region** | Check the exit IP and node |
| Returns `400 API_KEY_INVALID` | The request path works, but the **credential is invalid**. The location check was not evaluated | Check the key and account |
| Returns `401` / `403` | Authentication or permission problem, not a region verdict | Check sign-in state and project access |
| Returns `429` | Quota or rate limit | Reduce rate or change quota |
| Only some features fail | Different domains use different rules; rule coverage has a gap | Check rule matches and chains |

The key distinction: **a `400` response proves the connection works.** The
problem is not a blocked tunnel; it is Google's opinion about where the request
comes from — or a credential/permission problem that prevented that opinion
from being formed.

> **Correction to the upstream table:** upstream says a `400 API_KEY_INVALID`
> means "the region check passed". That is not reliable. Most Google APIs
> authenticate before they evaluate location, so a credential error leaves the
> region **unknown**, not approved. Only a request with valid credentials can
> produce a region verdict. `tools\check-api-region.ps1` is built around this
> rule.

---

## The three-layer funnel

Diagnose in layers. Do not change three things at once.

```
1. Process layer     Is the application using the proxy at all?
                     | yes
2. Transport layer   Does the proxy route these domains as intended?
                     | yes
3. Region layer      Does Google accept the exit region?
```

| Layer | Typical failure | Observation |
|---|---|---|
| 1. Process | Go, Node and some Electron helpers ignore the Windows system proxy; GUI apps started from the Start menu may have no `HTTPS_PROXY` | `tools\netmon.ps1` |
| 2. Transport | A prefix domain is not a subdomain; a broad rule wins first; the edited file was never loaded | `tools\proxy-chains.ps1`, `tools\rule-match.ps1` |
| 3. Region | The node is named "United States", but Google's GeoIP places it elsewhere; datacenter ranges are often rejected | `tools\exit-probe.ps1`, `tools\check-api-region.ps1` |

### Three common misjudgments

1. **Node name is not region.** "US node 01" is the provider's label. Google
   uses its own geolocation data, and several third-party databases agreeing on
   "US" is not proof that Google agrees.
2. **A request without valid credentials cannot judge the region.** A `401` or
   `API_KEY_INVALID` response only tells you authentication failed. Use a real
   key for the region check, and remember that even a successful request only
   speaks for that key, project and endpoint.
3. **Editing a configuration file is not the same as loading it.** Check the
   rules that the running core actually loaded, then check which chain the
   connection used. An intermediate merge/override layer can silently discard
   fields it does not understand.

---

## Tools

All scripts are in `tools\`. They import a shared module
(`tools\AntigravityRegionFix.psm1`); keep the folder structure intact.

| Windows tool | Purpose | Upstream equivalent |
|---|---|---|
| `tools\doctor.ps1` | One-shot check: proxy variables, WinINET settings, proxy reachability, exit GeoIP, rule matches for key Google AI domains | `doctor.sh` |
| `tools\netmon.ps1` | Samples established TCP connections and separates proxied traffic from direct public-Internet traffic | `netmon.sh` |
| `tools\proxy-chains.ps1` | Active connection table from the proxy controller: host, matched rule, group/node chain | `proxy-chains.sh` |
| `tools\rule-match.ps1` | First-match rule evaluation, offline from a YAML file or live from the running core | `rule-match.py` |
| `tools\exit-probe.ps1` | Switches each node in a Selector group, records exit IP/country/ASN, restores the original selection | `exit-probe.sh` |
| `tools\check-api-region.ps1` | Sends one real Google AI request with your own key and classifies the result | *(new in this port)* |
| `tools\launch-with-proxy.ps1` | Starts an application with `HTTP_PROXY`/`HTTPS_PROXY` in its process environment | *(new in this port)* |
| `Setup.ps1` | Read-only environment validation | *(new in this port)* |

### Proxy controller setup

`proxy-chains.ps1`, `rule-match.ps1` (live mode) and `exit-probe.ps1` need the
Clash / mihomo **HTTP external controller**:

```powershell
$env:CLASH_API = "http://127.0.0.1:9090"   # default
$env:CLASH_SECRET = "your-controller-secret"
```

Only HTTP(S) controllers are supported. Unix sockets and Windows named pipes
are not used by these scripts.

### Real region check

```powershell
$env:GEMINI_API_KEY = "your-own-key"
.\tools\check-api-region.ps1
```

The key is sent in the `x-goog-api-key` header, never in the URL, and is never
printed. Do not paste secrets into a shared terminal history; an environment
variable keeps them out of the command line.

Exit codes: `0` accepted, `1` region rejected, `2` credential/auth/permission
problem, `3` quota or unknown result, `4` network failure.

### Launching an application with the proxy environment

```powershell
.\tools\launch-with-proxy.ps1 "C:\Path\To\Antigravity.exe"
```

Only that process tree inherits the variables. A shortcut started later from
the Start menu will not. For application arguments that begin with `-`, use
`--%` or pass an array:

```powershell
.\tools\launch-with-proxy.ps1 "C:\Path\App.exe" -Arguments @('--proxy-server=http://127.0.0.1:7897')
```

---

## Windows-specific limits

- **HTTP(S) proxies only.** SOCKS-only endpoints are rejected with a clear
  error. Most proxy clients expose a mixed port that accepts HTTP; use that.
- **UDP/QUIC cannot be attributed.** Windows does not expose remote UDP peers
  through `Get-NetUDPEndpoint` or `netstat`, so `netmon.ps1` only samples
  established TCP connections. A lack of direct TCP evidence is not proof that
  no QUIC connection exists.
- **Sampling cadence.** The loop targets ~250 ms, but CIM cmdlet latency can
  make ticks longer. Short-lived TLS connections may be missed.
- **WinINET and WinHTTP are different.** `doctor.ps1` reads the per-user
  WinINET setting (the one shown in Settings) and prints `netsh winhttp show
  proxy` for comparison. Many tools read neither.
- **Selector-only switching.** `exit-probe.ps1` can switch nodes only in a
  `Selector` group. `url-test`, `fallback` and similar groups are managed by
  the core.

See [`docs/windows.md`](docs/windows.md) for details and troubleshooting.

---

## Documentation

- [Symptoms and error codes](docs/symptoms.md)
- [Two-sided observation](docs/diagnosis.md)
- [Layered fixes: process / transport / region](docs/fixes.md)
- [Clash rule and configuration traps](docs/clash-notes.md)
- [Ten-minute checklist](docs/checklist.md)
- [Windows notes and limitations](docs/windows.md)
- [Verification and test results](docs/verification.md)

Suggested order: `symptoms.md` → `checklist.md` → the relevant section of
`fixes.md` → `windows.md` when a platform detail matters.

---

## Tests

The test suite uses no Pester, no external network and no Python. It starts a
local loopback HTTP server to test requests, headers, proxy handling and
timeouts, then runs each tool in a child process to verify exit codes.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

GitHub Actions runs the same suite on Windows with both Windows PowerShell 5.1
and PowerShell 7. See [`docs/verification.md`](docs/verification.md) for the
recorded local results and what was not tested.

---

## License and attribution

MIT. Upstream copyright and license text are preserved in [`LICENSE`](LICENSE).
Adapted material and the changes made by this port are listed in
[`NOTICE.md`](NOTICE.md).

## Disclaimer

This repository discusses network configuration and fault diagnosis. It does
not include or encourage account sharing, cracking, paywall circumvention, or
violating service terms. Region and account entitlement decisions are made
server-side; no client-side configuration can change them. Follow the laws of
your jurisdiction and Google's terms of service.
