#Requires -Version 5.1
<#
.SYNOPSIS
    Probes the exit IP of each node in a Clash / mihomo Selector group.

.DESCRIPTION
    Temporarily switches a Selector group node by node, records the exit IP,
    country and ASN through the proxy, then restores the original selection.

    The group must be a Selector and must carry the traffic you are testing.
    Switching a group that is not in the active chain has no visible effect.

    This tool changes proxy state temporarily. It does not change system
    settings, account data or application files.

.PARAMETER Group
    Selector group name, for example "AI-ONLY".

.PARAMETER Nodes
    Optional node names. When omitted, every node listed in the group is probed.

.PARAMETER ProxyUrl
    HTTP proxy endpoint. Defaults to HTTPS_PROXY, then HTTP_PROXY, then
    127.0.0.1:7897.

.PARAMETER ListGroups
    List proxy groups instead of probing.

.PARAMETER SettleMilliseconds
    Wait after switching a node before probing. Default: 700 ms.

.EXAMPLE
    .\tools\exit-probe.ps1 -ListGroups

.EXAMPLE
    .\tools\exit-probe.ps1 "AI-ONLY"

.EXAMPLE
    .\tools\exit-probe.ps1 "AI-ONLY" "US node 01" "US node 02"

.NOTES
    Exit codes: 0 = every probe and the restore succeeded, 1 = the controller
    could not be reached or the original selection could not be restored,
    2 = invalid input or the group is not a probeable Selector group.
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [AllowEmptyString()]
    [string]$Group = '',

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$Nodes,

    [string]$ProxyUrl,
    [string]$ClashApi,
    [string]$ClashSecret,

    [ValidateRange(0, 10000)]
    [int]$SettleMilliseconds = 700,

    [switch]$ListGroups
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

function Get-DisplayWidth {
    param([string]$Text, [int]$Width)
    if ($Text.Length -le $Width) { return $Text }
    return $Text.Substring(0, $Width)
}

if ($ListGroups) {
    try {
        $proxies = Invoke-ClashApi -Path '/proxies' -BaseUrl $ClashApi -Secret $ClashSecret
    } catch {
        Write-Host ('[fail] ' + $_.Exception.Message) -ForegroundColor Red
        exit 1
    }

    if ($null -eq $proxies) {
        Write-Host '[fail] The proxy controller returned no proxy data.' -ForegroundColor Red
        exit 1
    }

    # The Clash / mihomo API wraps the map in a top-level "proxies" object.
    if ($null -ne $proxies.PSObject.Properties['proxies']) {
        $proxies = $proxies.proxies
    }
    if ($null -eq $proxies) {
        Write-Host '[fail] The proxy controller returned no proxy data.' -ForegroundColor Red
        exit 1
    }

    Write-Host ("Controller: {0}" -f (Resolve-ClashApiBase -ClashApi $ClashApi))
    Write-Host ''
    Write-Host ("{0,-32} {1,-12} {2,-32} {3}" -f 'GROUP', 'TYPE', 'SELECTED', 'NODES')

    $names = @($proxies.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object)
    foreach ($name in $names) {
        $entry = $proxies.$name
        $type = [string]$entry.type
        if ($type -notin @('Selector', 'URLTest', 'Fallback', 'LoadBalance', 'Relay', 'Compatible')) {
            continue
        }
        $selected = [string]$entry.now
        $nodeCount = 0
        if ($null -ne $entry.all) { $nodeCount = @($entry.all).Count }
        Write-Host ("{0,-32} {1,-12} {2,-32} {3}" -f (Get-DisplayWidth $name 32), $type,
            (Get-DisplayWidth $selected 32), $nodeCount)
    }
    exit 0
}

if ([string]::IsNullOrWhiteSpace($Group)) {
    Write-Host 'Usage: .\tools\exit-probe.ps1 <selector-group> [node-name ...]' -ForegroundColor Yellow
    Write-Host '       .\tools\exit-probe.ps1 -ListGroups'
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

$encodedGroup = [uri]::EscapeDataString($Group)

try {
    $detail = Invoke-ClashApi -Path ('/proxies/' + $encodedGroup) `
        -BaseUrl $ClashApi -Secret $ClashSecret
} catch {
    $detailError = $_.Exception.Message
    if ($detailError -match 'HTTP 404') {
        Write-Host ("[fail] Group '{0}' was not found by the proxy controller." -f $Group) -ForegroundColor Red
        exit 2
    }
    Write-Host ('[fail] ' + $detailError) -ForegroundColor Red
    exit 1
}

if ($null -eq $detail) {
    Write-Host ("[fail] Group '{0}' was not found by the proxy controller." -f $Group) -ForegroundColor Red
    exit 2
}

$groupType = [string]$detail.type
if ($groupType -ne 'Selector') {
    Write-Host ("[fail] Group '{0}' has type '{1}'." -f $Group, $groupType) -ForegroundColor Red
    Write-Host '       Manual node switching is only supported for Selector groups.'
    Write-Host '       Create a Selector group in the proxy client, or switch nodes in its UI.'
    exit 2
}

$allNodes = @()
if ($null -ne $detail.all) { $allNodes = @($detail.all | ForEach-Object { [string]$_ }) }
$originalNode = [string]$detail.now

if ($null -ne $Nodes -and $Nodes.Count -gt 0) {
    $targetNodes = @($Nodes)
} else {
    $targetNodes = $allNodes
}

if ($targetNodes.Count -eq 0) {
    Write-Host ("[fail] Group '{0}' has no nodes to probe." -f $Group) -ForegroundColor Red
    exit 2
}

Write-Host ("Group: {0}    Original selection: {1}" -f $Group, $originalNode)
Write-Host ("Proxy: {0}" -f $endpoint.Display)
Write-Host ''
Write-Host ("{0,-24} {1,-18} {2,-5} {3}" -f 'NODE', 'EXIT_IP', 'CC', 'ASN / ORG')

$results = New-Object System.Collections.ArrayList
$restoreNeeded = $false
$script:probeError = $false

try {
    foreach ($node in $targetNodes) {
        if ($allNodes.Count -gt 0 -and $allNodes -notcontains $node) {
            Write-Host ("[warn] Node '{0}' is not listed in the group; trying anyway." -f $node) -ForegroundColor Yellow
        }

        $body = @{ name = $node } | ConvertTo-Json -Compress
        $restoreNeeded = $true
        [void](Invoke-ClashApi -Method PUT -Path ('/proxies/' + $encodedGroup) `
            -BaseUrl $ClashApi -Secret $ClashSecret -Body $body)

        if ($SettleMilliseconds -gt 0) { Start-Sleep -Milliseconds $SettleMilliseconds }

        $region = Get-ExitRegion -ProxyUrl $endpoint.Url -TimeoutSeconds 10
        $exitIp = $region.Ip
        $country = $region.Country
        $org = $region.Org
        if (-not $region.Ok) {
            $exitIp = 'FAIL'
            $country = '-'
            $org = $region.Error
        }

        [void]$results.Add([pscustomobject]@{
                Node    = $node
                ExitIp  = $exitIp
                Country = $country
                Org     = $org
            })
    }
} catch {
    Write-Host ('[fail] Probing stopped: ' + $_.Exception.Message) -ForegroundColor Red
    $script:probeError = $true
} finally {
    if ($restoreNeeded) {
        Write-Host ''
        if ([string]::IsNullOrWhiteSpace($originalNode)) {
            Write-Host '[warn] The original selection was empty and could not be restored.' -ForegroundColor Yellow
            Write-Host '       Set the group selection manually in the proxy client.'
            $script:probeError = $true
        } else {
            try {
                $restoreBody = @{ name = $originalNode } | ConvertTo-Json -Compress
                [void](Invoke-ClashApi -Method PUT -Path ('/proxies/' + $encodedGroup) `
                    -BaseUrl $ClashApi -Secret $ClashSecret -Body $restoreBody)
                Write-Host ("Restored original selection: {0}" -f $originalNode)
            } catch {
                Write-Host ("[warn] Could not restore the original selection '{0}': {1}" -f $originalNode, $_.Exception.Message) -ForegroundColor Yellow
                Write-Host '       Set it manually in the proxy client.'
                $script:probeError = $true
            }
        }
    }
}

Write-Host ''
foreach ($row in $results) {
    Write-Host ("{0,-24} {1,-18} {2,-5} {3}" -f (Get-DisplayWidth $row.Node 24),
        (Get-DisplayWidth $row.ExitIp 18), (Get-DisplayWidth $row.Country 5),
        (Get-DisplayWidth $row.Org 70))
}

Write-Host ''
Write-Host 'GeoIP data is a third-party opinion. Confirm the node with a real request:'
Write-Host '  .\tools\check-api-region.ps1'
Write-Host 'A node that looks correct in GeoIP can still be rejected by Google.'

if ($script:probeError) { exit 1 }
exit 0
