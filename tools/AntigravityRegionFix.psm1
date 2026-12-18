#Requires -Version 5.1
<#
.SYNOPSIS
    Shared functions for the Windows diagnostics tools.

.DESCRIPTION
    Pure PowerShell implementation of the checks used by the scripts in this
    folder. The module has no third-party dependencies and works on Windows
    PowerShell 5.1 and PowerShell 7+.

    Only documented Windows interfaces are used:
      * per-user WinINET proxy settings (registry)
      * HTTP(S) requests through an explicit HTTP proxy
      * Get-NetTCPConnection for process-level connection sampling
      * the proxy client's HTTP external controller API (Clash / mihomo)

    The module never changes system proxy settings, never patches binaries and
    never touches authentication or licensing data.
#>

if ($PSVersionTable.PSVersion.Major -lt 6) {
    # Windows PowerShell 5.1 needs an explicit reference and modern TLS.
    try { Add-Type -AssemblyName System.Net.Http -ErrorAction Stop } catch { }
    try {
        $current = [System.Net.ServicePointManager]::SecurityProtocol
        if (($current -band [System.Net.SecurityProtocolType]::Tls12) -eq 0) {
            [System.Net.ServicePointManager]::SecurityProtocol =
                $current -bor [System.Net.SecurityProtocolType]::Tls12
        }
    } catch { }
}

$script:DefaultProxyEndpoint = '127.0.0.1:7897'
$script:DefaultClashApi = 'http://127.0.0.1:9090'

foreach ($libraryFile in @(
        'Proxy.ps1',
        'Http.ps1',
        'Clash.ps1',
        'Rules.ps1',
        'Netmon.ps1',
        'Classify.ps1',
        'Format.ps1'
    )) {
    . (Join-Path (Join-Path $PSScriptRoot 'lib') $libraryFile)
}

Export-ModuleMember -Function @(
    'ConvertTo-ProxyEndpoint',
    'ConvertFrom-HostPort',
    'Test-IsLocalAddress',
    'Test-TcpEndpoint',
    'Get-ProxyEnvironment',
    'ConvertFrom-WinInetProxyString',
    'Get-SystemProxyInfo',
    'Protect-ProxyValue',
    'Invoke-HttpRequest',
    'Test-ProxyEndpoint',
    'Get-ExitRegion',
    'Resolve-ClashApiBase',
    'Invoke-ClashApi',
    'Get-ClashConnections',
    'Select-ConnectionRow',
    'ConvertTo-RuleDomain',
    'Test-DomainRule',
    'ConvertFrom-RuleConfig',
    'Get-RuleListFromFile',
    'Get-RuleListFromApi',
    'Find-RuleMatch',
    'Get-NetmonSummary',
    'ConvertTo-NetmonHost',
    'Get-GoogleAiErrorKind',
    'Get-ProcessName',
    'Format-ProcessArgument'
)
