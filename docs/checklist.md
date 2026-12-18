# Ten-minute checklist

Work through this in order. Every step has a pass condition. If a step fails,
stop and fix it there; do not skip ahead.

The commands below use the unified CLI (`.\arf.ps1`). Every command has a
direct tool-script equivalent in `tools\`; see the tables in
[`README.md`](../README.md). Prefer environment variables over command-line
options for secrets (`$env:CLASH_SECRET`, `$env:GEMINI_API_KEY`).

---

## 0. Record the scene (1 minute)

- [ ] Copy the complete error: HTTP status, `status` field, `message`
- [ ] Note the `Server` and `X-Cloudaicompanion-Trace-Id` response headers, if present
- [ ] Note the local time (you will align it with connection logs)
- [ ] Confirm whether the same account fails on a different network

**Pass condition:** you can say whether this is a 400, 401, 403 or 429, not
just "it does not work".

---

## 1. Is the proxy reachable at all? (1 minute)

```powershell
.\arf.ps1 network --proxy-url "127.0.0.1:7897"
```

- [ ] Check 3 reports `Proxy reached gstatic.com/generate_204 (HTTP 204)`
- [ ] Exit code is `0`

Or with the built-in client:

```powershell
curl.exe -s -o NUL -w "%{http_code}`n" -x http://127.0.0.1:7897 `
  https://www.gstatic.com/generate_204
```

- [ ] Returns `204`

Fails (exit code `1`) → the proxy is not running, the port is wrong, or a rule
sends this domain to an unusable node. An invalid proxy endpoint exits `2`
without changing anything.

---

## 2. Where is the exit? (1 minute)

```powershell
.\arf.ps1 doctor --skip-rules
```

- [ ] Record `IP`, `Country` and `ASN/Org` from section 4 (`Exit region`)

**Note:** `Country` is a third-party GeoIP database opinion. It is reference
material, not evidence that Google accepts the region. A warning (for example
"Could not determine the exit region") does not change the exit code by itself.

---

## 3. Is the process using the proxy? (3 minutes)

```powershell
.\arf.ps1 monitor --duration 120 --process "your-app|language_server"
```

Make the application perform a real request while sampling runs.

- [ ] Every remote endpoint for that PID is the proxy endpoint
- [ ] No public-IP remote endpoints for that PID
- [ ] If `--output` points at an existing file, pass `--force` only when you
      intend to overwrite it

Direct connections → layer 1 problem: environment variables, TUN mode, or
in-application proxy settings. See [`fixes.md`](fixes.md).

Remember the UDP/QUIC limitation: `monitor` samples established TCP connections
only, so absence of direct TCP rows is not proof that no QUIC traffic exists.

---

## 4. Do the rules cover the domain? (2 minutes)

```powershell
.\arf.ps1 rules daily-cloudcode-pa.googleapis.com
.\arf.ps1 proxy cloudcode-pa
```

Pass `--config .\config.yaml` to the first command to inspect a saved file
offline instead of the running controller's loaded rules.

- [ ] The matching rule (exit code `0`) is **the one you wrote**
- [ ] `proxy` shows a chain containing the group you expected
- [ ] The node in the chain is one you already verified

`rules` exits `2` when no offline-evaluable rule matched (or the domain was
invalid); the final `MATCH`/final policy may still apply. Exit `1` means the
rule source could not be read. Fails → layer 2 problem. Read the five traps in
[`clash-notes.md`](clash-notes.md).

---

## 5. Is the region accepted? (2 minutes)

Verify with a request that carries **real credentials**. A keyless `401` or
`API_KEY_INVALID` is not evidence that the region is accepted; the location
check was never evaluated.

```powershell
$env:GEMINI_API_KEY = "your-own-key"
.\arf.ps1 region
```

- [ ] Exit code `0`: HTTP 200, so this request was not location-rejected
- [ ] Exit code `1`: Google explicitly rejected the exit region

Exit `2` means invalid input or a credential/authentication/permission
problem; exit `3` means quota, invalid request, non-location precondition or an
unrecognized HTTP result; exit `4` means a network failure. In all of those
cases the region verdict is **not evaluated / unknown**; inspect the printed
status and message.

Still rejected → layer 3 problem. A/B test other nodes, or consider an
account-region restriction. See [`fixes.md`](fixes.md).

---

## 6. Stability observation (at least 10 minutes)

- [ ] No intermittent "works, then fails"
- [ ] The automatic latency group did not switch back to a known-bad node

Intermittent → read the stability section of [`fixes.md`](fixes.md).

---

## Quick reference: where people get stuck

| Stuck at | Check first |
|---|---|
| Step 1 fails | Is the proxy process running? Did the port change? |
| Step 3 shows direct connections | Is that process written in Go or Node? Was it started from a shortcut? |
| Step 4 finds no matching rule | Does the domain have a prefix variant? Did a broad rule win first? |
| Step 4 changed nothing | Did you edit the runtime config? Did you reload it? |
| Step 5 stays 400 | Is the node's ASN rejected by Google? Is the account region restricted? |
| Fixed, then it came back | Latency-group drift, or a subscription update renamed the nodes |
