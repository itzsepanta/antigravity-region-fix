function Get-GoogleAiErrorKind {
    <#
    .SYNOPSIS
        Classifies a Google AI HTTP response for diagnostics.
    .DESCRIPTION
        Separates a region rejection from credential, authentication,
        permission and quota errors. RegionVerdict is deliberately
        conservative:

          accepted      - HTTP 200; this request was not rejected for location
          rejected      - the location check rejected the request
          not-evaluated - authentication or credentials failed before the
                          location decision, so the region is still unknown
          unknown       - anything else

        Parsing only; no network access.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [int]$StatusCode,

        [AllowEmptyString()]
        [string]$Body = ''
    )

    $googleStatus = ''
    $message = ''

    if (-not [string]::IsNullOrWhiteSpace($Body)) {
        try {
            $data = $Body | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $data.error) {
                $googleStatus = [string]$data.error.status
                $message = [string]$data.error.message
            }
        } catch {
            # A non-JSON body is allowed; the HTTP status still carries meaning.
        }
    }

    $kind = 'other'
    $verdict = 'unknown'

    if ($StatusCode -eq 200) {
        $kind = 'ok'
        $verdict = 'accepted'
    } elseif ($message -match '(?i)user location is not supported' -or $googleStatus -eq 'FAILED_PRECONDITION') {
        $kind = 'location'
        $verdict = 'rejected'
    } elseif ($message -match '(?i)api_key_invalid' -or $googleStatus -eq 'INVALID_ARGUMENT') {
        $kind = 'credentials'
        $verdict = 'not-evaluated'
    } elseif ($StatusCode -eq 401 -or $googleStatus -eq 'UNAUTHENTICATED') {
        $kind = 'auth'
        $verdict = 'not-evaluated'
    } elseif ($StatusCode -eq 403 -or $googleStatus -eq 'PERMISSION_DENIED') {
        $kind = 'permission'
        $verdict = 'not-evaluated'
    } elseif ($StatusCode -eq 429 -or $googleStatus -eq 'RESOURCE_EXHAUSTED') {
        $kind = 'quota'
        $verdict = 'not-evaluated'
    }

    return [pscustomobject]@{
        Kind         = $kind
        RegionVerdict = $verdict
        HttpStatus   = $StatusCode
        GoogleStatus = $googleStatus
        Message      = $message
    }
}
