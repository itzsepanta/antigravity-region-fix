function ConvertTo-RuleDomain {
    <#
    .SYNOPSIS
        Normalises a domain or URL to a bare lowercase hostname.
    .DESCRIPTION
        Accepts a hostname, host:port, or a full URL and returns the host
        without a trailing dot. Returns an empty string for empty, malformed
        or clearly invalid input. Pure string parsing; no DNS lookup.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [string]$Value = ''
    )

    $text = ([string]$Value).Trim()
    if ($text.Length -eq 0) { return '' }

    if ($text -match '^[A-Za-z][A-Za-z0-9+.-]*://') {
        try {
            $uri = [uri]$text
        } catch {
            return ''
        }
        if (-not $uri.IsAbsoluteUri -or [string]::IsNullOrWhiteSpace($uri.Host)) { return '' }
        $text = [string]$uri.Host
    } else {
        $text = ($text -split '[/?#]', 2)[0]
        $portMatch = [regex]::Match($text, '^(?<host>\[[^\]]+\]|[^:]+):[0-9]{1,5}$')
        if ($portMatch.Success) { $text = $portMatch.Groups['host'].Value }
    }

    $text = $text.Trim().Trim('.').ToLowerInvariant()
    if ($text.Length -eq 0) { return '' }
    if ($text -match '[\s\x00-\x1F@/:]') { return '' }
    return $text
}

function Split-RuleFields {
    <#
    .SYNOPSIS
        Splits one YAML-lite rule line into comma-separated fields.
    .DESCRIPTION
        Double-quoted fields may contain commas, and a '#' preceded by
        whitespace outside quotes starts a trailing comment. Returns $null
        when quotes are unbalanced so callers can skip the malformed line.
    #>
    param(
        [AllowEmptyString()]
        [string]$Text = ''
    )

    $fields = New-Object System.Collections.ArrayList
    $current = [System.Text.StringBuilder]::new()
    $inQuotes = $false
    $escaped = $false
    $chars = ([string]$Text).ToCharArray()

    for ($i = 0; $i -lt $chars.Length; $i++) {
        $character = $chars[$i]
        if ($inQuotes) {
            if ($escaped) {
                [void]$current.Append($character)
                $escaped = $false
            } elseif ($character -eq '\') {
                $escaped = $true
            } elseif ($character -eq '"') {
                $inQuotes = $false
            } else {
                [void]$current.Append($character)
            }
            continue
        }

        if ($character -eq '"') {
            $inQuotes = $true
            continue
        }
        if ($character -eq '#' -and ($i -eq 0 -or [char]::IsWhiteSpace($chars[$i - 1]))) {
            break
        }
        if ($character -eq ',') {
            [void]$fields.Add($current.ToString().Trim())
            [void]$current.Clear()
            continue
        }
        [void]$current.Append($character)
    }

    if ($inQuotes) { return $null }
    [void]$fields.Add($current.ToString().Trim())
    return $fields.ToArray()
}

function Test-DomainRule {
    <#
    .SYNOPSIS
        Tests one Clash / mihomo rule against a domain.
    .DESCRIPTION
        Implements the offline-evaluable rule types: DOMAIN, DOMAIN-SUFFIX,
        HOST-SUFFIX, DOMAIN-KEYWORD, HOST-KEYWORD, DOMAIN-REGEX, HOST-REGEX,
        DOMAIN-WILDCARD and MATCH.

        Returns $true for a match, $false for a definite miss and $null for a
        rule type that cannot be evaluated offline (GEOIP, GEOSITE, RULE-SET,
        IP-CIDR, PROCESS-NAME and so on).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$RuleType,

        [AllowEmptyString()]
        [string]$Payload,

        [Parameter(Mandatory = $true)]
        [string]$Domain
    )

    $typeName = ($RuleType -replace '[-_\s]', '').ToUpperInvariant()
    $domainName = $Domain.Trim().TrimEnd('.').ToLowerInvariant()
    $payloadText = ([string]$Payload).Trim()
    $payloadLower = $payloadText.ToLowerInvariant()

    if ($typeName -eq 'MATCH') { return $true }

    if ($payloadText.Length -eq 0) { return $false }

    if ($typeName -eq 'DOMAIN') { return ($domainName -eq $payloadLower.TrimEnd('.')) }

    if ($typeName -eq 'DOMAINSUFFIX' -or $typeName -eq 'HOSTSUFFIX') {
        $suffix = $payloadLower.TrimStart('.').TrimEnd('.')
        if ($suffix.Length -eq 0) { return $false }
        return ($domainName -eq $suffix -or $domainName.EndsWith('.' + $suffix))
    }

    if ($typeName -eq 'DOMAINKEYWORD' -or $typeName -eq 'HOSTKEYWORD') {
        return $domainName.Contains($payloadLower)
    }

    if ($typeName -eq 'DOMAINREGEX' -or $typeName -eq 'HOSTREGEX') {
        try {
            return [regex]::IsMatch($domainName, $payloadText, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        } catch [System.ArgumentException] {
            return $false
        }
    }

    if ($typeName -eq 'DOMAINWILDCARD') {
        $pattern = [regex]::Escape($payloadLower).Replace('\*', '.*').Replace('\?', '.')
        return [regex]::IsMatch($domainName, '^' + $pattern + '$',
            [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    return $null
}

function ConvertFrom-RuleConfig {
    <#
    .SYNOPSIS
        Parses the rules section of a Clash / mihomo YAML configuration.
    .DESCRIPTION
        This is intentionally a small, dependency-free parser. It reads the
        plain YAML list form:

            rules:
              - DOMAIN-SUFFIX,example.com,PROXY
              - MATCH,DIRECT

        When a top-level "rules:" key is present, only that section is read.
        Otherwise every "- " line in the input is considered. Double-quoted
        fields may contain commas, and trailing comments introduced by "#"
        after whitespace are ignored. Inline YAML objects, anchors and aliases
        are not supported. Unsupported rules are still returned so callers can
        report which rule types could not be evaluated offline.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]]$Lines
    )

    $sourceLines = @($Lines)
    $candidateLines = $sourceLines

    $startIndex = -1
    for ($i = 0; $i -lt $sourceLines.Count; $i++) {
        if ([string]$sourceLines[$i] -match '^rules\s*:') {
            $startIndex = $i
            break
        }
    }

    if ($startIndex -ge 0) {
        $stopIndex = $sourceLines.Count
        for ($j = $startIndex + 1; $j -lt $sourceLines.Count; $j++) {
            if ([string]$sourceLines[$j] -match '^[A-Za-z0-9_.-]+\s*:') {
                $stopIndex = $j
                break
            }
        }
        if ($stopIndex -gt ($startIndex + 1)) {
            $candidateLines = $sourceLines[($startIndex + 1)..($stopIndex - 1)]
        } else {
            $candidateLines = @()
        }
    }

    $rules = New-Object System.Collections.ArrayList

    foreach ($rawLine in $candidateLines) {
        if ($null -eq $rawLine) { continue }
        $line = ([string]$rawLine).Trim()
        if ($line.Length -lt 3) { continue }
        if (-not $line.StartsWith('- ')) { continue }

        $body = $line.Substring(2).Trim()
        if ($body.Length -eq 0) { continue }
        if ($body.StartsWith('#')) { continue }
        if ($body.StartsWith('{')) { continue }

        $splitFields = Split-RuleFields -Text $body
        if ($null -eq $splitFields) { continue }
        $parts = @($splitFields)
        if ($parts.Count -lt 2) { continue }

        $ruleType = [string]$parts[0]
        if ([string]::IsNullOrWhiteSpace($ruleType)) { continue }

        if ($parts.Count -eq 2) {
            if ($ruleType -ine 'MATCH') { continue }
            $payload = ''
            $policy = [string]$parts[1]
        } else {
            $payload = [string]$parts[1]
            $policy = (@($parts[2..($parts.Count - 1)]) -join ',').Trim()
        }
        if ([string]::IsNullOrWhiteSpace($policy)) { continue }

        [void]$rules.Add([pscustomobject]@{
                Index   = $rules.Count + 1
                Type    = $ruleType
                Payload = $payload
                Policy  = $policy
            })
    }

    return $rules.ToArray()
}

function Get-RuleListFromFile {
    <#
    .SYNOPSIS
        Reads and parses a Clash / mihomo configuration file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Rule configuration file not found: $Path"
    }

    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction Stop)
    return ConvertFrom-RuleConfig -Lines $lines
}

function Get-RuleListFromApi {
    <#
    .SYNOPSIS
        Reads the running rule list from the proxy controller.
    .DESCRIPTION
        GET /rules returns the rules that the running core actually loaded,
        which is more trustworthy than a configuration file that may not have
        been applied.
    #>
    [CmdletBinding()]
    param(
        [string]$ClashApi,
        [string]$ClashSecret,
        [ValidateRange(1, 60)]
        [int]$TimeoutSeconds = 6
    )

    $data = Invoke-ClashApi -Path '/rules' -BaseUrl $ClashApi `
        -Secret $ClashSecret -TimeoutSeconds $TimeoutSeconds
    if ($null -eq $data -or $null -eq $data.rules) { return @() }

    $rules = New-Object System.Collections.ArrayList
    foreach ($rule in @($data.rules)) {
        [void]$rules.Add([pscustomobject]@{
                Index   = $rules.Count + 1
                Type    = [string]$rule.type
                Payload = [string]$rule.payload
                Policy  = [string]$rule.proxy
            })
    }
    return $rules.ToArray()
}

function Find-RuleMatch {
    <#
    .SYNOPSIS
        Finds the first rule that matches a domain.
    .DESCRIPTION
        Rules are evaluated from top to bottom and the first match wins, which
        mirrors the proxy core. Rule types that need live routing data are
        counted in SkippedTypes but do not stop the search.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$Rules,

        [Parameter(Mandatory = $true)]
        [string]$Domain
    )

    $skipped = @{}

    for ($i = 0; $i -lt $Rules.Count; $i++) {
        $rule = $Rules[$i]
        if ($null -eq $rule) { continue }

        $result = Test-DomainRule -RuleType ([string]$rule.Type) `
            -Payload ([string]$rule.Payload) -Domain $Domain
        if ($result -eq $true) {
            return [pscustomobject]@{
                Matched      = $true
                Index        = $i + 1
                Type         = [string]$rule.Type
                Payload      = [string]$rule.Payload
                Policy       = [string]$rule.Policy
                SkippedTypes = $skipped
            }
        }

        if ($null -eq $result) {
            $key = ([string]$rule.Type).ToUpperInvariant()
            if ($skipped.ContainsKey($key)) { $skipped[$key]++ } else { $skipped[$key] = 1 }
        }
    }

    return [pscustomobject]@{
        Matched      = $false
        Index        = 0
        Type         = ''
        Payload      = ''
        Policy       = ''
        SkippedTypes = $skipped
    }
}
