function Get-ProcessName {
    <#
    .SYNOPSIS
        Resolves a process ID to a process name, or '?' when unavailable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [int]$ProcessId
    )

    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $process) { return '?' }
    return [string]$process.ProcessName
}

function ConvertTo-NetmonHost {
    <#
    .SYNOPSIS
        Normalises a host for log comparison (localhost and IPv4-mapped IPv6).
    #>
    param([AllowEmptyString()][string]$HostName = '')

    $value = ([string]$HostName).Trim().TrimEnd('.').ToLowerInvariant()
    if ($value.Length -eq 0) { return '' }
    if ($value -eq 'localhost') { return '127.0.0.1' }

    $ip = $null
    if ([System.Net.IPAddress]::TryParse($value, [ref]$ip)) {
        if ($ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6 -and $ip.IsIPv4MappedToIPv6) {
            return $ip.MapToIPv4().ToString()
        }
        return $ip.ToString().ToLowerInvariant()
    }
    return $value
}

function Get-NetmonSummary {
    <#
    .SYNOPSIS
        Aggregates a netmon sample log into proxied and direct connections.
    .DESCRIPTION
        The log format is one sample per line:

            HH:mm:ss|pid|process-name|remote-address:port

        A remote endpoint equal to the proxy endpoint is counted as proxied.
        A remote endpoint that is not a loopback/private/link-local/CGNAT
        address is counted as direct. All other remotes (local IPC, LAN) are
        ignored.

        This function performs no network access, which makes it usable in tests
        and for analyzing a log captured earlier.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogPath,

        [string]$Proxy = '127.0.0.1:7897',

        [AllowEmptyString()]
        [string]$Filter = ''
    )

    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        throw "Netmon log not found: $LogPath"
    }

    $proxyEndpoint = ConvertTo-ProxyEndpoint -Value $Proxy
    $proxyKey = (ConvertTo-NetmonHost -HostName $proxyEndpoint.Host) + ':' + $proxyEndpoint.Port

    $filterRegex = $null
    if (-not [string]::IsNullOrWhiteSpace($Filter)) {
        try {
            $filterRegex = [regex]::new($Filter, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        } catch {
            throw "Invalid process filter regular expression: $Filter"
        }
    }

    $proxied = @{}
    $direct = @{}
    $lineCount = 0
    $skipped = 0
    $considered = 0

    foreach ($rawLine in @(Get-Content -LiteralPath $LogPath -Encoding UTF8 -ErrorAction Stop)) {
        $lineCount++
        $parts = ([string]$rawLine) -split '\|', 4
        if ($parts.Count -lt 4) { $skipped++; continue }

        $timestamp = $parts[0]
        $processId = $parts[1]
        $processName = $parts[2]
        $remote = $parts[3]

        if ($null -ne $filterRegex -and -not $filterRegex.IsMatch($processName)) { continue }
        $considered++

        $remoteEndpoint = ConvertFrom-HostPort -Endpoint $remote
        if ($null -eq $remoteEndpoint -or $null -eq $remoteEndpoint.Port) { $skipped++; continue }

        $remoteHost = ConvertTo-NetmonHost -HostName $remoteEndpoint.Host
        $remoteKey = $remoteHost + ':' + $remoteEndpoint.Port

        if ($remoteKey -eq $proxyKey) {
            $key = $processId + '|' + $processName
            if ($proxied.ContainsKey($key)) {
                $proxied[$key].Samples++
            } else {
                $proxied[$key] = [pscustomobject]@{
                    Pid     = $processId
                    Name    = $processName
                    Samples = 1
                }
            }
            continue
        }

        if (-not (Test-IsLocalAddress -Address $remoteHost)) {
            $key = $processId + '|' + $remote
            if (-not $direct.ContainsKey($key)) {
                $direct[$key] = [pscustomobject]@{
                    Pid    = $processId
                    Name   = $processName
                    Remote = $remote
                }
            }
        }
    }

    $proxiedRows = @($proxied.Values | Sort-Object -Property @{ Expression = 'Samples'; Descending = $true }, Name)
    $directRows = @($direct.Values | Sort-Object -Property Pid, Remote)

    return [pscustomobject]@{
        Proxied    = $proxiedRows
        Direct     = $directRows
        Lines      = $lineCount
        Considered = $considered
        Skipped    = $skipped
        ProxyKey  = $proxyKey
        LogPath   = $LogPath
    }
}
