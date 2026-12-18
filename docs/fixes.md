# Layered fixes

Fix in funnel order. Verify each layer before moving on; do not change three
things at once.

---

## Layer 1: make the process actually use the proxy

### First, determine what the program reads

| Program type | Reads the Windows system proxy? | Reads environment variables? | Notes |
|---|---|---|---|
| Electron / Chromium | Usually, through Chromium's network stack | Partially | Depends on launch flags and `session.setProxy` |
| Go programs | **No** | Yes: `HTTP_PROXY` / `HTTPS_PROXY` | Many language servers and CLIs are in this category |
| Node.js | **No** | Only with explicit runtime support | Behaviour varies by runtime and version; verify per tool |
| Native Windows apps | Sometimes (WinINET-aware apps) | Depends on implementation | Services may use WinHTTP instead |

**Conclusion: setting the system proxy does not guarantee that every child
process uses it.**

### Three reliable fallbacks

1. **Environment variables** (lightest)

   ```powershell
   $env:HTTPS_PROXY = "http://127.0.0.1:7897"
   $env:HTTP_PROXY  = "http://127.0.0.1:7897"
   $env:NO_PROXY    = "localhost,127.0.0.1,::1"
   & "C:\Path\To\YourApp.exe"
   ```

   Or let the launcher do it:

   ```powershell
   .\tools\launch-with-proxy.ps1 "C:\Path\To\YourApp.exe"
   ```

   A GUI application started by double-clicking a desktop shortcut does
   **not** inherit variables from your terminal. It must be started from the
   process that has them, or receive the setting another way.

2. **TUN / transparent proxy** (most complete)

   Enable TUN mode in the proxy client so traffic is captured at the system
   layer, independent of whether each program is proxy-aware. The trade-off is
   a larger capture scope: configure bypass rules so local services and the
   internal network are not affected.

3. **In-application proxy settings**

   Some IDEs and plugins accept an explicit proxy address. This has the highest
   precedence for that application and a precise scope.

### Verify

```powershell
.\tools\netmon.ps1 -DurationSeconds 60 -ProcessFilter "YourApp"
```

Look at the remote addresses for that PID. A public IP means something is
still connecting directly. Remember the UDP/QUIC limitation described in
[`windows.md`](windows.md).

---

## Layer 2: make the proxy route traffic as intended

Failures at this layer are almost always **rule coverage**, not "the proxy is
broken".

### Frequently missed domains (AI clients)

The Google AI / Code Assist family commonly includes:

```
generativelanguage.googleapis.com      # Gemini API
cloudcode-pa.googleapis.com            # Code Assist main endpoint
daily-cloudcode-pa.googleapis.com      # Daily frontend, note the prefix
staging-cloudcode-pa.googleapis.com    # Staging
cloudaicompanion.googleapis.com        # Agent-style endpoints
aistudio.google.com
aiplatform.googleapis.com              # Vertex
alkalimakersuite-pa.clients6.google.com
```

**`daily-` and `staging-` are prefixes, not subdomains.**
`DOMAIN-SUFFIX,cloudcode-pa.googleapis.com` does not match them. Use
`DOMAIN-KEYWORD,cloudcode-pa` to cover the whole family.

### Verify

```powershell
# Which rule matches the domain?
.\tools\rule-match.ps1 daily-cloudcode-pa.googleapis.com

# Which node did the actual connection use?
.\tools\proxy-chains.ps1 cloudcode-pa
```

If `chains` does not contain the group you expected, the rule did not take
effect.

### After editing, verify the running configuration

A saved file is not proof that the core loaded it. An intermediate merge or
override layer can silently drop keys it does not understand. See the traps in
[`clash-notes.md`](clash-notes.md).

---

## Layer 3: make Google accept the exit region

### Core fact

**The node name, third-party GeoIP databases and Google's own geolocation are
three different opinions.**

Datacenter ranges — especially resold ranges from smaller ISPs — are commonly
classified by Google as an unsupported location, even when several GeoIP
services report the United States.

### How to find a usable node

1. Do not trust names. **A/B test with real requests.**
2. Switch one node at a time, repeat the same request, record the result.
3. Pin the nodes that pass, so automatic latency testing does not move traffic
   back to a failing node.

```powershell
.\tools\exit-probe.ps1 -ListGroups
.\tools\exit-probe.ps1 "AI-ONLY" "US node 01" "US node 02"
```

The tool records the exit IP, country and ASN for each node, then restores the
original selection. Build a table and compare it with real request results to
see which class of ASN is rejected.

Note: the tool switches nodes only in a `Selector` group. `url-test` and
`fallback` groups are controlled by the core.

### Stability

A `url-test` group selects by latency and **will drift back to the
lowest-latency node even when that node's region is rejected**. Options:

- Use `exclude-filter` to remove known-bad nodes.
- Use an explicit node list containing only verified nodes.
- Use a manual `select` group and pin the node yourself.

### If every node fails

Consider the account layer. Some products apply restrictions based on the
**country or region of the account**, and changing the exit IP does not change
that decision. Test the same account on a known-good network (for example a
friend's home connection), or compare with an account from another region.

---

## Closing the loop after a fix

Verify in order. Skipping a step can produce a false "fixed" conclusion:

1. Reload the configuration, then confirm the **running** configuration really
   contains the rule and group.
2. Run `tools\proxy-chains.ps1` and confirm the target domain uses the intended
   group.
3. Make a real request inside the application.
4. Run `tools\netmon.ps1` and confirm there is no direct bypass for that PID.
5. Observe for at least ten minutes to confirm automatic latency testing has
   not moved the node again.
