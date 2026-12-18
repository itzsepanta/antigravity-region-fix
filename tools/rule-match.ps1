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

.PARAMETER Json
    Emit one JSON object instead of the text report, for scripts and
    automation. Exit codes are unchanged.

.EXAMPLE
    .\tools\rule-match.ps1 daily-cloudcode-pa.googleapis.com -ConfigPath .\config.yaml

.EXAMPLE
    .\tools\rule-match.ps1 https://generativelanguage.googleapis.com/v1beta/models

.NOTES
    Exit codes: 0 = a supported rule matched, 2 = invalid/empty domain or no
    supported offline-evaluable rule matched, 1 = the rule source could not
    be read.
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
    [int]$TimeoutSeconds = 6,

    [switch]$Json
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

$domainName = ConvertTo-RuleDomain -Value $Domain
if ([string]::IsNullOrWhiteSpace($domainName)) {
    $message = 'Invalid or empty domain. Pass a hostname such as generativelanguage.googleapis.com or a full URL.'
    if ($Json) {
        Write-Output ([pscustomobject]@{
                Ok = $false; Domain = ''; Source = ''; RuleCount = 0; Matched = $false
                Rule = $null; SkippedTypes = [pscustomobject]@{}; Message = $message
            } | ConvertTo-Json -Depth 5)
        exit 2
    }
    Write-Host ('[fail] ' + $message) -ForegroundColor Red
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
    $message = $_.Exception.Message
    if ($Json) {
        Write-Output ([pscustomobject]@{
                Ok = $false; Domain = $domainName; Source = ''; RuleCount = 0; Matched = $false
                Rule = $null; SkippedTypes = [pscustomobject]@{}; Message = $message
            } | ConvertTo-Json -Depth 5)
        exit 1
    }
    Write-Host ('[fail] ' + $message) -ForegroundColor Red
    exit 1
}

$ruleCount = @($rules).Count

if ($Json) {
    if ($ruleCount -eq 0) {
        Write-Output ([pscustomobject]@{
                Ok = $true; Domain = $domainName; Source = $source; RuleCount = 0; Matched = $false
                Rule = $null; SkippedTypes = [pscustomobject]@{}
                Message = 'No rules were found in the source.'
            } | ConvertTo-Json -Depth 5)
        exit 2
    }
    $match = Find-RuleMatch -Rules $rules -Domain $domainName
    $skipped = [ordered]@{}
    foreach ($key in @($match.SkippedTypes.Keys | Sort-Object)) {
        $skipped[[string]$key] = [int]$match.SkippedTypes[$key]
    }
    $ruleObject = $null
    $message = 'No offline-evaluable rule matched; the final MATCH/final policy applies.'
    if ($match.Matched) {
        $ruleObject = [pscustomobject]@{
            Index   = [int]$match.Index
            Type    = [string]$match.Type
            Payload = [string]$match.Payload
            Policy  = [string]$match.Policy
        }
        $message = ''
    }
    Write-Output ([pscustomobject]@{
            Ok           = $true
            Domain       = $domainName
            Source       = $source
            RuleCount    = $ruleCount
            Matched      = [bool]$match.Matched
            Rule         = $ruleObject
            SkippedTypes = [pscustomobject]$skipped
            Message      = $message
        } | ConvertTo-Json -Depth 5)
    if ($match.Matched) { exit 0 }
    exit 2
}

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
