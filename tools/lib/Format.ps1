function Format-ProcessArgument {
    <#
    .SYNOPSIS
        Quotes one argument using the Windows CommandLineToArgvW rules.
    .DESCRIPTION
        Start-Process joins an argument array with spaces. Arguments that
        contain spaces or quotes therefore need explicit quoting. This helper
        applies the standard backslash/quote escaping rules so paths such as
        C:\Program Files\App\app.exe survive the round trip.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [AllowEmptyString()]
        [string]$Argument
    )

    if ($Argument.Length -eq 0) { return '""' }
    if ($Argument -notmatch '[\s"]') { return $Argument }

    $builder = [System.Text.StringBuilder]::new()
    [void]$builder.Append('"')

    $backslashes = 0
    foreach ($character in $Argument.ToCharArray()) {
        if ($character -eq [char]0x5C) {
            $backslashes++
            continue
        }

        if ($character -eq [char]0x22) {
            [void]$builder.Append(('\' * (($backslashes * 2) + 1)))
            [void]$builder.Append('"')
            $backslashes = 0
            continue
        }

        if ($backslashes -gt 0) {
            [void]$builder.Append(('\' * $backslashes))
            $backslashes = 0
        }
        [void]$builder.Append($character)
    }

    if ($backslashes -gt 0) {
        [void]$builder.Append(('\' * ($backslashes * 2)))
    }

    [void]$builder.Append('"')
    return $builder.ToString()
}
