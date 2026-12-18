# Two-sided observation: is the process actually using the proxy?

## Why one side is not enough

- Looking only at the proxy core's connection list cannot see traffic that
  bypassed the proxy. It suffers from survivorship bias.
- Looking only at operating-system connections cannot tell you which node
  ultimately carried a connection, or whether the rules routed it as intended.

**Observe both sides and compare them.** Only then can you answer "is anything
slipping through?".

## Data sources

### Side A: the proxy core (Clash / mihomo)

Most cores expose an HTTP external controller. This port uses that API:

```powershell
$env:CLASH_API = "http://127.0.0.1:9090"
$env:CLASH_SECRET = "your-controller-secret"
.\arf.ps1 proxy
# Or call the tool script directly:
.\tools\proxy-chains.ps1
```

Add `--json` (CLI) or `-Json` (direct script) to emit a single JSON object
for automation; exit codes stay the same.

Each connection has three important fields:

| Field | Use |
|---|---|
| `metadata.host` | Destination domain |
| `chains` | **Group chain**. The last entry is the policy group; the entry before it is the actual node |
| `metadata.process` | Originating process (only populated when the core enables process matching) |

`chains` is the most valuable field in this method: it tells you which rule
sent the domain into which group, and which node carried it.

On Windows, only the HTTP(S) controller is supported. Unix sockets and named
pipes are not used by these scripts. Enable the HTTP external controller in the
proxy client and keep it bound to loopback. Controller URLs must be root
HTTP(S) URLs with no embedded credentials, query string, or fragment.

### Side B: the operating system

On Windows the sampler uses `Get-NetTCPConnection`:

```powershell
.\arf.ps1 monitor --duration 120 --process "YourApp|helper|language_server"
# Or:
.\tools\netmon.ps1 -DurationSeconds 120 -ProcessFilter "YourApp|helper|language_server"
```

An existing `--output` log file is protected: the tool exits `2` unless you
pass `--force` (`-Force` on the direct script). If only some sampling ticks
fail, the run warns and exits `0`; if every tick fails, it exits `1`.

Classification is simple:

- Remote endpoint equals `proxy-host:port` (for example `127.0.0.1:7897`) →
  the process is **using the proxy**.
- Remote endpoint is a public IP → the process is **connecting directly**;
  investigate.
- Remote endpoint is another loopback port (`127.0.0.1:50051`) or a LAN address
  → local IPC, ignore.

## Complete flow

```powershell
# 1. Start sampling for two minutes
.\arf.ps1 monitor --duration 120 --process "Antigravity|language_server"

# 2. Make the application perform a real request (send a message, trigger a fetch)

# 3. Inspect the A side: which group and node carried the domain
.\arf.ps1 proxy cloudcode-pa

# 4. The B-side summary is printed when monitor finishes
```

## How to read the result

| Observation | Interpretation |
|---|---|
| A side has the connection, B side shows the proxy endpoint | Normal. The problem is in the region layer |
| A side has nothing, B side shows a direct public connection | The process bypassed the proxy (layer 1). Check its environment and proxy settings |
| A side has the connection, but `chains` contains an unexpected node | Rule coverage or rule order problem (layer 2) |
| Neither side shows it | The request may have used UDP/QUIC, or it was never sent |

## Sampling notes

- **Sample frequently.** The loop targets ~250 ms because a TLS connection may
  live for only a second. Windows CIM latency can stretch individual ticks;
  short flows can still be missed.
- **TCP only.** Some clients use QUIC over UDP 443. Windows does not expose
  remote UDP peers through `Get-NetUDPEndpoint` or `netstat`, so this port
  cannot produce UDP direct-connection evidence. Absence of a direct TCP
  connection is not proof that QUIC was unused.
- **Keep timestamps.** You need to align "the user clicked Send" with "the
  connection appeared".
- **Reduce noise.** Do not run sync clients, updaters or other AI tools during
  sampling, or attribution becomes unreliable.
- **Classify by PID, not application name.** Several processes can share a
  product name.

## A counterintuitive example

Some GUI applications send their main process through the system proxy, while
a **child process** (language server, updater, telemetry) is written in Go or
Node and reads only environment variables. The UI log looks healthy, but the
process doing the real work connects directly.

This is why side B must be grouped by **PID**, not by application name. It is
also why `.\arf.ps1 launch` (`tools\launch-with-proxy.ps1`) exists: it puts the
proxy variables into the process environment of the application it starts and
restores its own variables afterward.
