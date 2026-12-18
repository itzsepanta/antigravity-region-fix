#Requires -Version 5.1
<#
.SYNOPSIS
    Starts an application with proxy environment variables set for that process.

.DESCRIPTION
    Windows GUI applications started from the Start menu or a desktop shortcut
    do not inherit variables from your terminal. Electron, Go and Node-based
    helpers also often ignore the per-user Windows proxy setting.

    This launcher sets HTTP_PROXY, HTTPS_PROXY and a loopback NO_PROXY entry in
    its own process, starts the target application so that it inherits them,
    then restores the previous values. Nothing is written to the registry or to
    the application files.

    The proxy is not validated beyond a quick TCP connection check; run
    tools\doctor.ps1 for a full check.

.PARAMETER Executable
    Full path or command name of the application, for example
    "C:\Users\you\AppData\Local\Programs\Antigravity\Antigravity.exe".

.PARAMETER Arguments
    Arguments passed to the application. Named switches such as --proxy-server
    are parsed by PowerShell; pass them after --% or use -Arguments @('...').

.PARAMETER ProxyUrl
    HTTP proxy endpoint. Defaults to HTTPS_PROXY, then HTTP_PROXY, then
    127.0.0.1:7897.

.PARAMETER NoProxyCheck
    Skip the quick TCP reachability check of the proxy.

.PARAMETER Wait
    Wait for the application to exit and return its exit code.

.PARAMETER WorkingDirectory
    Working directory for the new process. Defaults to the application folder.

.EXAMPLE
    .\tools\launch-with-proxy.ps1 "C:\Program Files\Antigravity\Antigravity.exe"

.EXAMPLE
    .\tools\launch-with-proxy.ps1 "C:\Program Files\Antigravity\Antigravity.exe" -ProxyUrl 127.0.0.1:7890

.EXAMPLE
    .\tools\launch-with-proxy.ps1 "C:\Tools\app.exe" -Arguments @('--proxy-server=http://127.0.0.1:7897')

.NOTES
    Exit codes: 0 = started, 1 = proxy warning (still started), 2 = invalid
    input or launch failure. With -Wait the application's exit code is returned.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Executable,

    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    [string[]]$Arguments,

    [string]$ProxyUrl,

    [switch]$NoProxyCheck,

    [switch]$Wait,

    [string]$WorkingDirectory
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AntigravityRegionFix.psm1') -Force

function Resolve-ExecutablePath {
    param([string]$Name)

    if (Test-Path -LiteralPath $Name -PathType Leaf) {
        return (Resolve-Path -LiteralPath $Name).ProviderPath
    }

    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($null -ne $command) { return [string]$command.Source }
    return ''
}

$resolvedExecutable = Resolve-ExecutablePath -Name $Executable
if ([string]::IsNullOrWhiteSpace($resolvedExecutable)) {
    Write-Host ("[fail] Executable not found: {0}" -f $Executable) -ForegroundColor Red
    Write-Host '       Pass a full path in quotes, or a command name that is on PATH.'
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
    if ($endpoint.Scheme -ne 'http' -and $endpoint.Scheme -ne 'https') {
        throw ("Only HTTP(S) proxies are supported by this launcher, got '{0}'." -f $endpoint.Scheme)
    }
} catch {
    Write-Host ('[fail] ' + $_.Exception.Message) -ForegroundColor Red
    exit 2
}

$proxyWarning = $false
if (-not $NoProxyCheck) {
    if (-not (Test-TcpEndpoint -HostName $endpoint.Host -Port $endpoint.Port -TimeoutMs 1000)) {
        Write-Host ("[warn] Nothing is listening on {0} yet." -f $endpoint.Authority) -ForegroundColor Yellow
        Write-Host '       Start the proxy client first. Launching anyway.'
        $proxyWarning = $true
    }
}

$originalProxyValues = @{}
foreach ($name in @('HTTPS_PROXY', 'HTTP_PROXY', 'NO_PROXY')) {
    $originalProxyValues[$name] = [Environment]::GetEnvironmentVariable($name)
}

$noProxyEntries = New-Object System.Collections.ArrayList
$candidateNoProxy = @($originalProxyValues['NO_PROXY'], 'localhost,127.0.0.1,::1') -join ','
foreach ($entry in ($candidateNoProxy -split ',')) {
    $trimmedEntry = $entry.Trim()
    if ($trimmedEntry.Length -eq 0) { continue }
    if ($noProxyEntries -notcontains $trimmedEntry) { [void]$noProxyEntries.Add($trimmedEntry) }
}
$noProxyValue = $noProxyEntries -join ','

$process = $null
$launchError = ''

try {
    Set-Item -Path 'Env:HTTPS_PROXY' -Value $endpoint.Url
    Set-Item -Path 'Env:HTTP_PROXY' -Value $endpoint.Url
    Set-Item -Path 'Env:NO_PROXY' -Value $noProxyValue

    $argumentLine = ''
    if ($null -ne $Arguments -and @($Arguments).Count -gt 0) {
        $quoted = @($Arguments | ForEach-Object { Format-ProcessArgument -Argument ([string]$_) })
        $argumentLine = $quoted -join ' '
    }

    $startParameters = @{
        FilePath     = $resolvedExecutable
        PassThru     = $true
        ErrorAction  = 'Stop'
    }
    if (-not [string]::IsNullOrWhiteSpace($argumentLine)) {
        $startParameters['ArgumentList'] = $argumentLine
    }
    if ([string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        $applicationDirectory = [System.IO.Path]::GetDirectoryName($resolvedExecutable)
        if (-not [string]::IsNullOrWhiteSpace($applicationDirectory) -and
            (Test-Path -LiteralPath $applicationDirectory -PathType Container)) {
            $startParameters['WorkingDirectory'] = $applicationDirectory
        }
    } else {
        if (-not (Test-Path -LiteralPath $WorkingDirectory -PathType Container)) {
            throw "Working directory not found: $WorkingDirectory"
        }
        $startParameters['WorkingDirectory'] = (Resolve-Path -LiteralPath $WorkingDirectory).ProviderPath
    }

    Write-Host 'Antigravity Region Fix - proxy launcher' -ForegroundColor White
    Write-Host ("Executable: {0}" -f $resolvedExecutable)
    Write-Host ("Proxy:      {0}" -f $endpoint.Url)
    Write-Host ("NO_PROXY:   {0}" -f $noProxyValue)
    Write-Host ''
    Write-Host 'Starting the application with these variables in its environment...'

    $process = Start-Process @startParameters

    if ($null -eq $process) {
        throw 'Start-Process did not return a process.'
    }

    Write-Host ("[ok] Started PID {0}." -f $process.Id) -ForegroundColor Green
    Write-Host '     Verify with tools\netmon.ps1 and a real request in the application.'
} catch {
    $launchError = $_.Exception.Message
} finally {
    foreach ($name in $originalProxyValues.Keys) {
        $value = $originalProxyValues[$name]
        if ($null -eq $value) {
            Remove-Item -Path ('Env:' + $name) -ErrorAction SilentlyContinue
        } else {
            Set-Item -Path ('Env:' + $name) -Value $value
        }
    }
}

if (-not [string]::IsNullOrWhiteSpace($launchError)) {
    Write-Host ('[fail] Could not start the application: ' + $launchError) -ForegroundColor Red
    Write-Host '       Check the path, permissions and whether the file is blocked by policy.'
    exit 2
}

if ($Wait) {
    $process.WaitForExit()
    Write-Host ("Application exited with code {0}." -f $process.ExitCode)
    exit $process.ExitCode
}

Write-Host ''
Write-Host 'Note: only this process tree inherits the variables. A shortcut started'
Write-Host '      later from the Start menu will not.'
if ($proxyWarning) { exit 1 }
exit 0
