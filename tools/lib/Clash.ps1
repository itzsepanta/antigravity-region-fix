function Resolve-ClashApiBase {
    <#
    .SYNOPSIS
        Resolves the HTTP external-controller base URL.
    .DESCRIPTION
        Order: explicit value, CLASH_API environment variable, then
        http://127.0.0.1:9090. A missing scheme is treated as http://.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$ClashApi
    )

    $value = $ClashApi
    if ([string]::IsNullOrWhiteSpace($value)) { $value = $env:CLASH_API }
    if ([string]::IsNullOrWhiteSpace($value)) { $value = 'http://127.0.0.1:9090' }

    $value = ([string]$value).Trim().TrimEnd('/')
    if ($value -notmatch '^[A-Za-z][A-Za-z0-9+.-]*://') { $value = 'http://' + $value }

    try {
        $parsed = [uri]$value
    } catch {
        throw 'Invalid proxy controller URL. Expected http://127.0.0.1:9090.'
    }
    if (-not $parsed.IsAbsoluteUri -or [string]::IsNullOrWhiteSpace($parsed.Host)) {
        throw 'Invalid proxy controller URL. Expected http://127.0.0.1:9090.'
    }
    if ($parsed.Scheme -ne 'http' -and $parsed.Scheme -ne 'https') {
        throw "Unsupported proxy controller scheme '$($parsed.Scheme)'. Use http:// or https://."
    }
    if (-not [string]::IsNullOrEmpty($parsed.UserInfo)) {
        throw 'Proxy controller URL must not contain credentials. Use CLASH_SECRET or -ClashSecret for the bearer secret.'
    }
    if (-not [string]::IsNullOrEmpty($parsed.Query) -or -not [string]::IsNullOrEmpty($parsed.Fragment)) {
        throw 'Proxy controller URL must not contain a query string or fragment.'
    }
    if ($parsed.AbsolutePath.Length -gt 1 -and $parsed.AbsolutePath -ne '/') {
        throw 'Proxy controller URL must not contain a path. Use http://127.0.0.1:9090.'
    }

    return $value
}

function Invoke-ClashApi {
    <#
    .SYNOPSIS
        Calls the Clash / mihomo HTTP external controller.
    .DESCRIPTION
        Supports only the HTTP external controller. Unix sockets and Windows
        named pipes are not supported by these scripts; enable an HTTP
        controller in the proxy client instead.

        The controller is always contacted directly (never through the proxy)
        to avoid routing loops. Responses are parsed as JSON; an empty response
        returns $null.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('GET', 'POST', 'PUT', 'DELETE')]
        [string]$Method = 'GET',

        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$BaseUrl,

        [string]$Secret,

        [AllowEmptyString()]
        [string]$Body,

        [ValidateRange(1, 60)]
        [int]$TimeoutSeconds = 6
    )

    $base = Resolve-ClashApiBase -ClashApi $BaseUrl
    if (-not $Path.StartsWith('/')) { $Path = '/' + $Path }
    $uri = $base + $Path

    if ([string]::IsNullOrWhiteSpace($Secret)) { $Secret = $env:CLASH_SECRET }

    $headers = @{}
    if (-not [string]::IsNullOrWhiteSpace($Secret)) {
        $headers['Authorization'] = 'Bearer ' + $Secret
    }

    $arguments = @{
        Uri            = $uri
        NoProxy        = $true
        Method         = $Method
        Headers        = $headers
        TimeoutSeconds = $TimeoutSeconds
    }
    if ($PSBoundParameters.ContainsKey('Body')) {
        $arguments['Body'] = $Body
        $arguments['ContentType'] = 'application/json'
    }

    $response = Invoke-HttpRequest @arguments

    if (-not [string]::IsNullOrWhiteSpace($response.Error)) {
        $message = 'Cannot reach the proxy controller at {0}. {1} Enable the HTTP external controller in your proxy client, then set CLASH_API and CLASH_SECRET (or pass -ClashApi and -ClashSecret).' -f $base, $response.Error
        throw $message.Trim()
    }
    if ([int]$response.StatusCode -eq 401 -or [int]$response.StatusCode -eq 403) {
        throw ("The proxy controller rejected the credentials (HTTP {0}). Check CLASH_SECRET." -f $response.StatusCode)
    }
    if ([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300) {
        $snippet = $response.Content
        if ([string]::IsNullOrWhiteSpace($snippet)) { $snippet = $response.StatusDescription }
        if ($snippet.Length -gt 300) { $snippet = $snippet.Substring(0, 300) + '...' }
        throw ("The proxy controller returned HTTP {0}: {1}" -f $response.StatusCode, $snippet)
    }

    if ([string]::IsNullOrWhiteSpace($response.Content)) { return $null }

    try {
        return $response.Content | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw 'The proxy controller returned content that is not valid JSON. Check the controller URL and secret.'
    }
}

function Get-ClashConnections {
    <#
    .SYNOPSIS
        Returns the active connections from the proxy controller.
    #>
    [CmdletBinding()]
    param(
        [string]$ClashApi,
        [string]$ClashSecret,
        [ValidateRange(1, 60)]
        [int]$TimeoutSeconds = 6
    )

    $data = Invoke-ClashApi -Path '/connections' -BaseUrl $ClashApi `
        -Secret $ClashSecret -TimeoutSeconds $TimeoutSeconds
    if ($null -eq $data -or $null -eq $data.connections) { return @() }
    return @($data.connections)
}

function Select-ConnectionRow {
    <#
    .SYNOPSIS
        Flattens controller connections into Host / Rule / Chain rows.
    .DESCRIPTION
        Deduplicates identical host+chain pairs and optionally filters by a
        case-insensitive host keyword. When metadata.host is absent (for
        example when the proxy core does not resolve names), destinationIP is
        used.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$Connections,

        [AllowEmptyString()]
        [string]$Keyword = ''
    )

    $seen = @{}
    $rows = New-Object System.Collections.ArrayList

    foreach ($connection in $Connections) {
        if ($null -eq $connection) { continue }

        $hostValue = ''
        $metadata = $connection.metadata
        if ($null -ne $metadata) {
            if (-not [string]::IsNullOrWhiteSpace([string]$metadata.host)) {
                $hostValue = [string]$metadata.host
            } elseif (-not [string]::IsNullOrWhiteSpace([string]$metadata.destinationIP)) {
                $hostValue = [string]$metadata.destinationIP
            }
        }
        if ([string]::IsNullOrWhiteSpace($hostValue)) { continue }

        if (-not [string]::IsNullOrWhiteSpace($Keyword)) {
            if ($hostValue.IndexOf($Keyword, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        }

        $ruleValue = ''
        if ($null -ne $connection.rule) { $ruleValue = [string]$connection.rule }

        $chainValue = ''
        if ($null -ne $connection.chains) {
            $chainValue = (@($connection.chains) -join ' > ')
        }

        $key = $hostValue + '|' + $chainValue
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true

        [void]$rows.Add([pscustomobject]@{
                Host  = $hostValue
                Rule  = $ruleValue
                Chain = $chainValue
            })
    }

    return $rows.ToArray()
}
