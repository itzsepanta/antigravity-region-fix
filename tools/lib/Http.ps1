function Invoke-HttpRequest {
    <#
    .SYNOPSIS
        Performs one HTTP request with optional explicit proxy and timeout.
    .DESCRIPTION
        Uses System.Net.Http.HttpClient (available in Windows PowerShell 5.1 and
        PowerShell 7). Network failures are returned as an object with
        StatusCode 0 and an Error message instead of throwing. Non-2xx HTTP
        responses are returned normally so callers can classify them.

        Only HTTP proxies are supported. The request never modifies system
        settings and never retries.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Uri,

        [string]$ProxyUrl,

        [switch]$NoProxy,

        [ValidateRange(1, 300)]
        [int]$TimeoutSeconds = 10,

        [hashtable]$Headers,

        [ValidateSet('GET', 'POST', 'PUT', 'DELETE', 'HEAD')]
        [string]$Method = 'GET',

        [AllowEmptyString()]
        [string]$Body,

        [string]$ContentType = 'application/json'
    )

    $result = [pscustomobject]@{
        StatusCode        = 0
        StatusDescription = ''
        Headers           = @{}
        Content           = ''
        DurationMs        = 0
        Error             = ''
    }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $handler = $null
    $client = $null
    $request = $null
    $response = $null

    try {
        $requestUri = [uri]$Uri
    } catch {
        $result.Error = "Invalid request URI: $Uri"
        return $result
    }

    try {
        $handler = [System.Net.Http.HttpClientHandler]::new()
        $handler.AllowAutoRedirect = $true
        $handler.AutomaticDecompression =
            [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate

        if ($NoProxy) {
            $handler.UseProxy = $false
        } elseif (-not [string]::IsNullOrWhiteSpace($ProxyUrl)) {
            $endpoint = ConvertTo-ProxyEndpoint -Value $ProxyUrl
            if ($endpoint.Scheme -ne 'http') {
                throw ("Only HTTP proxy URLs are supported (for example http://127.0.0.1:7897), got scheme '{0}'." -f $endpoint.Scheme)
            }
            $handler.UseProxy = $true
            $handler.Proxy = [System.Net.WebProxy]::new($endpoint.Url)
        } else {
            $handler.UseProxy = $false
        }

        $client = [System.Net.Http.HttpClient]::new($handler)
        $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)

        $request = [System.Net.Http.HttpRequestMessage]::new(
            [System.Net.Http.HttpMethod]::new($Method), $requestUri)

        $content = $null
        if ($PSBoundParameters.ContainsKey('Body')) {
            $content = [System.Net.Http.StringContent]::new(
                $Body, [System.Text.Encoding]::UTF8, $ContentType)
            $request.Content = $content
        }

        if ($Headers) {
            foreach ($key in $Headers.Keys) {
                $headerName = [string]$key
                if ($headerName -ieq 'Content-Type') { continue }
                [void]$request.Headers.TryAddWithoutValidation($headerName, [string]$Headers[$key])
            }
        }

        $response = $client.SendAsync(
            $request,
            [System.Net.Http.HttpCompletionOption]::ResponseContentRead
        ).GetAwaiter().GetResult()

        $result.StatusCode = [int]$response.StatusCode
        $result.StatusDescription = [string]$response.ReasonPhrase

        foreach ($header in $response.Headers.GetEnumerator()) {
            $result.Headers[[string]$header.Key] = ($header.Value -join ', ')
        }
        foreach ($header in $response.Content.Headers.GetEnumerator()) {
            $result.Headers[[string]$header.Key] = ($header.Value -join ', ')
        }

        $result.Content = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    } catch {
        $exception = $_.Exception

        # .NET Framework reports an HttpClient timeout as a
        # TaskCanceledException. .NET 8 (PowerShell 7) wraps a TimeoutException
        # inside the TaskCanceledException, so inspect the whole chain instead
        # of only the innermost exception.
        $isTimeout = $false
        $current = $exception
        while ($null -ne $current) {
            if ($current -is [System.Threading.Tasks.TaskCanceledException] -or
                $current -is [System.OperationCanceledException] -or
                $current -is [System.TimeoutException]) {
                $isTimeout = $true
                break
            }
            $current = $current.InnerException
        }
        if (-not $isTimeout -and
            $exception.Message -match 'HttpClient\.Timeout|timed out') {
            $isTimeout = $true
        }

        if ($isTimeout) {
            $result.Error = "Request timed out after $TimeoutSeconds seconds."
        } else {
            $inner = $exception
            while ($null -ne $inner.InnerException) { $inner = $inner.InnerException }
            $message = $inner.Message
            if ([string]::IsNullOrWhiteSpace($message)) { $message = $exception.Message }
            $result.Error = $message
        }
    } finally {
        $stopwatch.Stop()
        $result.DurationMs = [int]$stopwatch.ElapsedMilliseconds
        if ($null -ne $response) { $response.Dispose() }
        if ($null -ne $request) { $request.Dispose() }
        if ($null -ne $client) { $client.Dispose() }
        if ($null -ne $handler) { $handler.Dispose() }
    }

    return $result
}

function Test-ProxyEndpoint {
    <#
    .SYNOPSIS
        Checks that the proxy is reachable by requesting a 204 endpoint.
    .DESCRIPTION
        Uses https://www.gstatic.com/generate_204 through the explicit proxy.
        Returns Ok, StatusCode, DurationMs and Error. A non-204 HTTP response
        means the TCP/TLS path worked but the proxy returned an unexpected
        result (for example a captive portal or a client block page).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProxyUrl,

        [ValidateRange(1, 60)]
        [int]$TimeoutSeconds = 8
    )

    $response = Invoke-HttpRequest `
        -Uri 'https://www.gstatic.com/generate_204' `
        -ProxyUrl $ProxyUrl `
        -TimeoutSeconds $TimeoutSeconds

    return [pscustomobject]@{
        Ok         = ([int]$response.StatusCode -eq 204)
        StatusCode = $response.StatusCode
        DurationMs = $response.DurationMs
        Error      = $response.Error
    }
}

function Get-ExitRegion {
    <#
    .SYNOPSIS
        Looks up the exit IP and third-party GeoIP data through the proxy.
    .DESCRIPTION
        Requests https://ipinfo.io/json through the explicit proxy. The country
        reported here is a third-party GeoIP opinion, not Google's own location
        decision.

        Returns Ok, Ip, Country, Region, City, Org, Loc, Timezone, StatusCode
        and Error.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProxyUrl,

        [ValidateRange(1, 60)]
        [int]$TimeoutSeconds = 10
    )

    $empty = {
        param($status, $errorText)
        return [pscustomobject]@{
            Ok         = $false
            Ip         = ''
            Country    = ''
            Region     = ''
            City       = ''
            Org        = ''
            Loc        = ''
            Timezone   = ''
            StatusCode = $status
            Error      = $errorText
        }
    }

    $response = Invoke-HttpRequest `
        -Uri 'https://ipinfo.io/json' `
        -ProxyUrl $ProxyUrl `
        -TimeoutSeconds $TimeoutSeconds

    if (-not [string]::IsNullOrWhiteSpace($response.Error)) {
        return (& $empty 0 $response.Error)
    }
    if ([int]$response.StatusCode -ne 200) {
        return (& $empty ([int]$response.StatusCode) ("HTTP " + $response.StatusCode + ' ' + $response.StatusDescription))
    }

    try {
        $data = $response.Content | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return (& $empty ([int]$response.StatusCode) 'The exit-region service returned content that is not valid JSON.')
    }

    return [pscustomobject]@{
        Ok         = $true
        Ip         = [string]$data.ip
        Country    = [string]$data.country
        Region     = [string]$data.region
        City       = [string]$data.city
        Org        = [string]$data.org
        Loc        = [string]$data.loc
        Timezone   = [string]$data.timezone
        StatusCode = [int]$response.StatusCode
        Error      = ''
    }
}
