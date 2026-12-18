# Changelog

All notable changes to this project are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [Semantic Versioning](https://semver.org/).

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
