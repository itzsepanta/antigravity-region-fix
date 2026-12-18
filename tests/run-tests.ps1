#Requires -Version 5.1
<#
.SYNOPSIS
    Self-contained test suite for the Windows port.

.DESCRIPTION
    Uses no Pester, no Python and no external network access. HTTP behaviour is
    tested against a small in-process TcpListener server. Tool scripts are run
    in child PowerShell processes so their exit codes can be verified.

    Exit code: 0 when every test passes, 1 otherwise.

.PARAMETER SkipIntegration
    Skip the in-process HTTP server tests.

.PARAMETER SkipToolSmoke
    Skip the child-process smoke tests of the scripts.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1

.EXAMPLE
    pwsh -NoProfile -File .\tests\run-tests.ps1 -SkipToolSmoke
#>

[CmdletBinding()]
param(
    [switch]$SkipIntegration,
    [switch]$SkipToolSmoke
)

$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$modulePath = Join-Path $root 'tools\AntigravityRegionFix.psm1'
$fixturePath = Join-Path $PSScriptRoot 'fixtures\rules-sample.yaml'

# Child scripts must run in the same PowerShell edition as the suite. The
# process path normally identifies that executable, but a PowerShell installed
# as a dotnet tool runs inside dotnet.exe, and PowerShell 7 on some systems is
# hosted by a launcher. Fall back to the well-known executable location and
# finally to PATH so that the smoke tests keep working in every installation.
$hostPath = (Get-Process -Id $PID).Path
if ($hostPath -notmatch '(?i)(pwsh|powershell)\.exe$') {
    if ($PSVersionTable.PSVersion.Major -ge 6) {
        $candidateName = 'pwsh.exe'
    } else {
        $candidateName = 'powershell.exe'
    }

    $candidate = Join-Path $PSHOME $candidateName
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
        $hostPath = $candidate
    } else {
        $command = Get-Command $candidateName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $command) {
            $hostPath = $command.Source
        }
    }
}

if ($hostPath -notmatch '(?i)(pwsh|powershell)\.exe$') {
    throw ("Could not locate a PowerShell executable for the child-process tests. Detected: {0}" -f $hostPath)
}

Import-Module $modulePath -Force

$script:Passed = 0
$script:Failed = 0
$script:Failures = New-Object System.Collections.ArrayList
$script:CurrentSection = ''

function Write-Section {
    param([string]$Title)
    $script:CurrentSection = $Title
    Write-Host ''
    Write-Host ("== {0} ==" -f $Title) -ForegroundColor Cyan
}

function Test-Case {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [Parameter(Mandatory = $true)]
        [scriptblock]$Body
    )

    try {
        & $Body
        $script:Passed++
        Write-Host ("  PASS  {0}" -f $Name) -ForegroundColor Green
    } catch {
        $script:Failed++
        $failure = ("{0} / {1}: {2}" -f $script:CurrentSection, $Name, $_.Exception.Message)
        [void]$script:Failures.Add($failure)
        Write-Host ("  FAIL  {0}" -f $Name) -ForegroundColor Red
        Write-Host ("        {0}" -f $_.Exception.Message) -ForegroundColor DarkRed

        # Emit a workflow command so the failure appears as a check annotation.
        # The test log itself is not always retrievable from every network.
        if ($env:GITHUB_ACTIONS -eq 'true') {
            $escaped = $failure.Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
            Write-Host ("::error title=Test failed::{0}" -f $escaped)
        }
    }
}

function Assert-True {
    param([bool]$Condition, [string]$Message = 'Expected the condition to be true.')
    if (-not $Condition) { throw $Message }
}

function Assert-False {
    param([bool]$Condition, [string]$Message = 'Expected the condition to be false.')
    if ($Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -ne $Actual) {
        throw ("Expected <{0}> but got <{1}>. {2}" -f $Expected, $Actual, $Message).Trim()
    }
}

function Assert-Null {
    param($Value, [string]$Message = 'Expected $null.')
    if ($null -ne $Value) { throw $Message }
}

function Assert-NotNull {
    param($Value, [string]$Message = 'Expected a value, got $null.')
    if ($null -eq $Value) { throw $Message }
}

function Assert-Match {
    param([string]$Text, [string]$Pattern, [string]$Message = '')
    if ($Text -notmatch $Pattern) {
        throw ("Text did not match '{0}'. {1}" -f $Pattern, $Message).Trim()
    }
}

function Assert-Throws {
    param([scriptblock]$Body, [string]$Pattern = '')
    $threw = $false
    $message = ''
    try {
        & $Body | Out-Null
    } catch {
        $threw = $true
        $message = $_.Exception.Message
    }
    if (-not $threw) { throw 'Expected the call to throw, but it returned normally.' }
    if (-not [string]::IsNullOrWhiteSpace($Pattern) -and $message -notmatch $Pattern) {
        throw ("Exception message '{0}' did not match '{1}'." -f $message, $Pattern)
    }
}

function New-TestDirectory {
    $name = 'arfix-tests-' + [Guid]::NewGuid().ToString('N')
    $path = Join-Path ([System.IO.Path]::GetTempPath()) $name
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

function Invoke-ChildScript {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,
        [string[]]$ScriptArguments = @()
    )

    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + $ScriptArguments
    $output = & $hostPath @arguments 2>&1 | Out-String
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = $output
    }
}

# ---------------------------------------------------------------------------
# Local HTTP server used by the integration tests. Written in C# so that it
# runs on a background thread without extra PowerShell runspaces.
# ---------------------------------------------------------------------------
if (-not ('ArfixTestHttpServer' -as [type])) {
    $serverSource = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public sealed class ArfixTestHttpServer : IDisposable
{
    private readonly TcpListener listener;
    private readonly Thread acceptThread;
    private volatile bool running = true;

    public int Port { get; private set; }
    public string LastPath { get; private set; }
    public string LastApiKey { get; private set; }
    public string LastProxyTarget { get; private set; }

    public ArfixTestHttpServer()
    {
        listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        acceptThread = new Thread(AcceptLoop);
        acceptThread.IsBackground = true;
        acceptThread.Start();
    }

    private void AcceptLoop()
    {
        while (running)
        {
            TcpClient client = null;
            try { client = listener.AcceptTcpClient(); }
            catch { if (!running) { return; } continue; }

            ThreadPool.QueueUserWorkItem(delegate(object state) { Handle((TcpClient)state); }, client);
        }
    }

    private void Handle(TcpClient client)
    {
        try
        {
            using (client)
            using (NetworkStream stream = client.GetStream())
            {
                client.ReceiveTimeout = 5000;
                string requestLine = ReadLine(stream);
                if (requestLine == null) { return; }

                Dictionary<string, string> headers =
                    new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                string line;
                while ((line = ReadLine(stream)) != null && line.Length > 0)
                {
                    int index = line.IndexOf(':');
                    if (index > 0) { headers[line.Substring(0, index).Trim()] = line.Substring(index + 1).Trim(); }
                }

                string[] parts = requestLine.Split(' ');
                string target = parts.Length > 1 ? parts[1] : "/";
                LastPath = target;

                string contentLengthValue = null;
                int contentLength = 0;
                if (headers.TryGetValue("Content-Length", out contentLengthValue))
                {
                    int.TryParse(contentLengthValue, out contentLength);
                }
                for (int index = 0; index < contentLength; index++)
                {
                    if (stream.ReadByte() < 0) { break; }
                }

                string apiKey = null;
                headers.TryGetValue("x-goog-api-key", out apiKey);
                LastApiKey = apiKey;
                LastProxyTarget = target.StartsWith("http://") ? target : null;

                if (target.EndsWith("/slow")) { Thread.Sleep(3000); }

                int status = 200;
                string reason = "OK";
                string body = "{\"ok\":true}";

                if (target.EndsWith("/missing"))
                {
                    status = 404; reason = "Not Found"; body = "{\"error\":\"missing\"}";
                }
                else if (target.EndsWith("/location"))
                {
                    status = 400; reason = "Bad Request";
                    body = "{\"error\":{\"code\":400,\"message\":\"User location is not supported for the API use.\",\"status\":\"FAILED_PRECONDITION\"}}";
                }
                else if (target.EndsWith("/key-check"))
                {
                    body = "{\"key\":\"" + (apiKey == null ? "" : apiKey) + "\"}";
                }
                else if (target.StartsWith("http://"))
                {
                    body = "{\"proxied\":\"" + target.Replace("\"", "'") + "\"}";
                }

                byte[] payload = Encoding.UTF8.GetBytes(body);
                string head = "HTTP/1.1 " + status + " " + reason + "\r\n" +
                    "Content-Type: application/json\r\n" +
                    "Content-Length: " + payload.Length + "\r\n" +
                    "Connection: close\r\n\r\n";
                byte[] headBytes = Encoding.ASCII.GetBytes(head);
                stream.Write(headBytes, 0, headBytes.Length);
                stream.Write(payload, 0, payload.Length);
                stream.Flush();
            }
        }
        catch { }
    }

    private static string ReadLine(Stream stream)
    {
        StringBuilder builder = new StringBuilder();
        int value;
        while ((value = stream.ReadByte()) >= 0)
        {
            if (value == '\n') { break; }
            if (value != '\r') { builder.Append((char)value); }
        }
        if (value < 0 && builder.Length == 0) { return null; }
        return builder.ToString();
    }

    public void Dispose()
    {
        running = false;
        try { listener.Stop(); } catch { }
    }
}
'@
    Add-Type -TypeDefinition $serverSource -Language CSharp
}

$tempRoot = New-TestDirectory
$testServer = $null

try {
    # -----------------------------------------------------------------------
    Write-Section 'Script parsing'
    # -----------------------------------------------------------------------

    Test-Case 'Every .ps1 and .psm1 file parses without errors' {
        $files = @(Get-ChildItem -Path $root -Recurse -File -Include '*.ps1', '*.psm1')
        Assert-True ($files.Count -ge 15) ("Expected at least 15 script files, found {0}." -f $files.Count)
        foreach ($file in $files) {
            $tokens = $null
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            if ($errors.Count -gt 0) {
                $first = $errors[0]
                throw ("{0}:{1}: {2}" -f $file.Name, $first.Extent.StartLineNumber, $first.Message)
            }
        }
    }

    Test-Case 'Module exports the documented functions' {
        $expected = @(
            'ConvertTo-ProxyEndpoint', 'ConvertFrom-HostPort', 'Test-IsLocalAddress',
            'Test-TcpEndpoint', 'Get-ProxyEnvironment', 'Get-SystemProxyInfo',
            'Invoke-HttpRequest', 'Test-ProxyEndpoint', 'Get-ExitRegion',
            'Resolve-ClashApiBase', 'Invoke-ClashApi', 'Get-ClashConnections',
            'Select-ConnectionRow', 'Test-DomainRule', 'ConvertFrom-RuleConfig',
            'Get-RuleListFromFile', 'Get-RuleListFromApi', 'Find-RuleMatch',
            'Get-NetmonSummary', 'Get-GoogleAiErrorKind', 'Get-ProcessName',
            'Format-ProcessArgument'
        )
        $actual = @(Get-Command -Module AntigravityRegionFix | Select-Object -ExpandProperty Name)
        foreach ($name in $expected) {
            Assert-True ($actual -contains $name) ("Function '{0}' is not exported." -f $name)
        }
    }

    # -----------------------------------------------------------------------
    Write-Section 'Proxy endpoint parsing'
    # -----------------------------------------------------------------------

    Test-Case 'host:port is normalised to http' {
        $endpoint = ConvertTo-ProxyEndpoint '127.0.0.1:7897'
        Assert-Equal 'http' $endpoint.Scheme
        Assert-Equal '127.0.0.1' $endpoint.Host
        Assert-Equal 7897 $endpoint.Port
        Assert-Equal 'http://127.0.0.1:7897' $endpoint.Url
    }

    Test-Case 'URL form and trailing slash are accepted' {
        $endpoint = ConvertTo-ProxyEndpoint 'http://localhost:7890/'
        Assert-Equal 'localhost' $endpoint.Host
        Assert-Equal 7890 $endpoint.Port
    }

    Test-Case 'IPv6 literal keeps brackets in the authority' {
        $endpoint = ConvertTo-ProxyEndpoint '[::1]:7897'
        Assert-Equal '::1' $endpoint.Host
        Assert-Equal '[::1]:7897' $endpoint.Authority
        Assert-Equal 'http://[::1]:7897' $endpoint.Url
    }

    Test-Case 'Non-HTTP schemes are reported by the parser and rejected by the HTTP client' {
        $endpoint = ConvertTo-ProxyEndpoint 'socks5://127.0.0.1:7897'
        Assert-Equal 'socks5' $endpoint.Scheme
        $response = Invoke-HttpRequest -Uri 'http://127.0.0.1:1' -ProxyUrl 'socks5://127.0.0.1:7897' -TimeoutSeconds 1
        Assert-Match $response.Error 'Only HTTP proxy URLs are supported'
    }

    Test-Case 'Invalid endpoints are rejected with a clear message' {
        Assert-Throws { ConvertTo-ProxyEndpoint '127.0.0.1' } 'Invalid proxy endpoint'
        Assert-Throws { ConvertTo-ProxyEndpoint '127.0.0.1:0' } 'port must be between'
        Assert-Throws { ConvertTo-ProxyEndpoint '127.0.0.1:70000' } 'Invalid proxy endpoint|port must be between'
        Assert-Throws { ConvertTo-ProxyEndpoint 'http://127.0.0.1:7897/path' } 'must not contain a path'
        Assert-Throws { ConvertTo-ProxyEndpoint 'http://user:pass@127.0.0.1:7897' } 'credentials'
        Assert-Throws { ConvertTo-ProxyEndpoint '' } 'empty'
    }

    Test-Case 'Proxy environment variables are read case-insensitively' {
        $saved = @{}
        foreach ($name in @('HTTPS_PROXY', 'HTTP_PROXY', 'ALL_PROXY', 'NO_PROXY')) {
            $saved[$name] = [Environment]::GetEnvironmentVariable($name)
            [Environment]::SetEnvironmentVariable($name, $null)
        }
        try {
            [Environment]::SetEnvironmentVariable('HTTPS_PROXY', 'http://127.0.0.1:7898')
            [Environment]::SetEnvironmentVariable('NO_PROXY', 'localhost')
            $environment = Get-ProxyEnvironment
            Assert-True $environment.HasAny
            Assert-Equal 'http://127.0.0.1:7898' $environment.PreferredHttpProxy
            Assert-Equal 'http://127.0.0.1:7898' $environment.Values['HTTPS_PROXY']
            Assert-Equal 'localhost' $environment.Values['NO_PROXY']
        } finally {
            foreach ($name in $saved.Keys) {
                [Environment]::SetEnvironmentVariable($name, $saved[$name])
            }
        }
    }

    Test-Case 'Per-user system proxy information can be read' {
        $info = Get-SystemProxyInfo
        Assert-NotNull $info
        Assert-True ($info.KeyPath -like 'HKCU:\*Internet Settings')
        Assert-True ($info.Enabled -is [bool])
    }

    # -----------------------------------------------------------------------
    Write-Section 'Address classification'
    # -----------------------------------------------------------------------

    Test-Case 'Loopback, private, link-local and CGNAT addresses are local' {
        foreach ($address in @(
                '127.0.0.1', '127.1.2.3', '10.1.2.3', '172.16.0.1', '172.31.255.255',
                '192.168.1.1', '169.254.10.20', '100.64.0.1', '0.0.0.0',
                '::1', 'fe80::1', 'fd00::1', '::ffff:127.0.0.1', '224.0.0.1')) {
            Assert-True (Test-IsLocalAddress -Address $address) ("{0} should be local." -f $address)
        }
    }

    Test-Case 'Public addresses are not local' {
        foreach ($address in @('8.8.8.8', '142.250.1.1', '172.32.0.1', '192.169.0.1', '2001:4860:4860::8888')) {
            Assert-False (Test-IsLocalAddress -Address $address) ("{0} should not be local." -f $address)
        }
    }

    Test-Case 'Host names and host:port input are handled' {
        Assert-False (Test-IsLocalAddress -Address 'example.com')
        Assert-True (Test-IsLocalAddress -Address '127.0.0.1:443')
        Assert-True (Test-IsLocalAddress -Address '[::1]:443')
    }

    # -----------------------------------------------------------------------
    Write-Section 'Rule parsing and matching'
    # -----------------------------------------------------------------------

    Test-Case 'The rules section is parsed and stops at the next top-level key' {
        $rules = ConvertFrom-RuleConfig -Lines @(
            'proxies:',
            '  - name: ignored',
            'rules:',
            '  - DOMAIN-SUFFIX,example.com,PROXY',
            '  - MATCH,DIRECT',
            'rule-providers:',
            '  - DOMAIN,ignored.example,REJECT'
        )
        Assert-Equal 2 $rules.Count
        Assert-Equal 'DOMAIN-SUFFIX' $rules[0].Type
        Assert-Equal 'example.com' $rules[0].Payload
        Assert-Equal 'PROXY' $rules[0].Policy
        Assert-Equal 'MATCH' $rules[1].Type
        Assert-Equal '' $rules[1].Payload
    }

    Test-Case 'A file without a rules key falls back to every list item' {
        $rules = ConvertFrom-RuleConfig -Lines @(
            '# comment',
            '  - DOMAIN,a.example,PROXY',
            '  - MATCH,DIRECT'
        )
        Assert-Equal 2 $rules.Count
    }

    Test-Case 'Comma-containing policies and comments are handled' {
        $rules = @(ConvertFrom-RuleConfig -Lines @(
            'rules:',
            '  - DOMAIN,x.example,GROUP,extra',
            '  - # not a rule',
            '  - {name: inline-object}'
        ))
        Assert-Equal 1 $rules.Count
        Assert-Equal 'GROUP,extra' $rules[0].Policy
    }

    Test-Case 'Supported rule types match correctly' {
        Assert-True (Test-DomainRule -RuleType 'DOMAIN' -Payload 'a.example.com' -Domain 'A.Example.com.')
        Assert-False (Test-DomainRule -RuleType 'DOMAIN' -Payload 'a.example.com' -Domain 'b.a.example.com')
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-SUFFIX' -Payload 'example.com' -Domain 'example.com')
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-SUFFIX' -Payload 'example.com' -Domain 'x.example.com')
        Assert-False (Test-DomainRule -RuleType 'DOMAIN-SUFFIX' -Payload 'example.com' -Domain 'notexample.com')
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-KEYWORD' -Payload 'cloudcode-pa' -Domain 'daily-cloudcode-pa.googleapis.com')
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-REGEX' -Payload '^regex[0-9]+\.example\.net$' -Domain 'regex12.example.net')
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-WILDCARD' -Payload '*.wild.example.com' -Domain 'a.wild.example.com')
        Assert-True (Test-DomainRule -RuleType 'MATCH' -Payload '' -Domain 'anything.example')
    }

    Test-Case 'Unsupported and invalid rules are reported, not guessed' {
        Assert-Null (Test-DomainRule -RuleType 'GEOIP' -Payload 'CN' -Domain 'example.com')
        Assert-Null (Test-DomainRule -RuleType 'RULE-SET' -Payload 'ads' -Domain 'example.com')
        Assert-False (Test-DomainRule -RuleType 'DOMAIN-REGEX' -Payload '(' -Domain 'example.com')
        Assert-False (Test-DomainRule -RuleType 'DOMAIN' -Payload '' -Domain 'example.com')
    }

    Test-Case 'The first matching rule wins and skipped types are counted' {
        $rules = ConvertFrom-RuleConfig -Lines @(
            'rules:',
            '  - GEOIP,CN,DIRECT',
            '  - DOMAIN-SUFFIX,googleapis.com,PROXY',
            '  - DOMAIN-KEYWORD,cloudcode-pa,AI-ONLY',
            '  - MATCH,DIRECT'
        )
        $match = Find-RuleMatch -Rules $rules -Domain 'daily-cloudcode-pa.googleapis.com'
        Assert-True $match.Matched
        Assert-Equal 2 $match.Index
        Assert-Equal 'DOMAIN-SUFFIX' $match.Type
        Assert-Equal 1 $match.SkippedTypes['GEOIP']
    }

    Test-Case 'No match returns a negative result with skipped types' {
        $rules = ConvertFrom-RuleConfig -Lines @('rules:', '  - GEOIP,CN,DIRECT')
        $match = Find-RuleMatch -Rules $rules -Domain 'example.com'
        Assert-False $match.Matched
        Assert-Equal 0 $match.Index
        Assert-Equal 1 $match.SkippedTypes['GEOIP']
    }

    Test-Case 'Rule files load from a path with spaces, brackets and non-ASCII characters' {
        $nonAscii = [string]([char]0x6D4B) + [string]([char]0x8BD5)
        $directory = Join-Path $tempRoot ('rules [test] ' + $nonAscii)
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        $copyPath = Join-Path $directory 'config sample.yaml'
        Copy-Item -LiteralPath $fixturePath -Destination $copyPath

        $rules = Get-RuleListFromFile -Path $copyPath
        Assert-True ($rules.Count -ge 6) ("Expected at least 6 rules, got {0}." -f $rules.Count)

        $match = Find-RuleMatch -Rules $rules -Domain 'daily-cloudcode-pa.googleapis.com'
        Assert-True $match.Matched
        Assert-Equal 'DOMAIN-KEYWORD' $match.Type
    }

    Test-Case 'Controller base URLs are resolved in the documented order' {
        $saved = $env:CLASH_API
        try {
            $env:CLASH_API = $null
            Assert-Equal 'http://127.0.0.1:9090' (Resolve-ClashApiBase)
            $env:CLASH_API = '127.0.0.1:9091'
            Assert-Equal 'http://127.0.0.1:9091' (Resolve-ClashApiBase)
            Assert-Equal 'http://localhost:9092' (Resolve-ClashApiBase -ClashApi 'http://localhost:9092/')
            Assert-Throws { Resolve-ClashApiBase -ClashApi 'ftp://127.0.0.1:9090' } 'Unsupported proxy controller scheme'
        } finally {
            $env:CLASH_API = $saved
        }
    }

    Test-Case 'Connection rows are flattened, filtered and deduplicated' {
        $connections = @(
            [pscustomobject]@{ metadata = [pscustomobject]@{ host = 'a.googleapis.com' }; rule = 'RuleA'; chains = @('AI-ONLY', 'node-1') },
            [pscustomobject]@{ metadata = [pscustomobject]@{ host = 'a.googleapis.com' }; rule = 'RuleA'; chains = @('AI-ONLY', 'node-1') },
            [pscustomobject]@{ metadata = [pscustomobject]@{ host = 'b.example.com' }; rule = 'RuleB'; chains = @('DIRECT') },
            [pscustomobject]@{ metadata = [pscustomobject]@{ destinationIP = '1.2.3.4' }; rule = 'RuleC'; chains = @('PROXY') },
            [pscustomobject]@{ metadata = $null; rule = 'RuleD'; chains = @('PROXY') }
        )
        $rows = @(Select-ConnectionRow -Connections $connections)
        Assert-Equal 3 $rows.Count
        $filtered = @(Select-ConnectionRow -Connections $connections -Keyword 'GOOGLEAPIS')
        Assert-Equal 1 $filtered.Count
        Assert-Equal 'AI-ONLY > node-1' $filtered[0].Chain
    }

    # -----------------------------------------------------------------------
    Write-Section 'Connection log aggregation'
    # -----------------------------------------------------------------------

    Test-Case 'Proxied, direct, local and malformed samples are classified' {
        $logPath = Join-Path $tempRoot 'netmon sample.log'
        $lines = @(
            '10:00:00|100|Antigravity.exe|127.0.0.1:7897',
            '10:00:00|100|Antigravity.exe|127.0.0.1:7897',
            '10:00:00|100|Antigravity.exe|142.250.1.1:443',
            '10:00:00|200|helper.exe|192.168.1.10:443',
            '10:00:00|100|Antigravity.exe|8.8.8.8:53',
            '10:00:01|300|language_server.exe|127.0.0.1:7897',
            'malformed line'
        )
        [System.IO.File]::WriteAllLines($logPath, $lines, (New-Object System.Text.UTF8Encoding($false)))

        $summary = Get-NetmonSummary -LogPath $logPath -Proxy '127.0.0.1:7897' -Filter 'Antigravity'
        Assert-Equal 7 $summary.Lines
        Assert-Equal 4 $summary.Considered
        Assert-Equal 1 $summary.Skipped
        Assert-Equal 1 $summary.Proxied.Count
        Assert-Equal 2 $summary.Proxied[0].Samples
        Assert-Equal 2 $summary.Direct.Count

        $serverOnly = Get-NetmonSummary -LogPath $logPath -Proxy '127.0.0.1:7897' -Filter 'language_server'
        Assert-Equal 1 $serverOnly.Proxied.Count
        Assert-Equal 0 $serverOnly.Direct.Count
    }

    Test-Case 'A missing log file is reported clearly' {
        Assert-Throws { Get-NetmonSummary -LogPath (Join-Path $tempRoot 'missing.log') } 'not found'
    }

    # -----------------------------------------------------------------------
    Write-Section 'Google AI error classification'
    # -----------------------------------------------------------------------

    Test-Case 'HTTP 200 means not location-rejected' {
        $result = Get-GoogleAiErrorKind -StatusCode 200 -Body '{"models":[]}'
        Assert-Equal 'ok' $result.Kind
        Assert-Equal 'accepted' $result.RegionVerdict
    }

    Test-Case 'FAILED_PRECONDITION location error is a region rejection' {
        $body = '{"error":{"code":400,"message":"User location is not supported for the API use.","status":"FAILED_PRECONDITION"}}'
        $result = Get-GoogleAiErrorKind -StatusCode 400 -Body $body
        Assert-Equal 'location' $result.Kind
        Assert-Equal 'rejected' $result.RegionVerdict
    }

    Test-Case 'Credential errors leave the region not evaluated' {
        $body = '{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}'
        $result = Get-GoogleAiErrorKind -StatusCode 400 -Body $body
        Assert-Equal 'credentials' $result.Kind
        Assert-Equal 'not-evaluated' $result.RegionVerdict
    }

    Test-Case '401, 403 and 429 are not region verdicts' {
        $auth = Get-GoogleAiErrorKind -StatusCode 401 -Body ''
        Assert-Equal 'auth' $auth.Kind
        Assert-Equal 'not-evaluated' $auth.RegionVerdict

        $permission = Get-GoogleAiErrorKind -StatusCode 403 -Body '{"error":{"status":"PERMISSION_DENIED"}}'
        Assert-Equal 'permission' $permission.Kind

        $quota = Get-GoogleAiErrorKind -StatusCode 429 -Body ''
        Assert-Equal 'quota' $quota.Kind
    }

    Test-Case 'Unknown responses are not guessed' {
        $result = Get-GoogleAiErrorKind -StatusCode 500 -Body 'not-json'
        Assert-Equal 'other' $result.Kind
        Assert-Equal 'unknown' $result.RegionVerdict
    }

    # -----------------------------------------------------------------------
    Write-Section 'Windows argument quoting'
    # -----------------------------------------------------------------------

    Test-Case 'Arguments are quoted using CommandLineToArgvW rules' {
        Assert-Equal 'simple' (Format-ProcessArgument 'simple')
        Assert-Equal '"C:\Program Files\App\app.exe"' (Format-ProcessArgument 'C:\Program Files\App\app.exe')
        Assert-Equal '""' (Format-ProcessArgument '')
        Assert-Equal '"say \"hi\""' (Format-ProcessArgument 'say "hi"')
        Assert-Equal '"C:\trailing space\\"' (Format-ProcessArgument 'C:\trailing space\')
    }

    # -----------------------------------------------------------------------
    if (-not $SkipIntegration) {
        Write-Section 'HTTP integration (local server)'

        $testServer = New-Object ArfixTestHttpServer
        $baseUri = 'http://127.0.0.1:' + $testServer.Port

        Test-Case 'A direct 200 response is read completely' {
            $response = Invoke-HttpRequest -Uri ($baseUri + '/ok') -NoProxy -TimeoutSeconds 5
            Assert-Equal '' $response.Error
            Assert-Equal 200 $response.StatusCode
            Assert-Match $response.Content '"ok"\s*:\s*true'
        }

        Test-Case 'A 404 is returned as data, not as an exception' {
            $response = Invoke-HttpRequest -Uri ($baseUri + '/missing') -NoProxy -TimeoutSeconds 5
            Assert-Equal '' $response.Error
            Assert-Equal 404 $response.StatusCode
        }

        Test-Case 'Request headers reach the server' {
            $response = Invoke-HttpRequest -Uri ($baseUri + '/key-check') -NoProxy `
                -Headers @{ 'x-goog-api-key' = 'test-key-123' } -TimeoutSeconds 5
            Assert-Equal 200 $response.StatusCode
            Assert-Equal 'test-key-123' $testServer.LastApiKey
            Assert-Match $response.Content 'test-key-123'
        }

        Test-Case 'POST requests with a JSON body complete' {
            $response = Invoke-HttpRequest -Uri ($baseUri + '/ok') -NoProxy -Method POST `
                -Body '{"name":"node-1"}' -TimeoutSeconds 5
            Assert-Equal 200 $response.StatusCode
        }

        Test-Case 'An HTTP proxy receives the absolute request target' {
            $proxyUrl = 'http://127.0.0.1:' + $testServer.Port
            $response = Invoke-HttpRequest -Uri 'http://example.invalid/hello?x=1' -ProxyUrl $proxyUrl -TimeoutSeconds 5
            Assert-Equal '' $response.Error
            Assert-Equal 200 $response.StatusCode
            Assert-Match $testServer.LastProxyTarget '^http://example\.invalid/hello'
            Assert-Match $response.Content 'example\.invalid'
        }

        Test-Case 'A timeout is reported as a timeout' {
            $response = Invoke-HttpRequest -Uri ($baseUri + '/slow') -NoProxy -TimeoutSeconds 1
            Assert-Equal 0 $response.StatusCode
            Assert-Match $response.Error 'timed out'
        }

        Test-Case 'A closed port is reported as an error, not a crash' {
            $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
            $listener.Start()
            $closedPort = $listener.LocalEndpoint.Port
            $listener.Stop()

            $response = Invoke-HttpRequest -Uri ('http://127.0.0.1:' + $closedPort + '/') -NoProxy -TimeoutSeconds 2
            Assert-Equal 0 $response.StatusCode
            Assert-True (-not [string]::IsNullOrWhiteSpace($response.Error))

            Assert-False (Test-TcpEndpoint -HostName '127.0.0.1' -Port $closedPort -TimeoutMs 300)
        }

        Test-Case 'Test-TcpEndpoint detects the listening test server' {
            Assert-True (Test-TcpEndpoint -HostName '127.0.0.1' -Port $testServer.Port -TimeoutMs 1000)
        }
    }

    # -----------------------------------------------------------------------
    if (-not $SkipToolSmoke) {
        Write-Section 'Tool smoke tests (child processes)'

        Test-Case 'Setup.ps1 -SkipNetwork succeeds' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'Setup.ps1') -ScriptArguments @('-SkipNetwork')
            Assert-Equal 0 $result.ExitCode ("Setup exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'Environment check passed|required checks passed'
        }

        Test-Case 'doctor.ps1 works offline with a config file' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\doctor.ps1') `
                -ScriptArguments @('-SkipNetwork', '-SkipWinHttp', '-ConfigPath', $fixturePath)
            Assert-Equal 0 $result.ExitCode ("doctor exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'daily-cloudcode-pa\.googleapis\.com'
        }

        Test-Case 'rule-match.ps1 reports a matching rule' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\rule-match.ps1') `
                -ScriptArguments @('daily-cloudcode-pa.googleapis.com', '-ConfigPath', $fixturePath)
            Assert-Equal 0 $result.ExitCode ("rule-match exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'DOMAIN-KEYWORD,cloudcode-pa'
        }

        Test-Case 'proxy-chains.ps1 fails cleanly when the controller is unreachable' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\proxy-chains.ps1') `
                -ScriptArguments @('-ClashApi', 'http://127.0.0.1:9', '-TimeoutSeconds', '1')
            Assert-Equal 1 $result.ExitCode ("proxy-chains exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'Cannot reach the proxy controller'
        }

        Test-Case 'launch-with-proxy.ps1 rejects a missing executable' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\launch-with-proxy.ps1') `
                -ScriptArguments @('-Executable', 'arfix-definitely-missing-app-xyz')
            Assert-Equal 2 $result.ExitCode ("launcher exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'Executable not found'
        }

        Test-Case 'netmon.ps1 samples for two seconds and writes a log' {
            $logPath = Join-Path $tempRoot 'netmon-smoke.log'
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\netmon.ps1') `
                -ScriptArguments @('-DurationSeconds', '2', '-OutputFile', $logPath)
            Assert-Equal 0 $result.ExitCode ("netmon exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-True (Test-Path -LiteralPath $logPath -PathType Leaf) 'netmon did not write its log file.'
        }

        if ($null -ne $testServer) {
            $checkScript = Join-Path $root 'tools\check-api-region.ps1'

            Test-Case 'check-api-region.ps1 reports an accepted request' {
                $result = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy',
                    '-BaseUrl', ('http://127.0.0.1:' + $testServer.Port),
                    '-Path', '/v1beta/models', '-TimeoutSeconds', '5')
                Assert-Equal 0 $result.ExitCode ("check-api-region exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'Request accepted'
            }

            Test-Case 'check-api-region.ps1 reports a location rejection' {
                $result = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy',
                    '-BaseUrl', ('http://127.0.0.1:' + $testServer.Port),
                    '-Path', '/location', '-TimeoutSeconds', '5')
                Assert-Equal 1 $result.ExitCode ("check-api-region exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'rejected this exit region'
            }

            Test-Case 'check-api-region.ps1 never prints the API key' {
                $result = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'secret-key-do-not-print', '-NoProxy',
                    '-BaseUrl', ('http://127.0.0.1:' + $testServer.Port),
                    '-Path', '/key-check', '-TimeoutSeconds', '5')
                Assert-Equal 0 $result.ExitCode
                Assert-False ($result.Output -match 'secret-key-do-not-print') 'The API key appeared in the output.'
            }
        }
    }
} finally {
    if ($null -ne $testServer) {
        $testServer.Dispose()
    }
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ''
Write-Host '============================================' -ForegroundColor White
Write-Host ("Passed: {0}  Failed: {1}" -f $script:Passed, $script:Failed) `
    -ForegroundColor $(if ($script:Failed -eq 0) { 'Green' } else { 'Red' })

if ($script:Failed -gt 0) {
    Write-Host ''
    Write-Host 'Failures:' -ForegroundColor Red
    foreach ($failure in $script:Failures) {
        Write-Host ('  - ' + $failure) -ForegroundColor Red
    }
    exit 1
}

exit 0
