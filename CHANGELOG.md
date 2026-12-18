# Changelog

All notable changes to this project are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- Unified `arf.ps1` command-line interface. Commands: `doctor`, `network`,
  `proxy` (`chains`, `list`, `probe`), `rules`, `monitor`, `region`,
  `launch`, `help`, and `version`. Running it with no arguments opens a small
  interactive menu; `--help`/`-Help`, `help [command]`, `--version`, and
  `--option=value` are supported. Options use `--kebab-case`.
- `-Json` on `tools\proxy-chains.ps1` and `tools\rule-match.ps1` (CLI
  `--json`), emitting one JSON object while preserving exit codes.
- `-SkipRules` on `tools\doctor.ps1`, `-Force` on `tools\netmon.ps1`, and
  `-ListGroups` unwrapping of the Clash `/proxies` response wrapper.
- Regression tests for input validation, JSON output, credential redaction,
  controller failures, exit-probe restore failure, unified CLI options and
  exit-code propagation, and interactive menu EOF handling (94 tests total,
  including a UTF-8 BOM check for every PowerShell script).

### Changed

- `doctor`, `network`, `proxy chains`/`list`, `rules`, `monitor`, `region`,
  and `launch` are now reachable through one CLI; `Setup.ps1` is optional and
  checks for `arf.ps1` as a required file.
- Proxy and controller endpoint validation rejects embedded credentials,
  invalid ports, non-root controller paths, query strings, and fragments
  without echoing the rejected value. `Protect-ProxyValue` redacts displayed
  proxy values (credentials, path, query, fragment) and canonicalizes IP
  literals; `NO_PROXY` is shown as-is.
- `tools\check-api-region.ps1` validates `-BaseUrl` and `-Path`, masks the API
  key in echoed server messages, and uses documented exit codes: `0`
  accepted, `1` explicit location rejection, `2` invalid input or credential /
  auth / permission problem, `3` quota, invalid request, non-location
  precondition, or other HTTP result, `4` network failure. `arf.ps1 region`
  rejects `--api-key` so the key stays off the command line.
- Google AI classification is deliberately conservative: only an explicit
  location-not-supported message is a region `rejected` verdict; credential,
  authentication, permission, quota, invalid-request, and unknown results
  leave the region `not-evaluated` or `unknown`.
- The rule parser handles quoted fields, escaped commas, and trailing ` #`
  comments; normalizes domain inputs; supports `?` wildcards; skips rules
  with an empty policy; and treats a malformed regex rule as a non-match.
  Inline YAML objects, anchors, and aliases remain unsupported.
- `tools\netmon.ps1` refuses to overwrite an existing `-OutputFile` unless
  `-Force` is given, and warns when only some sampling ticks fail.
- `tools\launch-with-proxy.ps1` merges existing `NO_PROXY` entries with
  `localhost,127.0.0.1,::1`, trimming and deduplicating them.
- `tools\exit-probe.ps1` exits `1` if a probe or restoration fails, exits `2`
  for a missing (HTTP 404) or non-`Selector` group, and reports clear restore
  failures.
- Windows CI runs the suite on Windows PowerShell 5.1 and PowerShell 7 with
  static parse/encoding validation and an optional PSScriptAnalyzer step, and
  no longer triggers on the removed `windows-port` branch.

### Fixed

- Proxy endpoint parsing validated ports and bracketed IPv6 hosts; controller
  URLs now reject credentials and non-root paths with non-echoing errors.
- `proxy list` / `exit-probe.ps1 -ListGroups` now reads the wrapped
  `{"proxies": {...}}` controller payload instead of printing only a header.
- `doctor` no longer prints proxy credentials, paths, queries, or fragments;
  it also warns when the system proxy is enabled without an HTTP/HTTPS entry.
- `monitor` host normalization collapses `localhost`, IPv4-mapped IPv6, and
  canonical IPv6 forms before comparing remote endpoints with the proxy.
- `exit-probe` restores the original selection when switching fails and
  reports restore failure instead of exiting `0`.

### Known limitations

- See the [Limitations](README.md#limitations) section for HTTP(S)-only proxy
  support, HTTP(S)-only controllers, no UDP/QUIC attribution, Selector-only
  probing, and unverified live Google AI / Clash integrations.

## [1.0.0] - 2026-12-18

### Added

- Windows PowerShell port of the upstream diagnostics manual and tools.
- `tools/doctor.ps1`: proxy environment, WinINET settings, proxy
  reachability, exit GeoIP and key Google AI domain rule matches.
- `tools/netmon.ps1`: TCP connection sampler that separates proxied traffic
  from direct public-Internet connections, with aggregate report.
- `tools/proxy-chains.ps1`: active connection table (host, rule, chain) from a
  Clash / mihomo HTTP external controller.
- `tools/rule-match.ps1`: offline or live rule matching, with first-match
  semantics and explicit reporting of rule types that cannot be evaluated
  offline.
- `tools/exit-probe.ps1`: per-node exit IP / country / ASN probing for
  Selector groups, with restoration of the original selection.
- `tools/check-api-region.ps1`: real Google AI request classification using a
  user-supplied API key; added by this port.
- `tools/launch-with-proxy.ps1`: process-scoped proxy environment launcher;
  added by this port.
- `Setup.ps1`: read-only environment validation.
- Dependency-free test suite (`tests/run-tests.ps1`) with a local loopback HTTP
  server for request, proxy, timeout and header tests.
- GitHub Actions workflow testing Windows PowerShell 5.1 and PowerShell 7.
- English documentation adapted for Windows, plus `docs/windows.md` and
  `docs/verification.md`.

### Changed

- All user-facing text, comments, help output and documentation are in
  English.
- Upstream `API_KEY_INVALID` guidance was corrected: credential failure means
  the region verdict is inconclusive, not that the region check passed.
- Bash and Python tools are not shipped; their behaviour is reimplemented in
  PowerShell.

### Fixed

- `Invoke-HttpRequest` now walks the full exception chain, so `HttpClient`
  timeouts are reported as timeouts on PowerShell 7 (.NET 8) as well as on
  Windows PowerShell 5.1.

### Known limitations

- Only HTTP(S) proxies are supported by the network tools. SOCKS-only
  endpoints are rejected with a clear message.
- Only the Clash / mihomo HTTP external controller is supported. Unix sockets
  and Windows named pipes are not.
- `netmon.ps1` cannot attribute UDP/QUIC traffic because Windows does not
  expose remote UDP peers through the documented cmdlets.
- Manual node switching in `exit-probe.ps1` requires a `Selector` group.
- Region and account entitlement decisions remain server-side and cannot be
  changed by this project.

[1.0.0]: https://github.com/itzsepanta/antigravity-region-fix/releases/tag/v1.0.0
