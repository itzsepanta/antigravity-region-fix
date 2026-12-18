#Requires -Version 5.1
<#
.SYNOPSIS
    Samples Windows TCP connections and separates proxied from direct traffic.

.DESCRIPTION
    Every sampling tick, reads established TCP connections with
    Get-NetTCPConnection, resolves the owning process and writes one line per
    connection to a log file. At the end, classifies each remote endpoint:

      * remote == proxy endpoint  -> proxied
      * public remote endpoint    -> direct (needs investigation)
      * loopback/private/LAN      -> local, ignored

    Windows does not expose remote peers for UDP endpoints through
    Get-NetUDPEndpoint or netstat, so QUIC/UDP traffic cannot be attributed by
    this tool. That limitation is documented in docs\windows.md.

    Start the target application, then let it make a real request while the
    sampler is running.

.PARAMETER DurationSeconds
    Sampling duration, 1-3600 seconds. Default: 120.

.PARAMETER ProcessFilter
    Optional case-insensitive regular expression applied to process names when
    the summary is built, for example "antigravity|language_server".

.PARAMETER ProxyUrl
    HTTP proxy endpoint. Defaults to HTTPS_PROXY, then HTTP_PROXY, then
    127.0.0.1:7897.

.PARAMETER OutputFile
    Raw log path. Defaults to a timestamped file in the user's temp folder.
    The parent directory is created when needed. An existing file is not
    overwritten unless -Force is specified.

.PARAMETER Force
    Overwrite an existing log file at -OutputFile.

.EXAMPLE
    .\tools\netmon.ps1 120 "Antigravity|language_server"

.EXAMPLE
    .\tools\netmon.ps1 -DurationSeconds 60 -OutputFile "C:\Temp\netmon test.log"
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateRange(1, 3600)]
    [int]$DurationSeconds = 120,

    [Parameter(Position = 1)]
    [AllowEmptyString()]
    [string]$ProcessFilter = '',

    [string]$ProxyUrl,

    [string]$OutputFile,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

if ($null -eq (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue)) {
    Write-Host '[fail] Get-NetTCPConnection is unavailable.' -ForegroundColor Red
    Write-Host '       It is part of the built-in NetTCPIP module on Windows 8 / Server 2012 and later.'
    exit 2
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
    Write-Host ('[fail] ' + $_.Exception.Message) -ForegroundColor Red
    exit 2
}

if ([string]::IsNullOrWhiteSpace($OutputFile)) {
    $OutputFile = Join-Path ([System.IO.Path]::GetTempPath()) (
        'netmon-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}

try {
    $resolvedOutput = [System.IO.Path]::GetFullPath($OutputFile)
} catch {
    Write-Host ('[fail] Invalid output path: ' + $OutputFile) -ForegroundColor Red
    exit 2
}

if (Test-Path -LiteralPath $resolvedOutput -PathType Container) {
    Write-Host ('[fail] Output path is a directory: ' + $resolvedOutput) -ForegroundColor Red
    exit 2
}

if ((Test-Path -LiteralPath $resolvedOutput -PathType Leaf) -and -not $Force) {
    Write-Host ('[fail] Output file already exists: ' + $resolvedOutput) -ForegroundColor Red
    Write-Host '       Pass -Force to overwrite it or choose a different -OutputFile.'
    exit 2
}

$outputDirectory = [System.IO.Path]::GetDirectoryName($resolvedOutput)
if (-not [string]::IsNullOrWhiteSpace($outputDirectory) -and
    -not (Test-Path -LiteralPath $outputDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}

Write-Host 'Antigravity Region Fix - process-level connection sampler' -ForegroundColor White
Write-Host ("Sampling {0}s, proxy endpoint {1}" -f $DurationSeconds, $endpoint.Display)
Write-Host 'Now let the target application make a real request...'
Write-Host ''

$writer = $null
$nameCache = @{}
$deadline = (Get-Date).AddSeconds($DurationSeconds)
$successfulTicks = 0
$failedTicks = 0

try {
    $writer = [System.IO.StreamWriter]::new(
        $resolvedOutput, $false, [System.Text.UTF8Encoding]::new($false))
    $writer.AutoFlush = $true

    while ((Get-Date) -lt $deadline) {
        $timestamp = Get-Date -Format 'HH:mm:ss'
        try {
            $connections = @(Get-NetTCPConnection -State Established -ErrorAction Stop)
            $successfulTicks++
        } catch {
            $failedTicks++
            $connections = @()
        }

        foreach ($connection in $connections) {
            $processId = [int]$connection.OwningProcess
            if (-not $nameCache.ContainsKey($processId)) {
                $nameCache[$processId] = Get-ProcessName -ProcessId $processId
            }
            $processName = ([string]$nameCache[$processId]).Replace('|', '_')

            $remoteHost = [string]$connection.RemoteAddress
            if ($remoteHost.Contains(':')) {
                $remote = '[' + $remoteHost + ']:' + $connection.RemotePort
            } else {
                $remote = $remoteHost + ':' + $connection.RemotePort
            }

            $writer.WriteLine(
                ('{0}|{1}|{2}|{3}' -f $timestamp, $processId, $processName, $remote))
        }

        if ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 250
        }
    }
} finally {
    if ($null -ne $writer) {
        $writer.Dispose()
    }
}

Write-Host ''
$summary = Get-NetmonSummary -LogPath $resolvedOutput -Proxy $endpoint.Authority -Filter $ProcessFilter

Write-Host '== Proxied (remote endpoint equals the proxy endpoint) ==' -ForegroundColor Cyan
if ($summary.Proxied.Count -eq 0) {
    Write-Host '  (none)'
} else {
    foreach ($row in $summary.Proxied) {
        $name = [string]$row.Name
        if ($name.Length -gt 46) { $name = $name.Substring($name.Length - 46) }
        Write-Host ("  pid={0,-7} {1,-46} samples={2}" -f $row.Pid, $name, $row.Samples)
    }
}

Write-Host ''
Write-Host '== Direct to public Internet (investigate only the target process) ==' -ForegroundColor Cyan
if ($summary.Direct.Count -eq 0) {
    Write-Host '  (none)'
} else {
    foreach ($row in $summary.Direct) {
        $name = [string]$row.Name
        if ($name.Length -gt 40) { $name = $name.Substring($name.Length - 40) }
        Write-Host ("  pid={0,-7} {1,-40} -> {2}" -f $row.Pid, $name, $row.Remote)
    }
}

Write-Host ''
Write-Host ("Lines: {0}  Considered: {1}  Skipped: {2}" -f $summary.Lines, $summary.Considered, $summary.Skipped)
Write-Host ("Raw log: {0}" -f $resolvedOutput)
if ($failedTicks -gt 0 -and $successfulTicks -eq 0) {
    Write-Host '[fail] Every connection sample failed. Try running PowerShell as administrator.' -ForegroundColor Red
    exit 1
}
if ($failedTicks -gt 0) {
    Write-Host ("[warn] {0} of {1} sampling tick(s) failed; results may be incomplete." -f $failedTicks, ($failedTicks + $successfulTicks)) -ForegroundColor Yellow
}

Write-Host ''
Write-Host 'Notes:'
Write-Host '  * Direct connections from unrelated apps (browsers, updaters) are normal.'
Write-Host '  * Only established TCP connections are sampled; UDP/QUIC peers are not visible.'
Write-Host '  * A direct connection from the target app means it is not using the proxy.'
exit 0
