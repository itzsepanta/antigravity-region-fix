#Requires -Version 5.1
<#
.SYNOPSIS
    Validates the local environment before using the diagnostics tools.

.DESCRIPTION
    Checks the Windows version, PowerShell version, execution policy, required
    .NET types, the Get-NetTCPConnection cmdlet, the tool files, and the module
    self-test. Optional checks report whether a proxy is listening and which
    related environment variables are configured.

    This script is read-only. It does not install anything and does not change
    the execution policy. It is optional: arf.ps1 and the tools in tools\ work
    without running Setup.ps1 first.

.PARAMETER ProxyUrl
    Proxy endpoint used for the optional reachability check. Defaults to
    HTTPS_PROXY, then HTTP_PROXY, then 127.0.0.1:7897.

.PARAMETER SkipNetwork
    Skip the proxy reachability check.

.EXAMPLE
    .\Setup.ps1

.EXAMPLE
    .\Setup.ps1 -ProxyUrl 127.0.0.1:7890 -SkipNetwork
#>

[CmdletBinding()]
param(
    [string]$ProxyUrl,
    [switch]$SkipNetwork
)

$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$modulePath = Join-Path $root 'tools\AntigravityRegionFix.psm1'
$version = '1.0.0'
$versionPath = Join-Path $root 'VERSION'
if (Test-Path -LiteralPath $versionPath -PathType Leaf) {
    $version = (Get-Content -LiteralPath $versionPath -TotalCount 1).Trim()
}

Write-Host ("Antigravity Region Fix {0} - setup check" -f $version) -ForegroundColor White
Write-Host ("Folder: {0}" -f $root)
Write-Host ''

$script:RequiredFailures = 0
$script:OptionalFailures = 0
$script:Warnings = 0

function Write-Check {
    param(
        [ValidateSet('Required', 'Optional')]
        [string]$Section,
        [ValidateSet('ok', 'warn', 'fail', 'info')]
        [string]$Status,
        [string]$Message
    )

    switch ($Status) {
        'ok' { Write-Host ("  [ok]   {0}" -f $Message) -ForegroundColor Green }
        'warn' {
            Write-Host ("  [warn] {0}" -f $Message) -ForegroundColor Yellow
            if ($Section -eq 'Required') { $script:Warnings++ }
        }
        'fail' {
            Write-Host ("  [fail] {0}" -f $Message) -ForegroundColor Red
            if ($Section -eq 'Required') {
                $script:RequiredFailures++
            } else {
                $script:OptionalFailures++
            }
        }
        'info' { Write-Host ("  [info] {0}" -f $Message) }
    }
}

if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
    Write-Host ("[fail] Module not found: {0}" -f $modulePath) -ForegroundColor Red
    Write-Host '       Extract the whole repository, not only the scripts you need.'
    exit 2
}

try {
    Import-Module $modulePath -Force -ErrorAction Stop
} catch {
    Write-Host ('[fail] The module could not be loaded: ' + $_.Exception.Message) -ForegroundColor Red
    exit 2
}

Write-Host '=== Required ===' -ForegroundColor Cyan

$os = [Environment]::OSVersion
if ($os.Platform -eq [PlatformID]::Win32NT) {
    Write-Check -Section Required -Status ok -Message ("Windows detected: {0}" -f $os.VersionString)
} else {
    Write-Check -Section Required -Status fail -Message 'This port targets Windows. Use the upstream bash tools on macOS or Linux.'
}

$psVersion = $PSVersionTable.PSVersion
if ($psVersion.Major -gt 5 -or ($psVersion.Major -eq 5 -and $psVersion.Minor -ge 1)) {
    Write-Check -Section Required -Status ok -Message ("PowerShell {0} ({1})" -f $psVersion, $PSVersionTable.PSEdition)
} else {
    Write-Check -Section Required -Status fail -Message ("PowerShell {0} is too old. Version 5.1 or later is required." -f $psVersion)
}

if ([Environment]::Is64BitOperatingSystem) {
    Write-Check -Section Required -Status ok -Message '64-bit operating system'
} else {
    Write-Check -Section Required -Status warn -Message '32-bit operating system. The tools work, but some applications are 64-bit only.'
}

try {
    $policy = Get-ExecutionPolicy -Scope CurrentUser
    if ($policy -eq 'Restricted' -or $policy -eq 'AllSigned') {
        Write-Check -Section Required -Status warn -Message (
            "Execution policy for CurrentUser is {0}; unsigned scripts cannot run. " -f $policy +
            'Run: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned')
    } else {
        Write-Check -Section Required -Status ok -Message ("Execution policy (CurrentUser): {0}" -f $policy)
    }
} catch {
    Write-Check -Section Required -Status warn -Message 'Could not read the execution policy.'
}

$tlsNames = @([Enum]::GetNames([System.Net.SecurityProtocolType]))
if ($tlsNames -contains 'Tls12') {
    Write-Check -Section Required -Status ok -Message 'TLS 1.2 is available to .NET'
} else {
    Write-Check -Section Required -Status fail -Message 'TLS 1.2 is not available. Update Windows before using HTTPS checks.'
}

try {
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.Dispose()
    Write-Check -Section Required -Status ok -Message 'System.Net.Http.HttpClient is available'
} catch {
    Write-Check -Section Required -Status fail -Message ("System.Net.Http is unavailable: {0}" -f $_.Exception.Message)
}

if ($null -ne (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue)) {
    Write-Check -Section Required -Status ok -Message 'Get-NetTCPConnection is available (NetTCPIP module)'
} else {
    Write-Check -Section Required -Status fail -Message 'Get-NetTCPConnection is missing. tools\netmon.ps1 cannot sample connections.'
}

$requiredFiles = @(
    'arf.ps1',
    'tools\doctor.ps1',
    'tools\netmon.ps1',
    'tools\proxy-chains.ps1',
    'tools\rule-match.ps1',
    'tools\exit-probe.ps1',
    'tools\check-api-region.ps1',
    'tools\launch-with-proxy.ps1',
    'tools\AntigravityRegionFix.psm1',
    'tools\lib\Proxy.ps1',
    'tools\lib\Http.ps1',
    'tools\lib\Clash.ps1',
    'tools\lib\Rules.ps1',
    'tools\lib\Netmon.ps1',
    'tools\lib\Classify.ps1',
    'tools\lib\Format.ps1'
)

$missing = @()
foreach ($relativePath in $requiredFiles) {
    if (-not (Test-Path -LiteralPath (Join-Path $root $relativePath) -PathType Leaf)) {
        $missing += $relativePath
    }
}
if ($missing.Count -eq 0) {
    Write-Check -Section Required -Status ok -Message ("All {0} tool files are present" -f $requiredFiles.Count)
} else {
    Write-Check -Section Required -Status fail -Message ('Missing files: ' + ($missing -join ', '))
}

try {
    $selfTest = ConvertTo-ProxyEndpoint -Value '127.0.0.1:7897'
    if ($selfTest.Port -eq 7897 -and $selfTest.Scheme -eq 'http') {
        Write-Check -Section Required -Status ok -Message 'Module self-test passed'
    } else {
        Write-Check -Section Required -Status fail -Message 'Module self-test returned unexpected values.'
    }
} catch {
    Write-Check -Section Required -Status fail -Message ("Module self-test failed: {0}" -f $_.Exception.Message)
}

Write-Host ''
Write-Host '=== Optional configuration ===' -ForegroundColor Cyan

$isAdmin = $false
try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    $isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch { }
if ($isAdmin) {
    Write-Check -Section Optional -Status info -Message 'Running elevated: netmon can resolve more process names.'
} else {
    Write-Check -Section Optional -Status info -Message 'Not elevated. netmon still works, but some protected processes show as "?".'
}

if ([string]::IsNullOrWhiteSpace($ProxyUrl)) {
    $environment = Get-ProxyEnvironment
    if (-not [string]::IsNullOrWhiteSpace($environment.PreferredHttpProxy)) {
        $ProxyUrl = $environment.PreferredHttpProxy
    } else {
        $ProxyUrl = '127.0.0.1:7897'
    }
}

try {
    $endpoint = ConvertTo-ProxyEndpoint -Value $ProxyUrl
} catch {
    Write-Check -Section Optional -Status fail -Message $_.Exception.Message
    $endpoint = $null
}

if ($null -ne $endpoint) {
    Write-Check -Section Optional -Status info -Message ("Proxy endpoint for checks: {0}" -f $endpoint.Display)
    if ($SkipNetwork) {
        Write-Check -Section Optional -Status info -Message 'Proxy port check skipped (-SkipNetwork).'
    } elseif (Test-TcpEndpoint -HostName $endpoint.Host -Port $endpoint.Port -TimeoutMs 1000) {
        Write-Check -Section Optional -Status ok -Message ("Something is listening on {0}" -f $endpoint.Authority)
    } else {
        Write-Check -Section Optional -Status warn -Message (
            "Nothing is listening on {0}. Start the proxy client or pass -ProxyUrl." -f $endpoint.Authority)
    }
}

$environment = Get-ProxyEnvironment
if ($environment.HasAny) {
    $names = @($environment.Values.Keys | Sort-Object)
    Write-Check -Section Optional -Status info -Message ('Proxy variables set: ' + ($names -join ', '))
} else {
    Write-Check -Section Optional -Status info -Message 'No proxy environment variables are set in this window.'
}

if ([string]::IsNullOrWhiteSpace($env:CLASH_API)) {
    Write-Check -Section Optional -Status info -Message 'CLASH_API is not set; the default http://127.0.0.1:9090 is used.'
} else {
    try {
        $controllerBase = Resolve-ClashApiBase -ClashApi $env:CLASH_API
        Write-Check -Section Optional -Status ok -Message ("CLASH_API is set to {0}" -f $controllerBase)
    } catch {
        Write-Check -Section Optional -Status warn -Message ('CLASH_API is set but not usable: ' + $_.Exception.Message)
    }
}

if ([string]::IsNullOrWhiteSpace($env:CLASH_SECRET)) {
    Write-Check -Section Optional -Status info -Message 'CLASH_SECRET is not set. Set it only if your controller requires a secret.'
} else {
    Write-Check -Section Optional -Status ok -Message 'CLASH_SECRET is set (value not printed).'
}

if ([string]::IsNullOrWhiteSpace($env:GEMINI_API_KEY) -and [string]::IsNullOrWhiteSpace($env:GOOGLE_API_KEY)) {
    Write-Check -Section Optional -Status info -Message 'GEMINI_API_KEY is not set; only tools\check-api-region.ps1 needs it.'
} else {
    Write-Check -Section Optional -Status ok -Message 'A Gemini API key is available in the environment (value not printed).'
}

Write-Host ''
Write-Host '=== Next steps ===' -ForegroundColor Cyan
Write-Host '  1. Start your proxy client and confirm its HTTP port.'
Write-Host '  2. .\arf.ps1 doctor      (or .\arf.ps1 for the interactive menu)'
Write-Host '  3. .\arf.ps1 help        (or read docs\checklist.md)'
Write-Host ''

if ($script:RequiredFailures -gt 0) {
    Write-Host ("[fail] {0} required check(s) failed." -f $script:RequiredFailures) -ForegroundColor Red
    exit 1
}

if ($script:OptionalFailures -gt 0) {
    Write-Host '[fail] The proxy endpoint could not be parsed. Fix -ProxyUrl or the proxy environment variable.' -ForegroundColor Red
    exit 2
}

if ($script:Warnings -gt 0) {
    Write-Host ("[warn] All required checks passed, with {0} warning(s)." -f $script:Warnings) -ForegroundColor Yellow
} else {
    Write-Host '[ok] Environment check passed.' -ForegroundColor Green
}
exit 0
