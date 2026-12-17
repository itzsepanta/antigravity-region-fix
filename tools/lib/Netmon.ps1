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
    $proxyKey = $proxyEndpoint.Host.ToLowerInvariant() + ':' + $proxyEndpoint.Port
    if ($proxyEndpoint.Host.ToLowerInvariant() -eq 'localhost') {
        $proxyKey = '127.0.0.1:' + $proxyEndpoint.Port
    }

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

        $remoteHost = $remoteEndpoint.Host.ToLowerInvariant()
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
