#Requires -Version 5.1
<#
.SYNOPSIS
    Verifies the current exit region with a real Google AI API request.

.DESCRIPTION
    Sends one minimal models.list request with your own Gemini API key and
    classifies the response:

      * HTTP 200                        -> this request was not location-rejected
      * FAILED_PRECONDITION + location  -> the exit region is rejected
      * API_KEY_INVALID / INVALID_ARGUMENT -> credential problem; region not evaluated
      * 401 / 403 / 429                 -> auth, permission or quota problem

    The API key is sent in the x-goog-api-key header, never in the URL, and is
    never printed. Do not pass secrets on a shared command line; prefer the
    GEMINI_API_KEY environment variable.

    The tool does not bypass access controls. If Google rejects the region or
    the account, that is reported as a finding.

.PARAMETER ApiKey
    Gemini API key. Defaults to GEMINI_API_KEY, then GOOGLE_API_KEY.

.PARAMETER ProxyUrl
    HTTP proxy endpoint. Defaults to HTTPS_PROXY, then HTTP_PROXY, then
    127.0.0.1:7897.

.PARAMETER NoProxy
    Send the request directly, without a proxy.

.PARAMETER BaseUrl
    API base URL. Default: https://generativelanguage.googleapis.com

.PARAMETER Path
    Request path. Default: /v1beta/models

.EXAMPLE
    $env:GEMINI_API_KEY = 'your-key'
    .\tools\check-api-region.ps1

.NOTES
    Exit codes: 0 = accepted, 1 = region rejected, 2 = invalid input or
    auth/credential/permission problem, 3 = quota, invalid request or other
    unknown HTTP result, 4 = network failure.
#>

[CmdletBinding()]
param(
    [string]$ApiKey = $env:GEMINI_API_KEY,

    [string]$ProxyUrl,

    [switch]$NoProxy,

    [string]$BaseUrl = 'https://generativelanguage.googleapis.com',

    [string]$Path = '/v1beta/models',

    [ValidateRange(1, 120)]
    [int]$TimeoutSeconds = 15
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

if ([string]::IsNullOrWhiteSpace($ApiKey)) { $ApiKey = $env:GOOGLE_API_KEY }
if ([string]::IsNullOrWhiteSpace($ApiKey)) {
    Write-Host '[fail] No API key provided.' -ForegroundColor Red
    Write-Host '       Set GEMINI_API_KEY (recommended) or pass -ApiKey.'
    Write-Host '       Use your own key. Never share keys or commit them to a repository.'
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

if (-not $NoProxy) {
    try {
        $endpoint = ConvertTo-ProxyEndpoint -Value $ProxyUrl
    } catch {
        Write-Host ('[fail] ' + $_.Exception.Message) -ForegroundColor Red
        exit 2
    }
}

try {
    $baseUri = [uri]([string]$BaseUrl).Trim()
} catch {
    Write-Host '[fail] Invalid -BaseUrl. Expected an absolute http:// or https:// URL.' -ForegroundColor Red
    exit 2
}
if (-not $baseUri.IsAbsoluteUri -or
    ($baseUri.Scheme -ne 'http' -and $baseUri.Scheme -ne 'https') -or
    [string]::IsNullOrWhiteSpace($baseUri.Host)) {
    Write-Host '[fail] Invalid -BaseUrl. Expected an absolute http:// or https:// URL.' -ForegroundColor Red
    exit 2
}
if (-not [string]::IsNullOrEmpty($baseUri.UserInfo)) {
    Write-Host '[fail] -BaseUrl must not contain credentials. Use -ApiKey or GEMINI_API_KEY.' -ForegroundColor Red
    exit 2
}
if (-not [string]::IsNullOrEmpty($baseUri.Query) -or -not [string]::IsNullOrEmpty($baseUri.Fragment)) {
    Write-Host '[fail] -BaseUrl must not contain a query string or fragment.' -ForegroundColor Red
    exit 2
}

if ([string]::IsNullOrWhiteSpace($Path)) { $Path = '/' }
if (-not $Path.StartsWith('/')) { $Path = '/' + $Path }
if ($Path -match '[\s\x00-\x1F]') {
    Write-Host '[fail] Invalid -Path. The request path must not contain whitespace or control characters.' -ForegroundColor Red
    exit 2
}
try {
    $uri = ([string]([uri](([string]$BaseUrl).Trim().TrimEnd('/') + $Path)))
    $targetUri = [uri]$uri
} catch {
    Write-Host '[fail] Invalid -BaseUrl or -Path combination.' -ForegroundColor Red
    exit 2
}
if (-not [string]::IsNullOrEmpty($targetUri.UserInfo)) {
    Write-Host '[fail] -BaseUrl must not contain credentials.' -ForegroundColor Red
    exit 2
}
$uri = $targetUri.AbsoluteUri

$arguments = @{
    Uri            = $uri
    Headers        = @{ 'x-goog-api-key' = $ApiKey }
    TimeoutSeconds = $TimeoutSeconds
}
if ($NoProxy) {
    $arguments['NoProxy'] = $true
} else {
    $arguments['ProxyUrl'] = $endpoint.Url
}

Write-Host 'Antigravity Region Fix - real API region check' -ForegroundColor White
if ($NoProxy) {
    Write-Host 'Proxy: direct connection (no proxy)'
} else {
    Write-Host ("Proxy: {0}" -f $endpoint.Display)
}
Write-Host ("Target: {0}" -f $uri)
Write-Host ''

$response = Invoke-HttpRequest @arguments

if (-not [string]::IsNullOrWhiteSpace($response.Error)) {
    Write-Host ('[fail] Request failed: ' + $response.Error) -ForegroundColor Red
    Write-Host '       Check the proxy, DNS and network path first (tools\doctor.ps1).'
    exit 4
}

$classification = Get-GoogleAiErrorKind -StatusCode $response.StatusCode -Body $response.Content

Write-Host ("HTTP {0} {1} in {2} ms" -f $response.StatusCode, $response.StatusDescription, $response.DurationMs)
if (-not [string]::IsNullOrWhiteSpace($classification.GoogleStatus)) {
    Write-Host ("Google status: {0}" -f $classification.GoogleStatus)
}
if (-not [string]::IsNullOrWhiteSpace($classification.Message)) {
    $message = $classification.Message
    if (-not [string]::IsNullOrEmpty($ApiKey)) { $message = $message.Replace($ApiKey, '***') }
    if ($message.Length -gt 300) { $message = $message.Substring(0, 300) + '...' }
    Write-Host ("Message: {0}" -f $message)
}
Write-Host ''

switch ($classification.Kind) {
    'ok' {
        $modelCount = -1
        try {
            $data = $response.Content | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $data.models) { $modelCount = @($data.models).Count }
        } catch { }
        if ($modelCount -ge 0) {
            Write-Host ("[ok] Request accepted; {0} model(s) are visible to this key." -f $modelCount) -ForegroundColor Green
        } else {
            Write-Host '[ok] Request accepted.' -ForegroundColor Green
        }
        Write-Host '     This request was not rejected for location. Account or project-level'
        Write-Host '     restrictions can still apply to other endpoints.'
        exit 0
    }
    'location' {
        Write-Host '[region] Google rejected this exit region for the API request.' -ForegroundColor Red
        Write-Host '         Change the proxy exit path, then repeat. Do not trust node names:'
        Write-Host '         confirm with real requests and tools\exit-probe.ps1.'
        exit 1
    }
    'credentials' {
        Write-Host '[auth] The API key is invalid or not accepted for this API.' -ForegroundColor Yellow
        Write-Host '       The location check was not evaluated, so the region is still unknown.'
        exit 2
    }
    'auth' {
        Write-Host '[auth] Authentication failed (401). The region was not evaluated.' -ForegroundColor Yellow
        exit 2
    }
    'permission' {
        Write-Host '[permission] The identity is authenticated but not permitted (403).' -ForegroundColor Yellow
        Write-Host '             Check project, API enablement and account eligibility.'
        exit 2
    }
    'quota' {
        Write-Host '[quota] Quota or rate limit reached (429). The region was not evaluated.' -ForegroundColor Yellow
        exit 3
    }
    'request' {
        Write-Host '[request] Google rejected the request as invalid. The region was not evaluated.' -ForegroundColor Yellow
        Write-Host '          Check the request path, parameters and API version.'
        exit 3
    }
    'precondition' {
        Write-Host '[other] Google returned FAILED_PRECONDITION without a location message.' -ForegroundColor Yellow
        Write-Host '        The region was not confirmed; inspect the status and message above.'
        exit 3
    }
    default {
        Write-Host '[unknown] The response does not match a known region/auth classification.' -ForegroundColor Yellow
        Write-Host '          Inspect the status and message above before changing anything.'
        exit 3
    }
}
