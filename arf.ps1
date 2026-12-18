#Requires -Version 5.1
<#
.SYNOPSIS
    Unified command-line entry point for Antigravity Region Fix on Windows.

.DESCRIPTION
    Dispatches to the diagnostic tools in tools\ without duplicating their
    logic. Commands:

      doctor    Full read-only diagnostics.
      network   Proxy and network checks (doctor without rule matching).
      proxy     Active proxy chains, group listing or exit-node probing.
      rules     Match a domain against Clash / mihomo rules.
      monitor   Sample TCP connections and separate proxied from direct traffic.
      region    Check the exit region with a real Google AI API request.
      launch    Start an application with proxy environment variables.
      help      Show usage.
      version   Show the version.

    Run without arguments for an interactive menu. This script does not change
    the execution policy, system proxy, firewall, registry or application
    files.

.EXAMPLE
    .\arf.ps1 doctor

.EXAMPLE
    .\arf.ps1 rules daily-cloudcode-pa.googleapis.com --json

.EXAMPLE
    .\arf.ps1 --help

.NOTES
    Exit codes are propagated from the underlying tool: 0 = success,
    1 = diagnostic or runtime failure, 2 = usage error or invalid input.
    The region command also uses 3 = quota, invalid request or another HTTP
    result, and 4 = network failure. With "launch --wait", the application's
    own exit code is returned.
#>

# There is intentionally no param() block: every token, including --help and
# --json, is read verbatim from $args so the same parser works with
# powershell.exe -File, pwsh -File and a direct "& .\arf.ps1" call.

$ErrorActionPreference = 'Stop'

$script:Root = $PSScriptRoot
$script:ExitCode = 0
$script:LastToolExitCode = 0
$script:CliVersion = '1.0.0'

$script:VersionPath = Join-Path $script:Root 'VERSION'
if (Test-Path -LiteralPath $script:VersionPath -PathType Leaf) {
    $script:VersionLine = (Get-Content -LiteralPath $script:VersionPath -TotalCount 1)
    if (-not [string]::IsNullOrWhiteSpace($script:VersionLine)) {
        $script:CliVersion = $script:VersionLine.Trim()
    }
}

# ---------------------------------------------------------------------------
# Help and version output
# ---------------------------------------------------------------------------

function Show-Version {
    Write-Output ("antigravity-region-fix {0}" -f $script:CliVersion)
}

function Show-GeneralHelp {
    Write-Host ("Antigravity Region Fix {0} - Windows diagnostics" -f $script:CliVersion) -ForegroundColor White
    Write-Host ''
    $text = @'
Usage:
  .\arf.ps1 <command> [options]
  .\arf.ps1                      Interactive menu
  .\arf.ps1 --help | -Help       Show this help
  .\arf.ps1 --version            Show the version
  .\arf.ps1 help [command]       Show general or command help

Commands:
  doctor    Full read-only diagnostics: proxy environment, Windows proxy,
            reachability, exit IP and rule matches.
  network   Proxy and network checks only (doctor without rule matching).
  proxy     Show active proxy chains, list proxy groups or probe exit nodes.
  rules     Match a domain against Clash / mihomo rules.
  monitor   Sample TCP connections and separate proxied from direct traffic.
  region    Check the exit region with a real Google AI API request.
  launch    Start an application with proxy environment variables.
  help      Show help for the CLI or one command.
  version   Show the version.

Options use --kebab-case. Values can be written as "--option value" or
"--option=value". Run ".\arf.ps1 help <command>" for command options,
examples and exit codes.

Exit codes:
  0  Success
  1  Diagnostic or runtime failure
  2  Usage error or invalid input
  3  Region request returned quota, invalid request or another HTTP result
  4  Region request failed at the network layer
  With "launch --wait", the application's exit code is returned.

This CLI dispatches to the scripts in tools\. It never changes the execution
policy, system proxy, firewall, registry or application files. "proxy probe"
temporarily switches a Clash / mihomo Selector node and restores it; "launch"
sets proxy variables for the started process only.
'@
    Write-Host $text
}

function Show-CommandHelp {
    param([string]$Name)

    switch ($Name.ToLowerInvariant()) {
        'doctor' {
            $text = @'
Usage: .\arf.ps1 doctor [options]

Read-only checks: proxy environment, Windows proxy settings, proxy
reachability, exit IP and GeoIP, and rule matches for key Google AI domains.

Options:
  --proxy-url <url>       Proxy endpoint (default: HTTPS_PROXY, HTTP_PROXY, 127.0.0.1:7897)
  --config <path>         Offline Clash / mihomo YAML for rule matching
  --clash-api <url>       Controller URL (default: CLASH_API or http://127.0.0.1:9090)
  --clash-secret <value>  Controller secret (prefer the CLASH_SECRET variable)
  --skip-network          Skip reachability and exit-IP checks
  --skip-winhttp          Do not run "netsh winhttp show proxy"
  --skip-rules            Skip rule matching
  --help                  Show this help

Exit codes: 0 = checks completed without a proxy failure (warnings are
informational), 1 = proxy connectivity check failed, 2 = invalid proxy
endpoint or rule configuration could not be loaded.

Examples:
  .\arf.ps1 doctor
  .\arf.ps1 doctor --proxy-url 127.0.0.1:7890 --skip-rules
'@
            Write-Host $text
        }
        'network' {
            $text = @'
Usage: .\arf.ps1 network [options]

Runs the proxy and network checks from doctor without rule matching:
proxy environment, Windows proxy settings, proxy reachability, exit IP
and GeoIP.

Options:
  --proxy-url <url>  Proxy endpoint (default: HTTPS_PROXY, HTTP_PROXY, 127.0.0.1:7897)
  --help             Show this help

Exit codes: 0 = checks completed, 1 = proxy connectivity check failed,
2 = invalid proxy endpoint.

Examples:
  .\arf.ps1 network
  .\arf.ps1 network --proxy-url 127.0.0.1:7890
'@
            Write-Host $text
        }
        'proxy' {
            $text = @'
Usage:
  .\arf.ps1 proxy [chains] [keyword] [options]
  .\arf.ps1 proxy list [options]
  .\arf.ps1 proxy probe <group> [nodes...] [options]

Subcommands:
  chains (default)  Show active connections with host, matched rule and chain.
  list              List proxy groups and their selected nodes.
  probe             Temporarily switch a Selector group node by node, probe
                    its exit IP / country / ASN, then restore the original node.

Options for "chains":
  --keyword <text>        Only show hosts containing this text
  --clash-api <url>       Controller URL (default: CLASH_API or http://127.0.0.1:9090)
  --clash-secret <value>  Controller secret (prefer CLASH_SECRET)
  --timeout <seconds>     Request timeout, 1-60 (default: 6)
  --json                  Emit one JSON object
  --help                  Show this help

Options for "list" and "probe":
  --clash-api <url>       Controller URL
  --clash-secret <value>  Controller secret
  --proxy-url <url>       Proxy endpoint for exit-IP probes (probe only)
  --settle-ms <ms>        Wait after switching a node, 0-10000 (probe only)
  --help                  Show this help

Use "--" before a keyword or node name that starts with "-". A literal
keyword "list" or "probe" must be passed with --keyword.

Exit codes:
  chains: 0 = completed (including zero matches), 1 = controller could not
          be queried or returned invalid data.
  list:   0 = completed, 1 = controller could not be queried.
  probe:  0 = every probe and the restore succeeded, 1 = controller,
          probe or restore failure, 2 = invalid input or the group is not a
          probeable Selector group.

Examples:
  .\arf.ps1 proxy
  .\arf.ps1 proxy cloudcode-pa
  .\arf.ps1 proxy list
  .\arf.ps1 proxy probe "AI-ONLY" "US node 01"
  .\arf.ps1 proxy --json
'@
            Write-Host $text
        }
        'rules' {
            $text = @'
Usage: .\arf.ps1 rules <domain> [options]

Matches a domain (or URL) against Clash / mihomo rules using first-match
semantics. Rules are read from a YAML file or from the controller API.

Options:
  --config <path>         Offline Clash / mihomo YAML file
  --clash-api <url>       Controller URL (default: CLASH_API or http://127.0.0.1:9090)
  --clash-secret <value>  Controller secret (prefer CLASH_SECRET)
  --timeout <seconds>     Controller request timeout, 1-60 (default: 6)
  --json                  Emit one JSON object
  --help                  Show this help

Use either --config or --clash-api/--clash-secret, not both.

Exit codes: 0 = a supported rule matched, 1 = the rule source could not be
read, 2 = invalid domain or no supported rule matched.

Examples:
  .\arf.ps1 rules daily-cloudcode-pa.googleapis.com --config .\config.yaml
  .\arf.ps1 rules https://generativelanguage.googleapis.com --json
'@
            Write-Host $text
        }
        'monitor' {
            $text = @'
Usage: .\arf.ps1 monitor [options]

Samples established TCP connections, resolves owning processes and
classifies each remote endpoint as proxied, direct (needs investigation)
or local. UDP / QUIC traffic cannot be attributed on Windows.

Options:
  --duration <seconds>  Sampling duration, 1-3600 (default: 120)
  --process <regex>     Only include matching process names in the summary
  --proxy-url <url>     Proxy endpoint to compare against
  --output <path>       Log file (default: netmon-<timestamp>.log in the temp folder)
  --force               Overwrite an existing --output file
  --help                Show this help

Exit codes: 0 = completed, 1 = all sampling ticks failed, 2 = invalid input
or existing output file without --force.

Examples:
  .\arf.ps1 monitor --duration 30 --process "antigravity|language_server"
  .\arf.ps1 monitor --duration 30 --output .\connections.log --force
'@
            Write-Host $text
        }
        'region' {
            $text = @'
Usage: .\arf.ps1 region [options]

Sends one minimal models.list request to the Google AI API and classifies
the response. The API key is read from GEMINI_API_KEY (or GOOGLE_API_KEY);
it is not accepted as a CLI option and is never printed.

Options:
  --proxy-url <url>   Proxy endpoint (default: HTTPS_PROXY, HTTP_PROXY, 127.0.0.1:7897)
  --no-proxy          Send the request directly
  --base-url <url>    API base URL (default: https://generativelanguage.googleapis.com)
  --path <path>       Request path (default: /v1beta/models)
  --timeout <seconds> Request timeout, 1-120 (default: 15)
  --help              Show this help

Exit codes: 0 = accepted, 1 = location rejected, 2 = invalid input or
authentication / credential / permission problem, 3 = quota, invalid request
or other HTTP result, 4 = network failure.

Examples:
  $env:GEMINI_API_KEY = 'your-key'
  .\arf.ps1 region
  .\arf.ps1 region --proxy-url 127.0.0.1:7890
'@
            Write-Host $text
        }
        'launch' {
            $text = @'
Usage: .\arf.ps1 launch [options] <executable> [application arguments...]

Starts an application with HTTP_PROXY, HTTPS_PROXY and a loopback NO_PROXY
set for that process only, then restores the previous values. Options must
come before the executable; everything after the executable is passed to
the application unchanged.

Options:
  --proxy-url <url>    Proxy endpoint (default: HTTPS_PROXY, HTTP_PROXY, 127.0.0.1:7897)
  --no-proxy-check     Skip the quick TCP reachability check
  --wait               Wait for the application and return its exit code
  --working-dir <dir>  Working directory for the new process
  --help               Show this help

Exit codes: 0 = started, 1 = proxy warning (the application was still
started), 2 = invalid input or launch failure. With --wait the application's
exit code is returned.

Examples:
  .\arf.ps1 launch "C:\Program Files\Antigravity\Antigravity.exe"
  .\arf.ps1 launch --proxy-url 127.0.0.1:7890 "C:\Tools\app.exe" --app-flag
'@
            Write-Host $text
        }
        'help' {
            $text = @'
Usage: .\arf.ps1 help [command]

Shows the general help, or the help for one command: doctor, network, proxy,
rules, monitor, region, launch, help or version.

Example:
  .\arf.ps1 help proxy
'@
            Write-Host $text
        }
        'version' {
            $text = @'
Usage: .\arf.ps1 version
       .\arf.ps1 --version

Prints the tool version.
'@
            Write-Host $text
        }
        default {
            throw ("Unknown command '{0}'." -f $Name)
        }
    }
}

# ---------------------------------------------------------------------------
# Argument parsing helpers
# ---------------------------------------------------------------------------

function Write-UsageError {
    param([string]$Message)
    Write-Host ('[fail] ' + $Message) -ForegroundColor Red
    Write-Host 'Run ".\arf.ps1 help" for usage.' -ForegroundColor DarkGray
}

function Test-HelpToken {
    param([string]$Token)
    return ($Token -eq '--help' -or $Token -eq '-Help' -or $Token -eq '-h' -or $Token -eq '-?')
}

function New-UnknownOptionError {
    param([string]$Name)
    if ($Name -match '^-[A-Za-z]') {
        return ("Unknown option '{0}'. Options use --kebab-case (for example --proxy-url)." -f $Name)
    }
    return ("Unknown option '{0}'." -f $Name)
}

function Split-OptionToken {
    param([string]$Token)
    if ($Token -match '^(--[a-z0-9][a-z0-9-]*)=(.*)$') {
        $optionName = $Matches[1]
        $optionValue = $Matches[2]
        return [pscustomobject]@{ Name = $optionName; Value = $optionValue; HasValue = $true }
    }
    return [pscustomobject]@{ Name = $Token; Value = $null; HasValue = $false }
}

function Assert-SwitchOption {
    param([object]$Option)
    if ($Option.HasValue) {
        throw ("Option {0} does not take a value." -f $Option.Name)
    }
}

function Get-OptionValue {
    param(
        [object]$Option,
        [string[]]$Tokens,
        [ref]$Index
    )

    if ($Option.HasValue) {
        $value = [string]$Option.Value
    } else {
        if ($Index.Value + 1 -ge $Tokens.Count) {
            throw ("Option {0} requires a value." -f $Option.Name)
        }
        $Index.Value++
        $value = [string]$Tokens[$Index.Value]
    }

    if ([string]::IsNullOrWhiteSpace($value)) {
        throw ("Option {0} requires a non-empty value." -f $Option.Name)
    }
    return $value
}

function Get-IntegerOptionValue {
    param(
        [object]$Option,
        [string[]]$Tokens,
        [ref]$Index,
        [int]$Minimum,
        [int]$Maximum
    )

    $raw = Get-OptionValue -Option $Option -Tokens $Tokens -Index $Index
    $parsed = 0
    if (-not [int]::TryParse($raw, [ref]$parsed) -or $parsed -lt $Minimum -or $parsed -gt $Maximum) {
        throw ("Option {0} must be an integer between {1} and {2}." -f $Option.Name, $Minimum, $Maximum)
    }
    return $parsed
}

function Assert-NoPositionals {
    param([System.Collections.ArrayList]$Positional, [string]$Context)
    if ($Positional.Count -gt 0) {
        throw ("Unexpected argument '{0}' for {1}." -f [string]$Positional[0], $Context)
    }
}

function Assert-AllowedOptions {
    param(
        [hashtable]$Options,
        [string[]]$Allowed,
        [string]$Context,
        [hashtable]$DisplayNames
    )

    foreach ($key in @($Options.Keys)) {
        if ($Allowed -notcontains [string]$key) {
            $display = [string]$key
            if ($null -ne $DisplayNames -and $DisplayNames.ContainsKey($key)) {
                $display = [string]$DisplayNames[$key]
            }
            throw ("Option {0} is not supported by {1}." -f $display, $Context)
        }
    }
}

# ---------------------------------------------------------------------------
# Tool dispatch
# ---------------------------------------------------------------------------

function Invoke-ToolScript {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptName,

        [hashtable]$Parameters = @{}
    )

    $path = Join-Path (Join-Path $script:Root 'tools') $ScriptName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        Write-Host ("[fail] Required tool script not found: {0}" -f $path) -ForegroundColor Red
        $script:LastToolExitCode = 1
        return
    }

    $global:LASTEXITCODE = 0
    try {
        # Success-stream output (JSON from tools that support -Json) flows
        # straight through to the caller's stdout; display output streams live.
        & $path @Parameters
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
        $script:LastToolExitCode = [int]$code
    } catch {
        Write-Host ('[fail] ' + $_.Exception.Message) -ForegroundColor Red
        $script:LastToolExitCode = 1
    }
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

function Invoke-DoctorCommand {
    param([string[]]$Tokens)

    $params = @{}
    $index = 0
    while ($index -lt $Tokens.Count) {
        $token = [string]$Tokens[$index]
        if (Test-HelpToken -Token $token) {
            Show-CommandHelp -Name 'doctor'
            $script:ExitCode = 0
            return
        }
        if (-not $token.StartsWith('--')) {
            if ($token.StartsWith('-') -and $token.Length -gt 1) {
                throw (New-UnknownOptionError -Name $token)
            }
            throw ("Unexpected argument '{0}'. doctor takes options only." -f $token)
        }
        $opt = Split-OptionToken -Token $token
        switch ($opt.Name) {
            '--proxy-url' { $params.ProxyUrl = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--config' { $params.ConfigPath = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--clash-api' { $params.ClashApi = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--clash-secret' { $params.ClashSecret = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--skip-network' { Assert-SwitchOption -Option $opt; $params.SkipNetwork = $true }
            '--skip-winhttp' { Assert-SwitchOption -Option $opt; $params.SkipWinHttp = $true }
            '--skip-rules' { Assert-SwitchOption -Option $opt; $params.SkipRules = $true }
            '--json' { throw 'Option --json is not supported by the doctor command.' }
            default { throw (New-UnknownOptionError -Name $opt.Name) }
        }
        $index++
    }

    Invoke-ToolScript -ScriptName 'doctor.ps1' -Parameters $params
    $script:ExitCode = $script:LastToolExitCode
}

function Invoke-NetworkCommand {
    param([string[]]$Tokens)

    $params = @{}
    $index = 0
    while ($index -lt $Tokens.Count) {
        $token = [string]$Tokens[$index]
        if (Test-HelpToken -Token $token) {
            Show-CommandHelp -Name 'network'
            $script:ExitCode = 0
            return
        }
        if (-not $token.StartsWith('--')) {
            if ($token.StartsWith('-') -and $token.Length -gt 1) {
                throw (New-UnknownOptionError -Name $token)
            }
            throw ("Unexpected argument '{0}'. network takes options only." -f $token)
        }
        $opt = Split-OptionToken -Token $token
        switch ($opt.Name) {
            '--proxy-url' { $params.ProxyUrl = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--json' { throw 'Option --json is not supported by the network command.' }
            default { throw (New-UnknownOptionError -Name $opt.Name) }
        }
        $index++
    }

    $params.SkipRules = $true
    Invoke-ToolScript -ScriptName 'doctor.ps1' -Parameters $params
    $script:ExitCode = $script:LastToolExitCode
}

function Invoke-ProxyCommand {
    param([string[]]$Tokens)

    $options = @{}
    $positional = New-Object System.Collections.ArrayList
    $index = 0
    $literal = $false
    while ($index -lt $Tokens.Count) {
        $token = [string]$Tokens[$index]
        if ($literal) {
            [void]$positional.Add($token)
            $index++
            continue
        }
        if ($token -eq '--') {
            $literal = $true
            $index++
            continue
        }
        if (Test-HelpToken -Token $token) {
            Show-CommandHelp -Name 'proxy'
            $script:ExitCode = 0
            return
        }
        if (-not $token.StartsWith('--')) {
            if ($token.StartsWith('-') -and $token.Length -gt 1) {
                throw (New-UnknownOptionError -Name $token)
            }
            [void]$positional.Add($token)
            $index++
            continue
        }
        $opt = Split-OptionToken -Token $token
        switch ($opt.Name) {
            '--keyword' { $options.Keyword = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--clash-api' { $options.ClashApi = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--clash-secret' { $options.ClashSecret = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--proxy-url' { $options.ProxyUrl = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--timeout' { $options.TimeoutSeconds = Get-IntegerOptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) -Minimum 1 -Maximum 60 }
            '--settle-ms' { $options.SettleMilliseconds = Get-IntegerOptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) -Minimum 0 -Maximum 10000 }
            '--json' { Assert-SwitchOption -Option $opt; $options.Json = $true }
            default { throw (New-UnknownOptionError -Name $opt.Name) }
        }
        $index++
    }

    $mode = 'chains'
    if ($positional.Count -gt 0) {
        $candidate = [string]$positional[0]
        if (@('chains', 'list', 'probe') -contains $candidate) {
            $mode = $candidate
            $positional.RemoveAt(0)
        }
    }

    $displayNames = @{
        Keyword            = '--keyword'
        ClashApi           = '--clash-api'
        ClashSecret        = '--clash-secret'
        ProxyUrl           = '--proxy-url'
        TimeoutSeconds     = '--timeout'
        SettleMilliseconds = '--settle-ms'
        Json               = '--json'
    }

    $params = @{}
    switch ($mode) {
        'chains' {
            Assert-AllowedOptions -Options $options -Allowed @('Keyword', 'ClashApi', 'ClashSecret', 'TimeoutSeconds', 'Json') -Context "'proxy chains'" -DisplayNames $displayNames
            if ($positional.Count -gt 1) {
                throw ("Unexpected argument '{0}' for 'proxy chains'. Pass at most one keyword." -f [string]$positional[1])
            }
            if ($positional.Count -eq 1) {
                if ($options.ContainsKey('Keyword')) {
                    throw 'Keyword was given both as an argument and with --keyword.'
                }
                $options.Keyword = [string]$positional[0]
            }
            if ($options.ContainsKey('Keyword')) { $params.Keyword = [string]$options.Keyword }
            if ($options.ContainsKey('ClashApi')) { $params.ClashApi = [string]$options.ClashApi }
            if ($options.ContainsKey('ClashSecret')) { $params.ClashSecret = [string]$options.ClashSecret }
            if ($options.ContainsKey('TimeoutSeconds')) { $params.TimeoutSeconds = [int]$options.TimeoutSeconds }
            if ($options.ContainsKey('Json')) { $params.Json = $true }
            Invoke-ToolScript -ScriptName 'proxy-chains.ps1' -Parameters $params
        }
        'list' {
            Assert-AllowedOptions -Options $options -Allowed @('ClashApi', 'ClashSecret') -Context "'proxy list'" -DisplayNames $displayNames
            Assert-NoPositionals -Positional $positional -Context "'proxy list'"
            if ($options.ContainsKey('ClashApi')) { $params.ClashApi = [string]$options.ClashApi }
            if ($options.ContainsKey('ClashSecret')) { $params.ClashSecret = [string]$options.ClashSecret }
            $params.ListGroups = $true
            Invoke-ToolScript -ScriptName 'exit-probe.ps1' -Parameters $params
        }
        'probe' {
            Assert-AllowedOptions -Options $options -Allowed @('ClashApi', 'ClashSecret', 'ProxyUrl', 'SettleMilliseconds') -Context "'proxy probe'" -DisplayNames $displayNames
            if ($positional.Count -lt 1) {
                throw "'proxy probe' requires a Selector group name."
            }
            $params.Group = [string]$positional[0]
            if ($positional.Count -gt 1) {
                $nodes = @()
                for ($i = 1; $i -lt $positional.Count; $i++) {
                    $nodes += [string]$positional[$i]
                }
                $params.Nodes = [string[]]$nodes
            }
            if ($options.ContainsKey('ClashApi')) { $params.ClashApi = [string]$options.ClashApi }
            if ($options.ContainsKey('ClashSecret')) { $params.ClashSecret = [string]$options.ClashSecret }
            if ($options.ContainsKey('ProxyUrl')) { $params.ProxyUrl = [string]$options.ProxyUrl }
            if ($options.ContainsKey('SettleMilliseconds')) { $params.SettleMilliseconds = [int]$options.SettleMilliseconds }
            Invoke-ToolScript -ScriptName 'exit-probe.ps1' -Parameters $params
        }
    }
    $script:ExitCode = $script:LastToolExitCode
}

function Invoke-RulesCommand {
    param([string[]]$Tokens)

    $options = @{}
    $positional = New-Object System.Collections.ArrayList
    $index = 0
    $literal = $false
    while ($index -lt $Tokens.Count) {
        $token = [string]$Tokens[$index]
        if ($literal) {
            [void]$positional.Add($token)
            $index++
            continue
        }
        if ($token -eq '--') {
            $literal = $true
            $index++
            continue
        }
        if (Test-HelpToken -Token $token) {
            Show-CommandHelp -Name 'rules'
            $script:ExitCode = 0
            return
        }
        if (-not $token.StartsWith('--')) {
            if ($token.StartsWith('-') -and $token.Length -gt 1) {
                throw (New-UnknownOptionError -Name $token)
            }
            [void]$positional.Add($token)
            $index++
            continue
        }
        $opt = Split-OptionToken -Token $token
        switch ($opt.Name) {
            '--config' { $options.ConfigPath = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--clash-api' { $options.ClashApi = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--clash-secret' { $options.ClashSecret = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--timeout' { $options.TimeoutSeconds = Get-IntegerOptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) -Minimum 1 -Maximum 60 }
            '--json' { Assert-SwitchOption -Option $opt; $options.Json = $true }
            default { throw (New-UnknownOptionError -Name $opt.Name) }
        }
        $index++
    }

    if ($positional.Count -eq 0) {
        throw "'rules' requires a domain name or URL."
    }
    if ($positional.Count -gt 1) {
        throw ("Unexpected argument '{0}'. Pass one domain or URL." -f [string]$positional[1])
    }
    if ($options.ContainsKey('ConfigPath') -and ($options.ContainsKey('ClashApi') -or $options.ContainsKey('ClashSecret'))) {
        throw 'Use either --config or --clash-api/--clash-secret, not both.'
    }

    $params = @{}
    $params.Domain = [string]$positional[0]
    if ($options.ContainsKey('ConfigPath')) { $params.ConfigPath = [string]$options.ConfigPath }
    if ($options.ContainsKey('ClashApi')) { $params.ClashApi = [string]$options.ClashApi }
    if ($options.ContainsKey('ClashSecret')) { $params.ClashSecret = [string]$options.ClashSecret }
    if ($options.ContainsKey('TimeoutSeconds')) { $params.TimeoutSeconds = [int]$options.TimeoutSeconds }
    if ($options.ContainsKey('Json')) { $params.Json = $true }

    Invoke-ToolScript -ScriptName 'rule-match.ps1' -Parameters $params
    $script:ExitCode = $script:LastToolExitCode
}

function Invoke-MonitorCommand {
    param([string[]]$Tokens)

    $params = @{}
    $index = 0
    while ($index -lt $Tokens.Count) {
        $token = [string]$Tokens[$index]
        if (Test-HelpToken -Token $token) {
            Show-CommandHelp -Name 'monitor'
            $script:ExitCode = 0
            return
        }
        if (-not $token.StartsWith('--')) {
            if ($token.StartsWith('-') -and $token.Length -gt 1) {
                throw (New-UnknownOptionError -Name $token)
            }
            throw ("Unexpected argument '{0}'. monitor takes options only." -f $token)
        }
        $opt = Split-OptionToken -Token $token
        switch ($opt.Name) {
            '--duration' { $params.DurationSeconds = Get-IntegerOptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) -Minimum 1 -Maximum 3600 }
            '--process' { $params.ProcessFilter = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--proxy-url' { $params.ProxyUrl = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--output' { $params.OutputFile = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--force' { Assert-SwitchOption -Option $opt; $params.Force = $true }
            '--json' { throw 'Option --json is not supported by the monitor command.' }
            default { throw (New-UnknownOptionError -Name $opt.Name) }
        }
        $index++
    }

    Invoke-ToolScript -ScriptName 'netmon.ps1' -Parameters $params
    $script:ExitCode = $script:LastToolExitCode
}

function Invoke-RegionCommand {
    param([string[]]$Tokens)

    $options = @{}
    $positional = New-Object System.Collections.ArrayList
    $index = 0
    while ($index -lt $Tokens.Count) {
        $token = [string]$Tokens[$index]
        if (Test-HelpToken -Token $token) {
            Show-CommandHelp -Name 'region'
            $script:ExitCode = 0
            return
        }
        if (-not $token.StartsWith('--')) {
            if ($token.StartsWith('-') -and $token.Length -gt 1) {
                throw (New-UnknownOptionError -Name $token)
            }
            [void]$positional.Add($token)
            $index++
            continue
        }
        $opt = Split-OptionToken -Token $token
        switch ($opt.Name) {
            '--proxy-url' { $options.ProxyUrl = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--no-proxy' { Assert-SwitchOption -Option $opt; $options.NoProxy = $true }
            '--base-url' { $options.BaseUrl = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--path' { $options.Path = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
            '--timeout' { $options.TimeoutSeconds = Get-IntegerOptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) -Minimum 1 -Maximum 120 }
            '--api-key' {
                throw 'API keys are not accepted as CLI options. Set GEMINI_API_KEY (or GOOGLE_API_KEY) instead.'
            }
            '--json' { throw 'Option --json is not supported by the region command.' }
            default { throw (New-UnknownOptionError -Name $opt.Name) }
        }
        $index++
    }

    Assert-NoPositionals -Positional $positional -Context "'region'"
    if ($options.ContainsKey('ProxyUrl') -and $options.ContainsKey('NoProxy')) {
        throw 'Use either --proxy-url or --no-proxy, not both.'
    }

    $params = @{}
    if ($options.ContainsKey('ProxyUrl')) { $params.ProxyUrl = [string]$options.ProxyUrl }
    if ($options.ContainsKey('NoProxy')) { $params.NoProxy = $true }
    if ($options.ContainsKey('BaseUrl')) { $params.BaseUrl = [string]$options.BaseUrl }
    if ($options.ContainsKey('Path')) { $params.Path = [string]$options.Path }
    if ($options.ContainsKey('TimeoutSeconds')) { $params.TimeoutSeconds = [int]$options.TimeoutSeconds }

    Invoke-ToolScript -ScriptName 'check-api-region.ps1' -Parameters $params
    $script:ExitCode = $script:LastToolExitCode
}

function Invoke-LaunchCommand {
    param([string[]]$Tokens)

    $params = @{}
    $appArguments = New-Object System.Collections.ArrayList
    $executable = ''
    $index = 0
    $literal = $false
    while ($index -lt $Tokens.Count) {
        $token = [string]$Tokens[$index]

        # Everything after the executable belongs to the application.
        if ($executable -ne '') {
            [void]$appArguments.Add($token)
            $index++
            continue
        }

        if ($literal) {
            $executable = $token
            $literal = $false
            $index++
            continue
        }
        if ($token -eq '--') {
            $literal = $true
            $index++
            continue
        }
        if (Test-HelpToken -Token $token) {
            Show-CommandHelp -Name 'launch'
            $script:ExitCode = 0
            return
        }
        if ($token.StartsWith('--')) {
            $opt = Split-OptionToken -Token $token
            switch ($opt.Name) {
                '--proxy-url' { $params.ProxyUrl = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
                '--no-proxy-check' { Assert-SwitchOption -Option $opt; $params.NoProxyCheck = $true }
                '--wait' { Assert-SwitchOption -Option $opt; $params.Wait = $true }
                '--working-dir' { $params.WorkingDirectory = Get-OptionValue -Option $opt -Tokens $Tokens -Index ([ref]$index) }
                default { throw (New-UnknownOptionError -Name $opt.Name) }
            }
            $index++
            continue
        }
        if ($token.StartsWith('-') -and $token.Length -gt 1) {
            throw (New-UnknownOptionError -Name $token)
        }
        $executable = $token
        $index++
    }

    if ([string]::IsNullOrWhiteSpace($executable)) {
        throw 'launch requires an executable path or command name.'
    }

    $params.Executable = $executable
    if ($appArguments.Count -gt 0) {
        $forwarded = @()
        foreach ($item in $appArguments) {
            $forwarded += [string]$item
        }
        $params.Arguments = [string[]]$forwarded
    }

    Invoke-ToolScript -ScriptName 'launch-with-proxy.ps1' -Parameters $params
    $script:ExitCode = $script:LastToolExitCode
}

# ---------------------------------------------------------------------------
# Interactive menu (no arguments)
# ---------------------------------------------------------------------------

function Show-Menu {
    Write-Host ''
    Write-Host '=== Menu ===' -ForegroundColor Cyan
    Write-Host '  1  Full diagnostics (doctor)'
    Write-Host '  2  Proxy and network check'
    Write-Host '  3  Active proxy chains'
    Write-Host '  4  Match a domain against rules'
    Write-Host '  5  List proxy groups'
    Write-Host '  6  Probe exit nodes of a group'
    Write-Host '  7  Start connection monitor'
    Write-Host '  8  Check API exit region'
    Write-Host '  9  Launch an application with proxy'
    Write-Host '  H  Help'
    Write-Host '  0  Exit'
}

function Show-MenuExitCode {
    Write-Host ''
    if ($script:LastToolExitCode -eq 0) {
        Write-Host 'Completed (exit code 0).' -ForegroundColor DarkGray
    } else {
        Write-Host ("Completed with exit code {0}." -f $script:LastToolExitCode) -ForegroundColor Yellow
    }
}

function Wait-MenuContinue {
    $line = Read-Host 'Press Enter to return to the menu (0 to exit)'
    if ($null -eq $line) { return $false }
    $trimmed = $line.Trim()
    if ($trimmed -eq '0' -or $trimmed -eq 'q' -or $trimmed -eq 'Q') { return $false }
    return $true
}

function Invoke-Menu {
    Write-Host ("Antigravity Region Fix {0} - interactive menu" -f $script:CliVersion) -ForegroundColor White
    Write-Host 'Read-only checks unless a command asks the proxy controller to act or launches an app.' -ForegroundColor DarkGray

    while ($true) {
        Show-Menu
        $choice = Read-Host 'Select an option'
        if ($null -eq $choice) { return }
        $choice = $choice.Trim()
        if ($choice -eq '') { continue }
        if ($choice -eq '0' -or $choice -eq 'q' -or $choice -eq 'Q') { return }

        $ranAction = $true
        try {
            switch ($choice) {
                '1' {
                    Invoke-DoctorCommand -Tokens @()
                    Show-MenuExitCode
                }
                '2' {
                    Invoke-NetworkCommand -Tokens @()
                    Show-MenuExitCode
                }
                '3' {
                    $keyword = Read-Host 'Host keyword (blank for all connections)'
                    $tokens = @('chains')
                    if ($null -ne $keyword -and -not [string]::IsNullOrWhiteSpace($keyword)) {
                        $tokens += @('--keyword', $keyword.Trim())
                    }
                    Invoke-ProxyCommand -Tokens $tokens
                    Show-MenuExitCode
                }
                '4' {
                    $domain = Read-Host 'Domain or URL to match'
                    if ($null -eq $domain -or [string]::IsNullOrWhiteSpace($domain)) {
                        Write-Host 'Cancelled.'
                    } else {
                        $config = Read-Host 'Rule file path (blank to use the Clash / mihomo controller)'
                        $tokens = @($domain.Trim())
                        if ($null -ne $config -and -not [string]::IsNullOrWhiteSpace($config)) {
                            $tokens += @('--config', $config.Trim())
                        }
                        Invoke-RulesCommand -Tokens $tokens
                        Show-MenuExitCode
                    }
                }
                '5' {
                    Invoke-ProxyCommand -Tokens @('list')
                    Show-MenuExitCode
                }
                '6' {
                    $group = Read-Host 'Selector group name'
                    if ($null -eq $group -or [string]::IsNullOrWhiteSpace($group)) {
                        Write-Host 'Cancelled.'
                    } else {
                        Invoke-ProxyCommand -Tokens @('probe', $group.Trim())
                        Show-MenuExitCode
                    }
                }
                '7' {
                    $duration = Read-Host 'Sampling duration in seconds (default 30)'
                    if ($null -eq $duration -or [string]::IsNullOrWhiteSpace($duration)) { $duration = '30' }
                    Invoke-MonitorCommand -Tokens @('--duration', $duration.Trim())
                    Show-MenuExitCode
                }
                '8' {
                    Invoke-RegionCommand -Tokens @()
                    Show-MenuExitCode
                }
                '9' {
                    $exe = Read-Host 'Application executable path or command name (blank to cancel)'
                    if ($null -eq $exe -or [string]::IsNullOrWhiteSpace($exe)) {
                        Write-Host 'Cancelled.'
                    } else {
                        $proxy = Read-Host 'Proxy endpoint (blank for default)'
                        $tokens = @('launch')
                        if ($null -ne $proxy -and -not [string]::IsNullOrWhiteSpace($proxy)) {
                            $tokens += @('--proxy-url', $proxy.Trim())
                        }
                        $tokens += $exe.Trim()
                        Invoke-LaunchCommand -Tokens $tokens
                        Show-MenuExitCode
                    }
                }
                'h' { Show-GeneralHelp }
                'help' { Show-GeneralHelp }
                default {
                    $ranAction = $false
                    Write-Host ("[warn] Unknown selection: {0}" -f $choice) -ForegroundColor Yellow
                }
            }
        } catch {
            Write-Host ('[fail] ' + $_.Exception.Message) -ForegroundColor Red
        }

        if ($ranAction) {
            if (-not (Wait-MenuContinue)) { return }
        }
    }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

$script:RawTokens = @($args | ForEach-Object { [string]$_ })

if ($script:RawTokens.Count -eq 0) {
    Invoke-Menu
    exit 0
}

$first = [string]$script:RawTokens[0]

if ($first -eq '--help' -or $first -eq '-Help' -or $first -eq '-h' -or $first -eq '-?' -or
    $first -eq '/?' -or $first -eq 'help') {
    try {
        if ($script:RawTokens.Count -gt 1) {
            Show-CommandHelp -Name ([string]$script:RawTokens[1])
        } elseif ($first -eq 'help') {
            Show-GeneralHelp
        } else {
            Show-GeneralHelp
        }
    } catch {
        Write-UsageError -Message $_.Exception.Message
        exit 2
    }
    exit 0
}

if ($first -eq '--version' -or $first -eq '-Version' -or $first -eq 'version') {
    Show-Version
    exit 0
}

$command = $first.ToLowerInvariant()
$rest = @()
if ($script:RawTokens.Count -gt 1) {
    $rest = @($script:RawTokens[1..($script:RawTokens.Count - 1)])
}

try {
    switch ($command) {
        'doctor' { Invoke-DoctorCommand -Tokens $rest }
        'network' { Invoke-NetworkCommand -Tokens $rest }
        'proxy' { Invoke-ProxyCommand -Tokens $rest }
        'rules' { Invoke-RulesCommand -Tokens $rest }
        'monitor' { Invoke-MonitorCommand -Tokens $rest }
        'region' { Invoke-RegionCommand -Tokens $rest }
        'launch' { Invoke-LaunchCommand -Tokens $rest }
        'help' {
            if ($rest.Count -gt 0) { Show-CommandHelp -Name ([string]$rest[0]) } else { Show-GeneralHelp }
            $script:ExitCode = 0
        }
        'version' { Show-Version; $script:ExitCode = 0 }
        default {
            if ($first.StartsWith('-')) {
                throw (New-UnknownOptionError -Name $first)
            }
            throw ("Unknown command '{0}'." -f $first)
        }
    }
} catch {
    Write-UsageError -Message $_.Exception.Message
    exit 2
}

exit $script:ExitCode
