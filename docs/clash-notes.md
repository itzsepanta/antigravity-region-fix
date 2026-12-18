# Clash rule and configuration traps

Examples use Clash / mihomo cores and Clash Verge-style clients. The traps are
not client-specific; the same logic applies elsewhere.

---

## Trap 1: `DOMAIN-SUFFIX` matches subdomains, not prefixes

```
Rule: DOMAIN-SUFFIX,cloudcode-pa.googleapis.com,GROUP_A
```

| Domain | Match? |
|---|---|
| `cloudcode-pa.googleapis.com` | Yes |
| `x.cloudcode-pa.googleapis.com` | Yes |
| `daily-cloudcode-pa.googleapis.com` | **No** |

`daily-` is part of the same-level name, not a subdomain. Use
`DOMAIN-KEYWORD,cloudcode-pa` to cover every variant. Check with
`.\arf.ps1 rules <domain> --config <file>` (offline) or
`.\arf.ps1 rules <domain>` (live from the controller).

**Rule of thumb:** for domain families shaped like
`<prefix>-<service>.googleapis.com`, prefer `DOMAIN-KEYWORD`.

---

## Trap 2: custom configuration is "safely" discarded

Many GUI clients offer configuration enhancement layers (Merge / Script /
Override). Their capabilities differ between versions:

- Some support incremental keys such as `prepend-rules` and
  `append-proxy-groups`.
- Some do **not**. They write those keys into the runtime configuration
  unchanged, and the core ignores unknown fields.

**Symptom:** the file saves successfully, the YAML is valid, the client reports
no error, and the rule still does not work.

**The only trustworthy verification:**

```powershell
# Inspect the configuration the core actually loaded, not the file you edited.
Select-String -Path "<runtime-config.yaml>" -Pattern "your-domain-keyword"

# Then check which group the actual connection used.
.\arf.ps1 proxy <domain-keyword>
```

If the rule is absent from the runtime configuration, it did not take effect.
Do not keep guessing further down the stack. `.\arf.ps1 proxy list` shows the
groups the running controller knows about.

On Windows the runtime path differs by client and version. Find it from the
client's UI or logs rather than assuming a fixed `%APPDATA%` path.

---

## Trap 3: a broad rule wins first

Rules are evaluated **top to bottom, first match wins**. A common problem:

```
- GEOIP,CN,DIRECT          # very early
- DOMAIN-SUFFIX,googleapis.com,PROXY
```

If a broad `googleapis.com` or `geosite:google` rule appears earlier, a precise
rule written later is dead code. Custom rules must be inserted **at the top**.

Use the tool to see the effect:

```powershell
.\arf.ps1 rules daily-cloudcode-pa.googleapis.com --config "<config.yaml>"
.\arf.ps1 rules daily-cloudcode-pa.googleapis.com   # live rule list
```

The output reports the first matching rule and the rule types it had to skip
because they need live routing data (GEOIP, GEOSITE, RULE-SET, IP-CIDR,
PROCESS-NAME, and so on). Add `--json` for one machine-readable object.

The offline parser accepts only block-style `- ` entries in the top-level
`rules:` list (or every `- ` line if no `rules:` key is present). Double-quoted
fields may contain commas, and a `#` after whitespace starts a trailing
comment outside quotes. **Inline YAML objects, anchors, and aliases are not
supported**, and rules with an empty policy are skipped. A malformed regular
expression in a regex rule is treated as a non-match (`$false`). Offline mode
exits `2` when no supported rule matched (the final `MATCH`/final policy may
still apply), `1` when the source cannot be read, and `0` when a supported
rule matched. For the loaded configuration, use the default live mode or
`.\arf.ps1 proxy` after real traffic.

---

## Trap 4: the configuration was not reloaded

- Some clients watch the file and hot-reload.
- Some regenerate the runtime configuration only when you click Apply / Reload.
- Some require a process restart.

Check whether the runtime configuration's modification time is later than your
edit. If it is not, the core is still running the old rules.

---

## Trap 5: automatic latency testing switches back to a bad node

A `url-test` group ranks nodes by latency. A node that is region-rejected is
often also the lowest-latency node (it is physically closer), so the group
**switches back**, producing an intermittent failure.

Countermeasures (choose one):

```yaml
# Exclude known-bad nodes by name
proxy-groups:
  - name: AI
    type: url-test
    include-all-proxies: true
    filter: "(?i)(us|united states)"
    exclude-filter: "(?i)(bad-node-pattern|another-pattern)"
```

Or use a `select` group and pin the node manually.

---

## A reusable group template

```yaml
proxy-groups:
  - name: AI-ONLY
    type: url-test
    include-all-proxies: true          # choose from all nodes
    filter: "(?i)(us|united states)"   # keep the target region only
    exclude-filter: "(?i)(known-bad-name-pattern)"
    url: "https://www.gstatic.com/generate_204"
    interval: 300
    tolerance: 50
    lazy: true
```

Matching rules (must be placed at the very top of the rule list):

```
DOMAIN,generativelanguage.googleapis.com,AI-ONLY
DOMAIN-KEYWORD,cloudcode-pa,AI-ONLY
DOMAIN-KEYWORD,cloudaicompanion,AI-ONLY
DOMAIN,aistudio.google.com,AI-ONLY
DOMAIN,aiplatform.googleapis.com,AI-ONLY
```

If you need to switch nodes manually for `.\arf.ps1 proxy probe` (or
`tools\exit-probe.ps1`), use a `select` group instead of `url-test`. The probe
switches one node at a time, records exit IP/country/ASN, and restores the
original selection; a failed restore is reported and exits `1`.

---

## Injecting configuration with a script

When the client's override layer does not support incremental syntax, a script
hook (many clients provide a `main(config)` JavaScript injection) is a viable
route:

```js
function main(config) {
  const GROUP = "AI-ONLY";
  // Idempotent: remove the previous definition, then insert at the top.
  const groups = (config["proxy-groups"] || []).filter(g => g.name !== GROUP);
  groups.unshift({ name: GROUP, type: "url-test" /* ... */ });
  config["proxy-groups"] = groups;

  const rules = ["DOMAIN-KEYWORD,cloudcode-pa," + GROUP];
  config.rules = rules.concat((config.rules || []).filter(r => !r.endsWith("," + GROUP)));
  return config;
}
```

Key points:

- **Idempotent:** the hook runs on every load; deduplicate or the rule list
  grows forever.
- **Insert at the top:** otherwise a broad rule wins first.
- **Verify the runtime configuration afterwards.** Do not assume the script ran.
