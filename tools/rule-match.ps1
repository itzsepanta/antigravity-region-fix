#Requires -Version 5.1
<#
.SYNOPSIS
    Reports which Clash / mihomo rule a domain matches.

.DESCRIPTION
    Rules are evaluated from top to bottom; the first match wins. Rule types
    that require live routing data (GEOIP, GEOSITE, RULE-SET, IP-CIDR,
    PROCESS-NAME, ...) are reported as skipped and do not stop the search.

    Use -ConfigPath to parse a configuration file offline, or omit it to read
    the rule list that the running proxy core actually loaded.

.PARAMETER Domain
    Domain to test. A full URL is accepted; the host is extracted.

.PARAMETER ConfigPath
    Clash / mihomo YAML configuration file.

.PARAMETER ClashApi
    Controller URL. Defaults to CLASH_API or http://127.0.0.1:9090.

.PARAMETER ClashSecret
    Controller secret. Defaults to CLASH_SECRET.

.EXAMPLE
    .\tools\rule-match.ps1 daily-cloudcode-pa.googleapis.com -ConfigPath .\config.yaml

.EXAMPLE
    .\tools\rule-match.ps1 https://generativelanguage.googleapis.com/v1beta/models

.NOTES
    Exit codes: 0 = a supported rule matched, 2 = no supported rule matched,
    1 = the rule source could not be read.
#>

[CmdletBinding(DefaultParameterSetName = 'Api')]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Domain,

    [Parameter(ParameterSetName = 'File')]
    [Alias('File')]
    [string]$ConfigPath,

    [Parameter(ParameterSetName = 'Api')]
    [string]$ClashApi,

    [Parameter(ParameterSetName = 'Api')]
    [string]$ClashSecret,

    [ValidateRange(1, 60)]
    [int]$TimeoutSeconds = 6
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

$domainName = $Domain.Trim()
if ($domainName -match '^[A-Za-z][A-Za-z0-9+.-]*://') {
    try { $domainName = ([uri]$domainName).Host } catch { }
} elseif ($domainName.Contains('/')) {
    $domainName = $domainName.Split('/')[0]
}
if ([string]::IsNullOrWhiteSpace($domainName)) {
    Write-Host '[fail] The domain is empty after normalization.' -ForegroundColor Red
    exit 2
}

try {
    if ($PSCmdlet.ParameterSetName -eq 'File') {
        $rules = Get-RuleListFromFile -Path $ConfigPath
        $source = $ConfigPath
    } else {
        $rules = Get-RuleListFromApi -ClashApi $ClashApi `
            -ClashSecret $ClashSecret -TimeoutSeconds $TimeoutSeconds
        $source = Resolve-ClashApiBase -ClashApi $ClashApi
    }
} catch {
    Write-Host ('[fail] ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}

$ruleCount = @($rules).Count
Write-Host ("Rules loaded: {0}" -f $ruleCount)
Write-Host ("Source:       {0}" -f $source)
Write-Host ("Domain:       {0}" -f $domainName)
Write-Host ''

if ($ruleCount -eq 0) {
    Write-Host 'No rules were found in the source.' -ForegroundColor Yellow
    exit 2
}

$match = Find-RuleMatch -Rules $rules -Domain $domainName

if ($match.Matched) {
    if ($match.Type -ieq 'MATCH') {
        Write-Host ("Matched rule #{0}: MATCH -> {1}" -f $match.Index, $match.Policy) -ForegroundColor Green
    } else {
        Write-Host ("Matched rule #{0}: {1},{2} -> {3}" -f $match.Index, $match.Type, $match.Payload, $match.Policy) -ForegroundColor Green
    }
} else {
    Write-Host 'No offline-evaluable rule matched; the final MATCH/final policy applies.' -ForegroundColor Yellow
}

if ($match.SkippedTypes.Count -gt 0) {
    $summary = ($match.SkippedTypes.GetEnumerator() | Sort-Object Key |
        ForEach-Object { '{0} ({1})' -f $_.Key, $_.Value }) -join ', '
    Write-Host ("Skipped rules that need live routing data: {0}" -f $summary)
}

Write-Host ''
Write-Host 'Reminder: the running rule list is authoritative. A file that was saved'
Write-Host 'is not proof that the proxy core loaded or applied it.'

if ($match.Matched) { exit 0 }
exit 2
