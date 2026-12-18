function ConvertTo-ProxyEndpoint {
    <#
    .SYNOPSIS
        Parses a proxy endpoint such as 127.0.0.1:7897 or http://127.0.0.1:7897.
    .DESCRIPTION
        Returns Scheme, Host, Port, Authority (host:port) and Url. The function
        accepts IPv6 literals in brackets, for example [::1]:7897.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [AllowEmptyString()]
        [string]$Value
    )

    $text = $Value.Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        throw 'Proxy endpoint is empty. Expected host:port or http://host:port (for example 127.0.0.1:7897).'
    }

    $scheme = 'http'
    $schemeMatch = [regex]::Match($text, '^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*)://(?<rest>.+)$')
    if ($schemeMatch.Success) {
        $scheme = $schemeMatch.Groups['scheme'].Value.ToLowerInvariant()
        $text = $schemeMatch.Groups['rest'].Value
    }

    $text = $text.TrimEnd('/')
    if ($text.Contains('@')) {
        throw 'Proxy credentials in the endpoint are not supported. Configure proxy authentication in the proxy client instead.'
    }
    if ($text.Contains('/')) {
        throw 'Proxy endpoint must not contain a path. Use host:port, not a URL with a path.'
    }

    $endpointMatch = [regex]::Match($text, '^(?<host>\[[^\]]+\]|[^:]+):(?<port>[0-9]{1,5})$')
    if (-not $endpointMatch.Success) {
        throw 'Invalid proxy endpoint. Expected host:port or http://host:port (for example 127.0.0.1:7897).'
    }

    $hostValue = $endpointMatch.Groups['host'].Value
    $portValue = [int]$endpointMatch.Groups['port'].Value
    if ($portValue -lt 1 -or $portValue -gt 65535) {
        throw 'Invalid proxy port. The port must be between 1 and 65535.'
    }

    $authority = $hostValue + ':' + $portValue
    $plainHost = $hostValue
    if ($plainHost.StartsWith('[') -and $plainHost.EndsWith(']')) {
        $plainHost = $plainHost.Substring(1, $plainHost.Length - 2)
    }

    return [pscustomobject]@{
        Scheme    = $scheme
        Host      = $plainHost
        Port      = $portValue
        Authority = $authority
        Url       = $scheme + '://' + $authority
        Display   = $authority
    }
}

function ConvertFrom-HostPort {
    <#
    .SYNOPSIS
        Splits an endpoint string into Host and Port without DNS resolution.
    .DESCRIPTION
        Supports host:port, [IPv6]:port and a bare host. Returns $null when the
        text cannot be parsed. This is a pure string operation; it never
        resolves names or connects to anything.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [AllowEmptyString()]
        [string]$Endpoint
    )

    $text = $Endpoint.Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $null
    }

    $match = [regex]::Match($text, '^\[(?<host>[^\]]+)\](?::(?<port>[0-9]{1,5}))?$')
    if ($match.Success) {
        $port = $null
        if ($match.Groups['port'].Success) {
            $port = [int]$match.Groups['port'].Value
            if ($port -lt 1 -or $port -gt 65535) { return $null }
        }
        return [pscustomobject]@{ Host = $match.Groups['host'].Value; Port = $port }
    }

    $match = [regex]::Match($text, '^(?<host>[^:\[\]\s]+):(?<port>[0-9]{1,5})$')
    if ($match.Success) {
        $port = [int]$match.Groups['port'].Value
        if ($port -lt 1 -or $port -gt 65535) { return $null }
        return [pscustomobject]@{ Host = $match.Groups['host'].Value; Port = $port }
    }

    if ($text -notmatch ':' -and $text -notmatch '\s') {
        return [pscustomobject]@{ Host = $text; Port = $null }
    }

    return $null
}

function Test-IsLocalAddress {
    <#
    .SYNOPSIS
        Tests whether an address is loopback, private, link-local, CGNAT or multicast.
    .DESCRIPTION
        Accepts a bare address or host:port. Used to separate "direct to the
        public Internet" traffic from local IPC and LAN traffic. IPv4-mapped
        IPv6 addresses are unwrapped before the check.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [AllowEmptyString()]
        [string]$Address
    )

    $hostText = $Address.Trim()
    $parsedEndpoint = ConvertFrom-HostPort -Endpoint $hostText
    if ($null -ne $parsedEndpoint) { $hostText = $parsedEndpoint.Host }

    if ($hostText.StartsWith('[') -and $hostText.EndsWith(']')) {
        $hostText = $hostText.Substring(1, $hostText.Length - 2)
    }
    $hostText = $hostText -replace '%.*$', ''

    $ip = $null
    if (-not [System.Net.IPAddress]::TryParse($hostText, [ref]$ip)) {
        return $false
    }

    if ($ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6 -and $ip.IsIPv4MappedToIPv6) {
        $ip = $ip.MapToIPv4()
    }

    if ($ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
        $b = $ip.GetAddressBytes()
        if ($b[0] -eq 127) { return $true }
        if ($b[0] -eq 10) { return $true }
        if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return $true }
        if ($b[0] -eq 192 -and $b[1] -eq 168) { return $true }
        if ($b[0] -eq 169 -and $b[1] -eq 254) { return $true }
        if ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127) { return $true }
        if ($b[0] -eq 0) { return $true }
        if ($b[0] -ge 224) { return $true }
        return $false
    }

    if ($ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
        if ($ip.Equals([System.Net.IPAddress]::IPv6Loopback)) { return $true }
        if ($ip.Equals([System.Net.IPAddress]::IPv6Any)) { return $true }
        $b = $ip.GetAddressBytes()
        if (($b[0] -band 0xFE) -eq 0xFC) { return $true }
        if ($b[0] -eq 0xFE -and ($b[1] -band 0xC0) -eq 0x80) { return $true }
        if ($b[0] -eq 0xFF) { return $true }
        return $false
    }

    return $false
}

function Get-ProxyEnvironment {
    <#
    .SYNOPSIS
        Reads proxy-related environment variables from the current process.
    .DESCRIPTION
        Windows environment variable names are case-insensitive, so only one
        entry per name is returned. PreferredHttpProxy is the first usable value
        from HTTPS_PROXY, HTTP_PROXY or ALL_PROXY.
    #>
    [CmdletBinding()]
    param()

    $names = @('HTTPS_PROXY', 'HTTP_PROXY', 'ALL_PROXY', 'NO_PROXY')
    $values = @{}
    foreach ($name in $names) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $values[$name] = $value.Trim()
        }
    }

    $preferred = ''
    foreach ($name in @('HTTPS_PROXY', 'HTTP_PROXY', 'ALL_PROXY')) {
        if ($values.ContainsKey($name)) { $preferred = $values[$name]; break }
    }

    return [pscustomobject]@{
        Values             = $values
        PreferredHttpProxy = $preferred
        HasAny             = ($values.Count -gt 0)
    }
}

function Test-TcpEndpoint {
    <#
    .SYNOPSIS
        Tests whether a TCP endpoint accepts a connection within a timeout.
    .DESCRIPTION
        Pure socket check; no HTTP request is sent. Returns $true or $false and
        never throws. Used to tell "nothing is listening" from "the proxy
        rejected the request".
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$HostName,

        [Parameter(Mandatory = $true)]
        [ValidateRange(1, 65535)]
        [int]$Port,

        [ValidateRange(50, 60000)]
        [int]$TimeoutMs = 1000
    )

    $target = $HostName.Trim()
    if ($target.StartsWith('[') -and $target.EndsWith(']')) {
        $target = $target.Substring(1, $target.Length - 2)
    }

    $client = [System.Net.Sockets.TcpClient]::new()
    try {
        $async = $client.BeginConnect($target, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs)) {
            return $false
        }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function ConvertFrom-WinInetProxyString {
    <#
    .SYNOPSIS
        Selects the HTTP or HTTPS proxy from a WinINET ProxyServer value.
    .DESCRIPTION
        WinINET stores a per-protocol proxy list such as
        "http=127.0.0.1:7890;https=127.0.0.1:7890;socks=127.0.0.1:7891".
        HTTPS is preferred over HTTP; values without scheme assignments are
        returned as plain host:port. Whitespace around entries is ignored.
        Returns an empty string when only unsupported schemes are present.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Value = ''
    )

    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }

    $httpsProxy = ''
    $httpProxy = ''
    $plainValue = ''
    $hasAssignment = $false

    foreach ($part in ($Value -split ';')) {
        $entry = $part.Trim()
        if ($entry.Length -eq 0) { continue }

        $match = [regex]::Match($entry, '^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*)=(?<target>.+)$')
        if ($match.Success) {
            $hasAssignment = $true
            $scheme = $match.Groups['scheme'].Value.ToLowerInvariant()
            $target = $match.Groups['target'].Value.Trim()
            if ($scheme -eq 'https' -and $httpsProxy.Length -eq 0) {
                $httpsProxy = $target
            } elseif ($scheme -eq 'http' -and $httpProxy.Length -eq 0) {
                $httpProxy = $target
            }
        } elseif (-not $hasAssignment -and $plainValue.Length -eq 0) {
            $plainValue = $entry
        }
    }

    if ($hasAssignment) {
        if ($httpsProxy.Length -gt 0) { return $httpsProxy }
        if ($httpProxy.Length -gt 0) { return $httpProxy }
        return ''
    }

    if ($plainValue.Length -gt 0 -and $plainValue -notmatch '=') { return $plainValue }
    return ''
}

function Get-SystemProxyInfo {
    <#
    .SYNOPSIS
        Reads the per-user Windows (WinINET) proxy settings.
    .DESCRIPTION
        Reads HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings.
        This is the setting shown by Settings > Network & Internet > Proxy.
        It is not the same as WinHTTP configuration; use "netsh winhttp show
        proxy" to inspect that separately. The function is read-only.
    #>
    [CmdletBinding()]
    param()

    $keyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $result = [pscustomobject]@{
        KeyPath         = $keyPath
        Enabled         = $false
        RawServer       = ''
        EffectiveProxy  = ''
        BypassList      = ''
        AutoConfigUrl   = ''
        Error           = ''
    }

    try {
        $item = Get-ItemProperty -Path $keyPath -ErrorAction Stop
        $result.Enabled = ([int]$item.ProxyEnable -eq 1)
        $result.RawServer = [string]$item.ProxyServer
        $result.BypassList = [string]$item.ProxyOverride
        $result.AutoConfigUrl = [string]$item.AutoConfigURL

        $raw = $result.RawServer
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $result.EffectiveProxy = ConvertFrom-WinInetProxyString -Value $raw
        }
    } catch {
        $result.Error = $_.Exception.Message
    }

    return $result
}

function Protect-ProxyValue {
    <#
    .SYNOPSIS
        Removes credential material from a proxy value before it is displayed.
    .DESCRIPTION
        Environment variables and configuration values can contain userinfo or
        query tokens. This helper returns a display-safe form: userinfo is
        replaced by ***, and query or fragment text is masked. Plain host:port
        values and URLs without sensitive parts are returned unchanged.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Value = ''
    )

    $text = ([string]$Value).Trim()
    if ([string]::IsNullOrWhiteSpace($text)) { return '' }

    $candidate = $text
    if ($candidate -notmatch '^[A-Za-z][A-Za-z0-9+.-]*://') {
        $candidate = 'http://' + $candidate
    }

    try {
        $uri = [uri]$candidate
    } catch {
        return '***'
    }
    if ([string]::IsNullOrWhiteSpace($uri.Host)) { return '***' }

    $hasSensitivePart = ($uri.UserInfo.Length -gt 0) -or
        ($uri.Query.Length -gt 0) -or
        ($uri.Fragment.Length -gt 0) -or
        ($uri.AbsolutePath.Length -gt 1 -and $uri.AbsolutePath -ne '/')
    if (-not $hasSensitivePart) { return $text }

    $hostPart = $uri.Host
    if ($hostPart.StartsWith('[') -and $hostPart.EndsWith(']')) {
        $hostPart = $hostPart.Substring(1, $hostPart.Length - 2)
    }
    $parsedAddress = $null
    if ([System.Net.IPAddress]::TryParse($hostPart, [ref]$parsedAddress)) {
        $hostPart = $parsedAddress.ToString()
    }
    if ($hostPart.Contains(':')) { $hostPart = '[' + $hostPart + ']' }
    $authority = $hostPart
    if (-not $uri.IsDefaultPort) { $authority = $authority + ':' + $uri.Port }

    $display = $uri.Scheme + '://' + $authority
    if ($uri.UserInfo.Length -gt 0) {
        $display = $uri.Scheme + '://***@' + $authority
    }
    if ($uri.AbsolutePath.Length -gt 1 -and $uri.AbsolutePath -ne '/') { $display += '/...' }
    if ($uri.Query.Length -gt 0) { $display += '?***' }
    if ($uri.Fragment.Length -gt 0) { $display += '#***' }
    return $display
}
