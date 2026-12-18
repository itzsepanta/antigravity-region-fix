#Requires -Version 5.1
<#
.SYNOPSIS
    Shows active connections and the proxy group/node chain that carries them.

.DESCRIPTION
    Queries the Clash / mihomo HTTP external controller and prints each active
    connection's host, matched rule and chain. The last chain entry is the
    policy group; the entry before it is the actual node.

    The controller must be reachable over HTTP. Unix sockets and Windows named
    pipes are not supported by these scripts.

.PARAMETER Keyword
    Optional case-insensitive host filter, for example "cloudcode-pa".

.PARAMETER ClashApi
    Controller URL. Defaults to CLASH_API or http://127.0.0.1:9090.

.PARAMETER ClashSecret
    Controller secret. Defaults to CLASH_SECRET.

.PARAMETER Json
    Emit one JSON object instead of the table, for scripts and automation.

.EXAMPLE
    .\tools\proxy-chains.ps1 cloudcode-pa

.EXAMPLE
    .\tools\proxy-chains.ps1 -ClashApi http://127.0.0.1:9091

.NOTES
    Exit codes: 0 = completed (including zero matching connections),
    1 = the proxy controller could not be reached or rejected the request.
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [AllowEmptyString()]
    [string]$Keyword = '',

    [string]$ClashApi,
    [string]$ClashSecret,

    [ValidateRange(1, 60)]
    [int]$TimeoutSeconds = 6,

    [switch]$Json
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

try {
    $connections = Get-ClashConnections -ClashApi $ClashApi `
        -ClashSecret $ClashSecret -TimeoutSeconds $TimeoutSeconds
} catch {
    $errorMessage = $_.Exception.Message
    if ($Json) {
        Write-Output ([pscustomobject]@{
                Ok              = $false
                Controller      = ''
                Keyword         = $Keyword
                ConnectionCount = 0
                UniqueHosts     = 0
                Rows            = @()
                Error           = $errorMessage
            } | ConvertTo-Json -Depth 5)
        exit 1
    }
    Write-Host ('[fail] ' + $errorMessage) -ForegroundColor Red
    Write-Host ''
    Write-Host 'Hints:'
    Write-Host '  * Set CLASH_API / CLASH_SECRET, or pass -ClashApi / -ClashSecret.'
    Write-Host '  * Enable "External Controller" in the proxy client and keep the port local.'
    Write-Host '  * The controller connection list resets whenever the proxy core restarts.'
    exit 1
}

$rows = @(Select-ConnectionRow -Connections $connections -Keyword $Keyword)
$base = Resolve-ClashApiBase -ClashApi $ClashApi
$seen = @{}
foreach ($row in $rows) {
    $seen[$row.Host] = $true
}

if ($Json) {
    $jsonRows = @($rows | ForEach-Object {
            [pscustomobject]@{
                Host  = [string]$_.Host
                Rule  = [string]$_.Rule
                Chain = [string]$_.Chain
            }
        })
    Write-Output ([pscustomobject]@{
            Ok              = $true
            Controller      = $base
            Keyword         = $Keyword
            ConnectionCount = $rows.Count
            UniqueHosts     = $seen.Count
            Rows            = $jsonRows
            Error           = ''
        } | ConvertTo-Json -Depth 5)
    exit 0
}

if ($rows.Count -eq 0) {
    if ([string]::IsNullOrWhiteSpace($Keyword)) {
        Write-Host 'No active connections are reported by the proxy controller.'
    } else {
        Write-Host ("No active connections matched '{0}'." -f $Keyword)
    }
    Write-Host 'Generate traffic in the target application, then run this again.'
    exit 0
}

Write-Host ("Controller: {0}" -f $base)
if (-not [string]::IsNullOrWhiteSpace($Keyword)) {
    Write-Host ("Filter: {0}" -f $Keyword)
}
Write-Host ''
Write-Host ("{0,-46} {1,-28} {2}" -f 'HOST', 'RULE', 'CHAIN')

foreach ($row in $rows) {
    $hostText = $row.Host
    if ($hostText.Length -gt 46) { $hostText = $hostText.Substring(0, 46) }
    $ruleText = $row.Rule
    if ($ruleText.Length -gt 28) { $ruleText = $ruleText.Substring(0, 28) }
    Write-Host ("{0,-46} {1,-28} {2}" -f $hostText, $ruleText, $row.Chain)
}

Write-Host ''
Write-Host ("{0} connection row(s), {1} unique host(s)." -f $rows.Count, $seen.Count)
Write-Host 'If the chain is not the group you expected, fix rule order/coverage (docs\clash-notes.md).'
exit 0
