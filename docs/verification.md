# Verification and test results

This page records what was actually executed, on which build, and what remains
unverified. It is not a marketing claim: every result below comes from the
commands shown.

---

## Result summary

<!-- CI-RESULTS-START -->

| Run | Command | Result |
|---|---|---|
| Full test suite, Windows PowerShell 5.1.26100.9492 | `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1` | **94 passed, 0 failed**, exit code 0 |
| Full test suite, PowerShell 7.4.7 | `pwsh -NoProfile -File .\tests\run-tests.ps1` | **94 passed, 0 failed**, exit code 0 |
| Environment check | `.\Setup.ps1 -SkipNetwork` (both editions) | Passed, exit code 0 |
| Offline doctor | `.\tools\doctor.ps1 -SkipNetwork -SkipWinHttp -ConfigPath .\tests\fixtures\rules-sample.yaml` | Completed, exit code 0 |
| Static validation | `[System.Management.Automation.Language.Parser]` and UTF-8 BOM byte check over every script | 18 `.ps1`/`.psm1` files, 0 parse errors, 18 with BOM |
| PSScriptAnalyzer (informational) | Local run of the workflow step against a temporary module copy | 0 errors, 223 warnings (208 `PSAvoidUsingWriteHost`, 15 annotated) |
| GitHub Actions | Run [50293462494](https://github.com/itzsepanta/antigravity-region-fix/actions/runs/50293462494) on commit `fae3fcb` | **Both jobs success**: Windows PowerShell 5.1 and PowerShell 7; static validation, test suite, optional PSScriptAnalyzer step, and environment check |

The run above covers the code, tests, workflow and documentation through commit
`fae3fcb`. Documentation-only commits after that run trigger the same workflow;
use the latest run for the current head.

Date: 2026-12-18.

<!-- CI-RESULTS-END -->

---

## Environment used

| Item | Value |
|---|---|
| OS | Microsoft Windows 11 Pro Insider Preview, version 10.0.26220, build 26220 |
| PowerShell | Windows PowerShell 5.1.26100.9492 (Desktop), .NET 4.0.30319 |
| PowerShell 7 | 7.4.7 (`pwsh` installed with `dotnet tool install --global PowerShell --version 7.4.7`; an earlier run in the same session used the portable 7.4.7 zip with the same results) |
| Privileges | Standard user (not elevated) |
| Python | 3.11.5 present, **not used** by any test or tool |
| Pester | 3.4.0 present, **not used** (the suite has its own assertions) |
| PSScriptAnalyzer | Not installed persistently; saved to a temporary folder with `Save-PSResource` only to exercise the optional CI lint step locally |
| Network | Not required by the suite; one local loopback listener is opened |

PowerShell 7.7.1 was mentioned in an earlier revision of this page. That
build was not available for the recorded runs on this page; the results here
are from PowerShell 7.4.7 only.

---

## How the suite works

`tests/run-tests.ps1` is self-contained and dependency-free:

- **Custom assertions** (`Assert-Equal`, `Assert-True`, `Assert-Match`,
  `Assert-Throws`) with a `Test-Case` wrapper that records pass/fail and keeps
  going. Failures are emitted as `::error` workflow annotations under GitHub
  Actions so a failure stays visible even when job logs cannot be downloaded.
- **A local HTTP server** (`ArfixTestHttpServer`) compiled from C# with
  `Add-Type`. It listens on a loopback port, records the request line, method,
  body and headers, and can answer with a fixed status, sleep past the client
  timeout, or act as a minimal forward proxy. This makes request, proxy,
  timeout and header behaviour testable without external network access.
- **Child-process smoke tests** that invoke each script with
  `-NoProfile -ExecutionPolicy Bypass -File` in the same PowerShell edition as
  the suite, capture stdout/stderr and assert on exit codes and output. This
  catches parameter-binding and exit-code regressions that in-process calls
  would hide. The executable is resolved from the process path, then `$PSHOME`,
  then `PATH`, so the suite also works when PowerShell runs as a dotnet tool.
- **Parsing and encoding tests** over every `.ps1` and `.psm1` file, so a
  syntax error in an unexercised branch or a script saved without the UTF-8
  BOM still fails the suite.

The suite writes temporary files under `tests/.tmp/` (git-ignored) and removes
them at the end of the run.

---

## Suite output, by group

| Group | Tests | Result |
|---|---|---|
| Script parsing | 3 | All scripts parse; all 18 scripts have the UTF-8 BOM; module exports the documented 26 functions |
| Proxy endpoint parsing | 12 | host:port, URL form, IPv6, unsupported schemes, invalid input, credentials rejected without echo, port bounds, WinINET per-scheme proxy lists, `Protect-ProxyValue` redaction and IPv6 canonicalization, case-insensitive env vars, per-user system proxy |
| Address classification | 3 | Loopback/private/link-local/CGNAT vs public; host names and host:port |
| Rule parsing and matching | 14 | `rules:` extraction, fallback, comma policies, quoted fields/escaped commas/trailing comments, domain normalization, `?` wildcard, supported and skipped types, first match, no match, unusual paths, controller URL resolution and credential rejection, connection-row flattening and deduplication |
| Connection log aggregation | 4 | Proxied/direct/local/malformed classification; missing file; host normalization for `localhost`, IPv4-mapped IPv6 and expanded IPv6 |
| Google AI error classification | 6 | 200 accepted; explicit location message rejected; credential errors not evaluated; invalid request and non-location precondition; 401/403/429; unknown |
| Windows argument quoting | 1 | `CommandLineToArgvW` quoting rules |
| HTTP integration (local server) | 8 | Direct 200, 404 as data, request headers, POST body, forward-proxy absolute target, timeout, closed port, TCP endpoint probe |
| Tool smoke tests (child processes) | 31 | `Setup.ps1` validation and redaction; offline `doctor.ps1`; `rule-match.ps1` text/JSON/error paths; `proxy-chains.ps1` JSON, error and credential-rejection paths; `launch-with-proxy.ps1`; `netmon.ps1` sampling and overwrite protection; `exit-probe.ps1` non-Selector, missing group and restore-failure paths; `check-api-region.ps1` accepted, rejected, credential redaction, input validation and network failure; `arf.ps1` proxy/rules/region dispatch against the loopback server |
| Unified CLI (`arf.ps1`) | 12 | `--version`, help topics, unknown commands/options exit `2`, range and switch-value validation, `region --api-key` refusal without echo, `doctor` dispatch, `rules --json`, `monitor` option mapping and overwrite protection, `launch --wait` exit-code passthrough, interactive menu exit and EOF handling |

Full output of the recorded Windows PowerShell 5.1 run (same total on
PowerShell 7.4.7):

```
============================================
Passed: 94  Failed: 0
```

### PowerShell 7 timeout exception difference

The first GitHub Actions run of the earlier 47-test suite exposed a real .NET
difference. Windows PowerShell 5.1 reports an `HttpClient` timeout as a
`TaskCanceledException`; PowerShell 7 on .NET 8 surfaces it as a
`MethodInvocationException` wrapping `TaskCanceledException` and
`TimeoutException`, with a `SocketException` as the innermost exception.
`Invoke-HttpRequest` now walks the full exception chain and also recognises the
`HttpClient.Timeout` message, and a regression test covers the timeout path on
both editions.

### `pwsh -File` argument splitting

When Windows PowerShell 7 is invoked as `pwsh -File script.ps1` from another
program, a native argument such as `--config=http://host:port` can be split at
the colon before the script receives it. The scripts parse `--option=value`
and `--option value` identically once the tokens arrive; the test suite passes
URL- and path-like values as separate arguments for this reason, and the
README notes the same caveat for `pwsh -File` users.

---

## Manual checks performed

`Setup.ps1 -SkipNetwork` reported:

- Windows 10.0.26220 detected, PowerShell 5.1.26100.9492 (Desktop), 64-bit
- Execution policy (CurrentUser) `RemoteSigned`; TLS 1.2 available;
  `System.Net.Http.HttpClient` available; `Get-NetTCPConnection` available
- All 16 tool files present; module self-test passed
- Not elevated (informational), `NO_PROXY` set, no `CLASH_API`,
  `CLASH_SECRET`, or `GEMINI_API_KEY` in the environment
- Exit code 0

The same command under PowerShell 7.4.7 also exited 0.

`tools\doctor.ps1 -SkipNetwork -SkipWinHttp -ConfigPath tests/fixtures/rules-sample.yaml`
reported:

- Per-user WinINET proxy disabled (informational warning)
- Proxy connectivity and exit region skipped by flags
- 7 fixture rules loaded; `generativelanguage.googleapis.com` matched
  rule #7 `MATCH -> DIRECT`; `daily-cloudcode-pa.googleapis.com` matched
  rule #3 `DOMAIN-KEYWORD,cloudcode-pa -> AI-ONLY`;
  `cloudaicompanion.googleapis.com` matched rule #7; 2 `GEOIP` rules skipped
- Exit code 0; no external request was made

The 2-second `netmon.ps1` run in the suite produced a log file and a summary,
which is the same code path used for a longer capture. The suite also verified
that an existing log file is refused without `-Force` (exit code 2) and
overwritten with `-Force`.

### Optional PSScriptAnalyzer check

The workflow's informational lint step was run locally with PowerShell 7.4.7
against a temporary copy of PSScriptAnalyzer. It reported **0 errors** and 223
warnings. 208 are `PSAvoidUsingWriteHost`, which is expected because the tool
scripts intentionally print colored console output. The 15 annotated warnings
were reviewed and are informational:

- 5 deliberate empty `catch` blocks around best-effort cleanup/probing;
- 5 naming warnings (`PSUseSingularNouns`) on internal helper names;
- 2 `PSUseShouldProcessForStateChangingFunctions` warnings on constructors
  that only build error records or temporary test directories;
- 2 `PSAvoidAssignmentToAutomaticVariable` warnings for the local variable
  `$allNodes` in `tools\exit-probe.ps1` (not a real automatic variable in
  this context; no behavior change);
- 1 unused local variable (`$timestamp`) in `tools\lib\Netmon.ps1`.

The CI step is non-blocking (`continue-on-error`) and runs only when the
runner provides PSScriptAnalyzer.

---

## What was not verified

1. **No real Google AI request with a real key.** No API key was available.
   `check-api-region.ps1` and `arf.ps1 region` were tested against the local
   HTTP server for accepted, location-rejected, credential, request,
   precondition, quota and network-failure paths, and for the guarantee that
   the key is never printed. Its classification logic is covered; a live
   Google response is not.
2. **No real Clash / mihomo controller.** The environment has no proxy client
   running. Controller URL resolution, `/proxies` wrapper unwrapping,
   connection-row parsing, JSON output and the clean failure path were tested
   against the loopback server. Live group switching by `proxy probe` /
   `exit-probe.ps1` was not exercised against a real controller. Restore
   failure (empty original selection or controller error) is covered with the
   loopback server.
3. **No real application under observation.** `netmon.ps1` / `arf.ps1 monitor`
   was tested for sampling, logging, overwrite protection and aggregation, not
   against Antigravity or a language server. Process-level attribution of a
   real app is the user's step.
4. **UDP/QUIC is out of scope.** Windows does not expose remote UDP peers, so
   no test can prove QUIC behaviour. `monitor` samples established TCP
   connections only. This is documented in [`windows.md`](windows.md).
5. **No elevated run.** Process-name resolution for protected processes was not
   tested from an administrator shell.
6. **Only this Windows build.** Windows 10, Windows Server, ARM64 and older
   PowerShell 5.1 builds were not available. The code avoids version-specific
   APIs, but that is an argument, not a measurement.
7. **No proxy authentication.** HTTP proxies requiring `407` credentials are
   not supported by the HTTP client wrapper; only unauthenticated loopback
   proxies were tested.
8. **`launch` with a real GUI application.** Exit-code passthrough, failed
   launch handling and process-scope environment propagation were tested with
   `cmd.exe`; a real Electron/Go desktop app was not launched.
9. **PSScriptAnalyzer is informational.** The lint step is non-blocking and
   local results above are from a temporary module download, not a required
   gate.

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
