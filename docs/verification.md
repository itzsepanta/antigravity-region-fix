# Verification and test results

This page records what was actually executed, on which build, and what remains
unverified. It is not a marketing claim: every result below comes from the
commands shown.

---

## Result summary

| Run | Command | Result |
|---|---|---|
| Full test suite | `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1` | **47 passed, 0 failed**, exit code 0 |
| Environment check | `.\Setup.ps1 -SkipNetwork` | Passed, exit code 0 |
| Offline doctor | `.\tools\doctor.ps1 -SkipNetwork -SkipWinHttp -ConfigPath .\tests\fixtures\rules-sample.yaml` | Completed, exit code 0 |
| Parser check | part of the suite (`[System.Management.Automation.Language.Parser]`) | 15 scripts, 0 errors |

Date: 2026-12-18.

---

## Environment used

| Item | Value |
|---|---|
| OS | Microsoft Windows 11 Pro Insider Preview, version 10.0.26220, build 26220 |
| PowerShell | Windows PowerShell 5.1.26100.9492 (Desktop), .NET 4.0.30319 |
| PowerShell 7 | Not installed on this machine |
| Privileges | Standard user (not elevated) |
| Python | 3.11.5 present, **not used** by any test or tool |
| Pester | 3.4.0 present, **not used** (the suite has its own assertions) |
| Network | Not required by the suite; one local loopback listener is opened |

---

## How the suite works

`tests/run-tests.ps1` is self-contained and dependency-free:

- **Custom assertions** (`Assert-Equal`, `Assert-True`, `Assert-Match`,
  `Assert-Throws`) with a `Test-Case` wrapper that records pass/fail and keeps
  going. Pester 3.4.0 was avoided deliberately: it predates the syntax used by
  most current Pester examples and would make the tests fragile.
- **A local HTTP server** (`ArfixTestHttpServer`) compiled from C# with
  `Add-Type`. It listens on a loopback port, records the request line, method,
  body and headers, and can answer with a fixed status, sleep past the client
  timeout, or act as a minimal forward proxy. This makes request, proxy,
  timeout and header behaviour testable without external network access.
- **Child-process smoke tests** that invoke each script with
  `powershell.exe -File`, capture stdout/stderr and assert on exit codes and
  output. This catches parameter-binding and exit-code regressions that
  in-process calls would hide.
- **Parsing test** over every `.ps1` and `.psm1` file, so a syntax error in an
  unexercised branch still fails the suite.

The suite writes temporary files under `tests/.tmp/` (git-ignored) and removes
them at the end of the run.

---

## Suite output, by group

| Group | Tests | Result |
|---|---|---|
| Script parsing | 2 | All scripts parse; module exports the documented 22 functions |
| Proxy endpoint parsing | 7 | host:port, URL form, IPv6 literal, non-HTTP scheme rejection, invalid input, case-insensitive env vars, per-user system proxy |
| Address classification | 3 | Loopback/private/link-local/CGNAT vs public; host names and host:port |
| Rule parsing and matching | 10 | `rules:` extraction, no-`rules:` fallback, comma policies, supported types, skipped types, first-match, no-match, path with spaces/brackets/non-ASCII, controller URL resolution, connection-row flattening |
| Connection log aggregation | 2 | Proxied/direct/local/malformed classification; missing file error |
| Google AI error classification | 5 | 200, `FAILED_PRECONDITION` location, credential errors, 401/403/429, unknown |
| Windows argument quoting | 1 | `CommandLineToArgvW` quoting rules |
| HTTP integration (local server) | 8 | Direct 200, 404 as data, request headers, POST body, forward-proxy absolute target, timeout, closed port, TCP endpoint probe |
| Tool smoke tests (child processes) | 9 | `Setup.ps1`, offline `doctor.ps1`, `rule-match.ps1`, unreachable controller, missing executable, 2-second `netmon.ps1`, and three `check-api-region.ps1` cases including key redaction |

Full output of the recorded run:

```
============================================
Passed: 47  Failed: 0
```

---

## Manual checks performed

`Setup.ps1 -SkipNetwork` reported:

- Windows and PowerShell detected, 64-bit, execution policy `RemoteSigned`
- TLS 1.2 available, `System.Net.Http.HttpClient` available
- `Get-NetTCPConnection` available
- All 15 tool files present; module self-test passed
- Not elevated (informational), `NO_PROXY` set, no `CLASH_API` or
  `GEMINI_API_KEY` in the environment
- Exit code 0

`doctor.ps1 -SkipNetwork -SkipWinHTTP -ConfigPath tests/fixtures/rules-sample.yaml`
reported the WinINET setting (disabled on this machine), read 7 fixture rules,
matched `daily-cloudcode-pa.googleapis.com` to the expected
`DOMAIN-KEYWORD,cloudcode-pa -> AI-ONLY` rule, and listed 2 skipped `GEOIP`
rules. No proxy or GeoIP request was made, by design of the flags.

The 2-second `netmon.ps1` run in the suite produced a log file and a summary,
which is the same code path used for a longer capture.

---

## What was not verified

Be aware of these gaps before relying on a check:

1. **PowerShell 7 was not run locally.** It is not installed on this machine.
   `.github/workflows/windows-ci.yml` runs the same suite under both
   `powershell` and `pwsh` on `windows-latest`; the badge in `README.md` shows
   the current status. Syntax used is PowerShell 5.1-compatible, so 7 is
   expected to pass, but "expected" is not "verified".
2. **No real Google AI request with a real key.** No API key was available.
   `check-api-region.ps1` was tested against the local HTTP server for the
   accepted, location-rejected and credential paths, and for the guarantee
   that the key is never printed. Its classification logic is covered; a live
   Google response is not.
3. **No real Clash / mihomo controller.** The environment has no proxy client
   running. Controller URL resolution, connection-row parsing and the clean
   failure path were tested; live group switching by `exit-probe.ps1` was not.
   The restore-on-exit logic is a `finally` block and was reviewed, not
   exercised against a real controller.
4. **No real application under observation.** `netmon.ps1` was tested for
   sampling, logging and aggregation, not against Antigravity or a language
   server. Process-level attribution of a real app is the user's step.
5. **UDP/QUIC is out of scope.** Windows does not expose remote UDP peers, so
   no test can prove QUIC behaviour. This is documented in
   [`windows.md`](windows.md).
6. **No elevated run.** Process-name resolution for protected processes was not
   tested from an administrator shell.
7. **Only this Windows build.** Windows 10, Windows Server, ARM64 and older
   PowerShell 5.1 builds were not available. The code avoids version-specific
   APIs, but that is an argument, not a measurement.
8. **No proxy authentication.** HTTP proxies requiring `407` credentials are
   not supported by the HTTP client wrapper; only unauthenticated loopback
   proxies were tested.

---

## Reproducing the run

```powershell
git clone https://github.com/itzsepanta/antigravity-region-fix.git
cd antigravity-region-fix
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

On PowerShell 7:

```powershell
pwsh -NoProfile -File .\tests\run-tests.ps1
```

The suite must be run from the repository root; it locates the tools relative
to its own path, but the child-process tests use the current directory.
