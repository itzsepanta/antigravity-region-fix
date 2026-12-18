function Get-GoogleAiErrorKind {
    <#
    .SYNOPSIS
        Classifies a Google AI HTTP response for diagnostics.
    .DESCRIPTION
        Separates a region rejection from credential, authentication,
        permission, quota and invalid-request errors. RegionVerdict is
        deliberately conservative:

          accepted      - HTTP 200; this request was not rejected for location
          rejected      - the response explicitly says the location is not
                          supported
          not-evaluated - credentials, authentication, permission, quota or
                          request validation failed before the location
                          decision, so the region is still unknown
          unknown       - anything else, including FAILED_PRECONDITION without
                          a location message (never guessed as a region verdict)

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
    $isLocationMessage = ($message -match '(?i)location is not supported')
    $isCredentialMessage = ($message -match '(?i)api[_ ]?key[_ ]?(is )?(invalid|not valid|expired)')

    if ($StatusCode -eq 200) {
        $kind = 'ok'
        $verdict = 'accepted'
    } elseif ($isLocationMessage) {
        $kind = 'location'
        $verdict = 'rejected'
    } elseif ($isCredentialMessage) {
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
    } elseif ($googleStatus -eq 'INVALID_ARGUMENT') {
        $kind = 'request'
        $verdict = 'not-evaluated'
    } elseif ($googleStatus -eq 'FAILED_PRECONDITION') {
        $kind = 'precondition'
        $verdict = 'unknown'
    }

    return [pscustomobject]@{
        Kind         = $kind
        RegionVerdict = $verdict
        HttpStatus   = $StatusCode
        GoogleStatus = $googleStatus
        Message      = $message
    }
}
