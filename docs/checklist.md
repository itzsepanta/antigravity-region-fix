# Ten-minute checklist

Work through this in order. Every step has a pass condition. If a step fails,
stop and fix it there; do not skip ahead.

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
.\tools\doctor.ps1 -ProxyUrl "127.0.0.1:7897"
```

- [ ] `Proxy probe` reports `204`

Or with the built-in client:

```powershell
curl.exe -s -o NUL -w "%{http_code}`n" -x http://127.0.0.1:7897 `
  https://www.gstatic.com/generate_204
```

- [ ] Returns `204`

Fails → the proxy is not running, the port is wrong, or a rule sends this
domain to an unusable node.

---

## 2. Where is the exit? (1 minute)

```powershell
.\tools\doctor.ps1 -ProxyUrl "127.0.0.1:7897"
```

- [ ] Record `ip`, `country` and `org` (ASN) from the `Exit GeoIP` section

**Note:** `country` is a third-party database opinion. It is reference
material, not evidence that Google accepts the region.

---

## 3. Is the process using the proxy? (3 minutes)

```powershell
.\tools\netmon.ps1 -DurationSeconds 120 -ProcessFilter "your-app|language_server"
```

Make the application perform a real request while sampling runs.

- [ ] Every remote endpoint for that PID is the proxy endpoint
- [ ] No public-IP remote endpoints for that PID

Direct connections → layer 1 problem: environment variables, TUN mode, or
in-application proxy settings. See [`fixes.md`](fixes.md).

---

## 4. Do the rules cover the domain? (2 minutes)

```powershell
.\tools\rule-match.ps1 daily-cloudcode-pa.googleapis.com
.\tools\proxy-chains.ps1 cloudcode-pa
```

- [ ] The matching rule is **the one you wrote**
- [ ] `chains` contains the group you expected
- [ ] The node in `chains` is one you already verified

Fails → layer 2 problem. Read the five traps in
[`clash-notes.md`](clash-notes.md).

---

## 5. Is the region accepted? (2 minutes)

Verify with a request that carries **real credentials**. A keyless `401` or
`API_KEY_INVALID` is not evidence that the region is accepted.

```powershell
$env:GEMINI_API_KEY = "your-own-key"
.\tools\check-api-region.ps1
```

- [ ] No `User location is not supported` in the response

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
