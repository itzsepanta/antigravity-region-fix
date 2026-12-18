#Requires -Version 5.1
<#
.SYNOPSIS
    One-shot Windows diagnostic for Google AI "location is not supported" errors.

.DESCRIPTION
    Checks, in order:
      1. Proxy environment variables in the current process.
      2. Per-user Windows (WinINET) proxy settings.
      3. Proxy reachability.
      4. Exit IP and third-party GeoIP data.
      5. Rule matches for key Google AI domains.

    The checks are read-only. Nothing is changed on the system.

.PARAMETER ProxyUrl
    HTTP proxy endpoint. Defaults to HTTPS_PROXY, then HTTP_PROXY, then
    127.0.0.1:7897.

.PARAMETER ConfigPath
    Clash / mihomo YAML file used for offline rule matching. When omitted, the
    running rule list is read from the proxy controller.

.PARAMETER ClashApi
    HTTP external controller URL. Defaults to CLASH_API or
    http://127.0.0.1:9090.

.PARAMETER ClashSecret
    Controller secret. Defaults to CLASH_SECRET.

.PARAMETER SkipNetwork
    Skip checks 3 and 4. Useful for offline smoke tests.

.PARAMETER SkipWinHttp
    Do not run "netsh winhttp show proxy".

.PARAMETER SkipRules
    Skip the rule-match section (checks 1-4 only).

.EXAMPLE
    .\tools\doctor.ps1

.EXAMPLE
    .\tools\doctor.ps1 -ProxyUrl 127.0.0.1:7890 -ConfigPath "$env:APPDATA\io.github.clash-verge-rev.clash-verge-rev\profiles\config.yaml"

.NOTES
    Exit codes: 0 = checks completed without a proxy failure (warnings are
    informational), 1 = proxy connectivity check failed, 2 = invalid proxy
    endpoint or rule configuration could not be loaded. Exit-region lookup
    and running-rule-source failures are reported as warnings without changing
    the exit code.
#>

[CmdletBinding()]
param(
    [string]$ProxyUrl,
    [string]$ConfigPath,
    [string]$ClashApi,
    [string]$ClashSecret,
    [switch]$SkipNetwork,
    [switch]$SkipWinHttp,
    [switch]$SkipRules
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

function Write-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host "=== $Title ===" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Message)
    Write-Host "  [ok]   $Message" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Message)
    Write-Host "  [warn] $Message" -ForegroundColor Yellow
}

function Write-Bad {
    param([string]$Message)
    Write-Host "  [fail] $Message" -ForegroundColor Red
}

function Write-Info {
    param([string]$Message)
    Write-Host "  $Message"
}

$exitCode = 0

$version = '1.0.0'
$versionPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'VERSION'
if (Test-Path -LiteralPath $versionPath -PathType Leaf) {
    $version = (Get-Content -LiteralPath $versionPath -TotalCount 1).Trim()
}

Write-Host "Antigravity Region Fix $version - Windows diagnostics" -ForegroundColor White
Write-Info "PowerShell: $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"
Write-Info "OS:         $([Environment]::OSVersion.VersionString)"
Write-Info "Directory:  $(Get-Location)"

$environment = Get-ProxyEnvironment
if ([string]::IsNullOrWhiteSpace($ProxyUrl)) {
    if (-not [string]::IsNullOrWhiteSpace($environment.PreferredHttpProxy)) {
        $ProxyUrl = $environment.PreferredHttpProxy
    } else {
        $ProxyUrl = '127.0.0.1:7897'
    }
}

try {
    $endpoint = ConvertTo-ProxyEndpoint -Value $ProxyUrl
} catch {
    Write-Bad $_.Exception.Message
    exit 2
}

Write-Section '1. Proxy environment variables'
if ($environment.HasAny) {
    foreach ($name in @('HTTPS_PROXY', 'HTTP_PROXY', 'ALL_PROXY')) {
        if ($environment.Values.ContainsKey($name)) {
            $displayValue = Protect-ProxyValue -Value $environment.Values[$name]
            Write-Ok ("{0}={1}" -f $name, $displayValue)
        }
    }
    if ($environment.Values.ContainsKey('NO_PROXY')) {
        Write-Ok ("NO_PROXY={0}" -f $environment.Values['NO_PROXY'])
    }
    Write-Info 'These variables only affect processes that inherit this environment.'
} else {
    Write-Warn 'No HTTP_PROXY / HTTPS_PROXY / ALL_PROXY / NO_PROXY variables are set.'
    Write-Info 'Go and Node-based helpers often ignore the Windows system proxy.'
    Write-Info 'Launch the application with tools\launch-with-proxy.ps1 to pass the proxy explicitly.'
}
Write-Info ("Proxy endpoint in use: {0}" -f $endpoint.Display)

Write-Section '2. Windows system proxy (per-user WinINET)'
try {
    $systemProxy = Get-SystemProxyInfo
    if (-not [string]::IsNullOrWhiteSpace($systemProxy.Error)) {
        Write-Warn ("Could not read WinINET settings: {0}" -f $systemProxy.Error)
    } elseif ($systemProxy.Enabled -and -not [string]::IsNullOrWhiteSpace($systemProxy.EffectiveProxy)) {
        Write-Ok ("System proxy is enabled: {0}" -f (Protect-ProxyValue -Value $systemProxy.EffectiveProxy))
    } elseif ($systemProxy.Enabled) {
        Write-Warn 'System proxy is enabled, but no HTTP/HTTPS proxy entry was found (for example a SOCKS-only setup).'
        Write-Info 'These tools require an HTTP proxy endpoint such as 127.0.0.1:7897.'
    } else {
        Write-Warn 'System proxy is disabled or has no server configured.'
    }
    if (-not [string]::IsNullOrWhiteSpace($systemProxy.BypassList)) {
        Write-Info ("Bypass list: {0}" -f $systemProxy.BypassList)
    }
    if (-not [string]::IsNullOrWhiteSpace($systemProxy.AutoConfigUrl)) {
        Write-Info ("PAC URL: {0}" -f (Protect-ProxyValue -Value $systemProxy.AutoConfigUrl))
    }
} catch {
    Write-Warn ("Could not read the system proxy: {0}" -f $_.Exception.Message)
}

if (-not $SkipWinHttp) {
    try {
        $winHttp = & netsh.exe winhttp show proxy 2>&1 | Out-String
        Write-Info 'WinHTTP configuration (informational):'
        foreach ($line in ($winHttp -split "`r?`n")) {
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                Write-Info ('    ' + $line.Trim())
            }
        }
    } catch {
        Write-Warn 'Could not run "netsh winhttp show proxy".'
    }
}

Write-Section '3. Proxy connectivity'
if ($SkipNetwork) {
    Write-Warn 'Skipped because -SkipNetwork was specified.'
} else {
    try {
        $probe = Test-ProxyEndpoint -ProxyUrl $endpoint.Url -TimeoutSeconds 8
        if ($probe.Ok) {
            Write-Ok ("Proxy reached gstatic.com/generate_204 (HTTP 204) in {0} ms." -f $probe.DurationMs)
        } elseif ([int]$probe.StatusCode -gt 0) {
            Write-Bad ("Proxy returned HTTP {0} instead of 204 after {1} ms." -f $probe.StatusCode, $probe.DurationMs)
            $exitCode = 1
        } else {
            Write-Bad ("Proxy check failed: {0}" -f $probe.Error)
            Write-Info 'Start the proxy client, confirm the port, or pass -ProxyUrl.'
            $exitCode = 1
        }
    } catch {
        Write-Bad ("Proxy check failed: {0}" -f $_.Exception.Message)
        $exitCode = 1
    }
}

Write-Section '4. Exit region'
if ($SkipNetwork) {
    Write-Warn 'Skipped because -SkipNetwork was specified.'
} else {
    try {
        $region = Get-ExitRegion -ProxyUrl $endpoint.Url -TimeoutSeconds 10
        if ($region.Ok) {
            Write-Info ("IP:      {0}" -f $region.Ip)
            Write-Info ("Country: {0} / {1} / {2}" -f $region.Country, $region.Region, $region.City)
            Write-Info ("ASN/Org: {0}" -f $region.Org)
            Write-Info 'This is third-party GeoIP data, not Google''s own location decision.'
        } else {
            Write-Warn ("Could not determine the exit region: {0}" -f $region.Error)
        }
    } catch {
        Write-Warn ("Could not determine the exit region: {0}" -f $_.Exception.Message)
    }
}

Write-Section '5. Rule matches for key Google AI domains'
$rules = $null
$ruleSource = ''
if ($SkipRules) {
    Write-Info 'Skipped because -SkipRules was specified.'
} elseif (-not [string]::IsNullOrWhiteSpace($ConfigPath)) {
    try {
        $rules = Get-RuleListFromFile -Path $ConfigPath
        $ruleSource = $ConfigPath
        Write-Ok ("Loaded {0} rules from {1}" -f @($rules).Count, $ruleSource)
    } catch {
        Write-Bad $_.Exception.Message
        $exitCode = 2
    }
} else {
    try {
        $rules = Get-RuleListFromApi -ClashApi $ClashApi -ClashSecret $ClashSecret
        $ruleSource = Resolve-ClashApiBase -ClashApi $ClashApi
        Write-Ok ("Loaded {0} running rules from {1}" -f @($rules).Count, $ruleSource)
    } catch {
        Write-Warn ("No rule source available: {0}" -f $_.Exception.Message)
        Write-Info 'Pass -ConfigPath, or start the proxy client and enable its HTTP external controller.'
    }
}

if ($null -ne $rules) {
    $allSkipped = @{}
    foreach ($domain in @(
            'generativelanguage.googleapis.com',
            'daily-cloudcode-pa.googleapis.com',
            'cloudaicompanion.googleapis.com'
        )) {
        $match = Find-RuleMatch -Rules $rules -Domain $domain
        if ($match.Matched) {
            if ($match.Type -ieq 'MATCH') {
                $description = 'MATCH -> ' + $match.Policy
            } else {
                $description = '{0},{1} -> {2}' -f $match.Type, $match.Payload, $match.Policy
            }
            Write-Ok ("{0}  =>  rule #{1}: {2}" -f $domain, $match.Index, $description)
        } else {
            Write-Warn ("{0}  =>  no offline-evaluable rule matched" -f $domain)
        }

        foreach ($key in $match.SkippedTypes.Keys) {
            if ($allSkipped.ContainsKey($key)) {
                $allSkipped[$key] += $match.SkippedTypes[$key]
            } else {
                $allSkipped[$key] = $match.SkippedTypes[$key]
            }
        }
    }

    if ($allSkipped.Count -gt 0) {
        $summary = ($allSkipped.GetEnumerator() | Sort-Object Key |
            ForEach-Object { '{0} ({1})' -f $_.Key, $_.Value }) -join ', '
        Write-Info ("Rules that cannot be evaluated offline were skipped: {0}" -f $summary)
    }
}

Write-Section '6. What to do next'
Write-Info 'Proxy check failed        -> start the proxy client or correct the port.'
Write-Info 'No proxy environment      -> launch the app with tools\launch-with-proxy.ps1.'
Write-Info 'Wrong exit region         -> verify with tools\check-api-region.ps1 using your own API key.'
Write-Info 'Rule miss                 -> inspect the running config and rule order (docs\clash-notes.md).'
Write-Info 'Still location-rejected   -> the region or account is not supported for this service.'
Write-Info '                             This project diagnoses configuration; it does not bypass access controls.'

exit $exitCode
