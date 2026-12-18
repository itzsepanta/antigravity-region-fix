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
        [string[]]$ScriptArguments = @(),
        [hashtable]$Environment = @{},
        [switch]$PipeInput,
        [string]$InputText = ''
    )

    $saved = @{}
    foreach ($name in @($Environment.Keys)) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name)
        if ($null -eq $Environment[$name]) {
            [Environment]::SetEnvironmentVariable($name, $null)
        } else {
            [Environment]::SetEnvironmentVariable($name, [string]$Environment[$name])
        }
    }

    try {
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + $ScriptArguments
        if ($PipeInput) {
            $output = $InputText | & $hostPath @arguments 2>&1 | Out-String
        } else {
            $output = & $hostPath @arguments 2>&1 | Out-String
        }
        return [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Output   = $output
        }
    } finally {
        foreach ($name in @($saved.Keys)) {
            [Environment]::SetEnvironmentVariable($name, $saved[$name])
        }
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
    public string LastMethod { get; private set; }
    public string LastPath { get; private set; }
    public string LastBody { get; private set; }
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
                string method = parts.Length > 0 ? parts[0] : "GET";
                string target = parts.Length > 1 ? parts[1] : "/";
                LastMethod = method;
                LastPath = target;

                string contentLengthValue = null;
                int contentLength = 0;
                if (headers.TryGetValue("Content-Length", out contentLengthValue))
                {
                    int.TryParse(contentLengthValue, out contentLength);
                }
                byte[] bodyBytes = new byte[contentLength];
                int readTotal = 0;
                while (readTotal < contentLength)
                {
                    int read = stream.Read(bodyBytes, readTotal, contentLength - readTotal);
                    if (read <= 0) { break; }
                    readTotal += read;
                }
                LastBody = Encoding.UTF8.GetString(bodyBytes, 0, readTotal);

                string apiKey = null;
                headers.TryGetValue("x-goog-api-key", out apiKey);
                LastApiKey = apiKey;
                LastProxyTarget = target.StartsWith("http://") ? target : null;

                int status = 200;
                string reason = "OK";
                string body = "{\"ok\":true}";

                if (target.EndsWith("/slow"))
                {
                    Thread.Sleep(3000);
                }
                else if (target.EndsWith("/missing"))
                {
                    status = 404; reason = "Not Found"; body = "{\"error\":\"missing\"}";
                }
                else if (target.EndsWith("/location"))
                {
                    status = 400; reason = "Bad Request";
                    body = "{\"error\":{\"code\":400,\"message\":\"User location is not supported for the API use.\",\"status\":\"FAILED_PRECONDITION\"}}";
                }
                else if (target.EndsWith("/key-invalid"))
                {
                    status = 400; reason = "Bad Request";
                    body = "{\"error\":{\"code\":400,\"message\":\"API key not valid. Please pass a valid API key.\",\"status\":\"INVALID_ARGUMENT\"}}";
                }
                else if (target.EndsWith("/key-leak"))
                {
                    status = 400; reason = "Bad Request";
                    body = "{\"error\":{\"code\":400,\"message\":\"API key not valid: " + (apiKey == null ? "" : apiKey) + "\",\"status\":\"INVALID_ARGUMENT\"}}";
                }
                else if (target.EndsWith("/invalid-arg"))
                {
                    status = 400; reason = "Bad Request";
                    body = "{\"error\":{\"code\":400,\"message\":\"Invalid JSON payload received.\",\"status\":\"INVALID_ARGUMENT\"}}";
                }
                else if (target.EndsWith("/precondition"))
                {
                    status = 400; reason = "Bad Request";
                    body = "{\"error\":{\"code\":400,\"message\":\"Request cannot be executed in the current state.\",\"status\":\"FAILED_PRECONDITION\"}}";
                }
                else if (target.EndsWith("/quota"))
                {
                    status = 429; reason = "Too Many Requests";
                    body = "{\"error\":{\"code\":429,\"message\":\"Resource has been exhausted.\",\"status\":\"RESOURCE_EXHAUSTED\"}}";
                }
                else if (target.EndsWith("/key-check"))
                {
                    body = "{\"key\":\"" + (apiKey == null ? "" : apiKey) + "\"}";
                }
                else if (target == "/rules")
                {
                    body = "{\"rules\":[{\"type\":\"GEOIP\",\"payload\":\"CN\",\"proxy\":\"DIRECT\"},{\"type\":\"DOMAIN-KEYWORD\",\"payload\":\"cloudcode-pa\",\"proxy\":\"AI-ONLY\"},{\"type\":\"MATCH\",\"payload\":\"\",\"proxy\":\"DIRECT\"}]}";
                }
                else if (target == "/connections")
                {
                    body = "{\"connections\":[{\"metadata\":{\"host\":\"daily-cloudcode-pa.googleapis.com\"},\"rule\":\"RuleA\",\"chains\":[\"AI-ONLY\",\"node-1\"]},{\"metadata\":{\"host\":\"daily-cloudcode-pa.googleapis.com\"},\"rule\":\"RuleA\",\"chains\":[\"AI-ONLY\",\"node-1\"]},{\"metadata\":{\"host\":\"example.org\"},\"rule\":\"RuleB\",\"chains\":[\"DIRECT\"]}]}";
                }
                else if (target == "/proxies")
                {
                    body = "{\"proxies\":{\"AI-ONLY\":{\"type\":\"Selector\",\"now\":\"node-1\",\"all\":[\"node-1\",\"node-2\"]},\"AUTO\":{\"type\":\"URLTest\",\"now\":\"node-2\",\"all\":[\"node-1\",\"node-2\"]}}}";
                }
                else if (target.StartsWith("/proxies/") && method == "PUT")
                {
                    bool restoring = LastBody.IndexOf("\"orig\"", StringComparison.Ordinal) >= 0;
                    if (target.EndsWith("/failrestore") && restoring)
                    {
                        status = 500; reason = "Internal Server Error";
                        body = "{\"message\":\"simulated restore failure\"}";
                    }
                    else
                    {
                        body = "{\"ok\":true}";
                    }
                }
                else if (target.StartsWith("/proxies/") && method == "GET")
                {
                    if (target.EndsWith("/missing-group"))
                    {
                        status = 404; reason = "Not Found"; body = "{\"message\":\"resource not found\"}";
                    }
                    else if (target.EndsWith("/notselector"))
                    {
                        body = "{\"type\":\"URLTest\",\"now\":\"orig\",\"all\":[\"node-1\",\"orig\"]}";
                    }
                    else
                    {
                        body = "{\"type\":\"Selector\",\"now\":\"orig\",\"all\":[\"node-1\",\"orig\"]}";
                    }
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

    Test-Case 'Every .ps1 and .psm1 file is UTF-8 with BOM' {
        $files = @(Get-ChildItem -Path $root -Recurse -File -Include '*.ps1', '*.psm1')
        Assert-True ($files.Count -ge 15) ("Expected at least 15 script files, found {0}." -f $files.Count)
        foreach ($file in $files) {
            $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
            if ($bytes.Length -lt 3 -or $bytes[0] -ne 0xEF -or $bytes[1] -ne 0xBB -or $bytes[2] -ne 0xBF) {
                throw ("{0} is missing the UTF-8 BOM (EF BB BF)." -f $file.Name)
            }
        }
    }

    Test-Case 'Module exports the documented functions' {
        $expected = @(
            'ConvertTo-ProxyEndpoint', 'ConvertFrom-HostPort', 'Test-IsLocalAddress',
            'Test-TcpEndpoint', 'Get-ProxyEnvironment', 'ConvertFrom-WinInetProxyString',
            'Get-SystemProxyInfo', 'Protect-ProxyValue',
            'Invoke-HttpRequest', 'Test-ProxyEndpoint', 'Get-ExitRegion',
            'Resolve-ClashApiBase', 'Invoke-ClashApi', 'Get-ClashConnections',
            'Select-ConnectionRow', 'ConvertTo-RuleDomain', 'Test-DomainRule',
            'ConvertFrom-RuleConfig', 'Get-RuleListFromFile', 'Get-RuleListFromApi',
            'Find-RuleMatch', 'Get-NetmonSummary', 'ConvertTo-NetmonHost',
            'Get-GoogleAiErrorKind', 'Get-ProcessName', 'Format-ProcessArgument'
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

    Test-Case 'Proxy credentials are rejected without echoing them' {
        $caught = ''
        try {
            [void](ConvertTo-ProxyEndpoint 'http://leakuser:leakpass@127.0.0.1:7897')
        } catch {
            $caught = $_.Exception.Message
        }
        Assert-Match $caught 'Proxy credentials in the endpoint are not supported'
        Assert-False ($caught -match 'leakuser|leakpass') 'The proxy error message echoed credentials.'

        $pathCaught = ''
        try {
            [void](ConvertTo-ProxyEndpoint 'http://leakuser:leakpass@127.0.0.1:7897/path')
        } catch {
            $pathCaught = $_.Exception.Message
        }
        Assert-Match $pathCaught 'credentials' 'Credentials must be rejected before the path check.'
        Assert-False ($pathCaught -match 'leakuser|leakpass') 'The path error message echoed credentials.'
    }

    Test-Case 'ConvertFrom-HostPort validates ports and bracketed IPv6' {
        $valid = ConvertFrom-HostPort 'example.com:443'
        Assert-Equal 'example.com' $valid.Host
        Assert-Equal 443 $valid.Port
        $bare = ConvertFrom-HostPort 'example.com'
        Assert-Equal 'example.com' $bare.Host
        Assert-Null $bare.Port
        $v6 = ConvertFrom-HostPort '[::1]:7897'
        Assert-Equal '::1' $v6.Host
        Assert-Equal 7897 $v6.Port
        Assert-Null (ConvertFrom-HostPort '127.0.0.1:0')
        Assert-Null (ConvertFrom-HostPort '127.0.0.1:70000')
        Assert-Null (ConvertFrom-HostPort 'host:abc')
        Assert-Null (ConvertFrom-HostPort '')
    }

    Test-Case 'WinINET per-protocol proxy lists are parsed by scheme' {
        Assert-Equal '127.0.0.1:7891' (ConvertFrom-WinInetProxyString 'http=127.0.0.1:7890;https=127.0.0.1:7891;socks=127.0.0.1:7892')
        Assert-Equal '127.0.0.1:7890' (ConvertFrom-WinInetProxyString 'http=127.0.0.1:7890;socks=127.0.0.1:7892')
        Assert-Equal '' (ConvertFrom-WinInetProxyString 'socks=127.0.0.1:7892')
        Assert-Equal '127.0.0.1:7890' (ConvertFrom-WinInetProxyString ' 127.0.0.1:7890 ')
        Assert-Equal '127.0.0.1:7891' (ConvertFrom-WinInetProxyString 'http=127.0.0.1:7890;HTTPS=127.0.0.1:7891')
        Assert-Equal '' (ConvertFrom-WinInetProxyString '')
    }

    Test-Case 'Protect-ProxyValue redacts credentials, paths, queries and fragments' {
        Assert-Equal 'http://***@127.0.0.1:7897' (Protect-ProxyValue 'http://leakuser:leakpass@127.0.0.1:7897')
        $masked = Protect-ProxyValue 'http://127.0.0.1:7897/token-path?api_key=abc#frag'
        Assert-False ($masked -match 'leakuser|leakpass|token-path|api_key|abc|frag') 'Sensitive proxy material survived masking.'
        Assert-Match $masked '^http://127\.0\.0\.1:7897/\.\.\.\?\*\*\*#\*\*\*$'
        Assert-Equal 'socks5://***@[::1]:1080' (Protect-ProxyValue 'socks5://u:p@[::1]:1080')
        Assert-Equal 'http://127.0.0.1:7897' (Protect-ProxyValue 'http://127.0.0.1:7897')
        Assert-Equal 'http://127.0.0.1:7897/...' (Protect-ProxyValue 'http://127.0.0.1:7897/path')
        Assert-Equal '' (Protect-ProxyValue '')
    }

    Test-Case 'Protect-ProxyValue canonicalises IPv6 hosts before display' {
        Assert-Equal 'http://***@[::1]:7897' (Protect-ProxyValue 'http://user:pass@[0:0:0:0:0:0:0:1]:7897')
        Assert-Equal 'http://***@[::1]:7897' (Protect-ProxyValue 'http://user:pass@[::1]:7897')
        Assert-Equal 'http://[::1]:7897' (Protect-ProxyValue 'http://[::1]:7897')
        Assert-Equal 'socks5://***@[::1]:1080' (Protect-ProxyValue 'socks5://u:p@[::1]:1080')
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

    Test-Case 'Quoted fields, escaped commas and trailing comments are parsed' {
        $rules = @(ConvertFrom-RuleConfig -Lines @(
            'rules:',
            '  - DOMAIN,"a,b.example",GROUP # trailing comment',
            '  - DOMAIN,a#b.example,PROXY',
            '  - DOMAIN,"unbalanced,PROXY',
            '  - DOMAIN,empty.example,'
        ))
        Assert-Equal 2 $rules.Count
        Assert-Equal 'a,b.example' $rules[0].Payload
        Assert-Equal 'GROUP' $rules[0].Policy
        Assert-Equal 'a#b.example' $rules[1].Payload
        Assert-Equal 'PROXY' $rules[1].Policy
    }

    Test-Case 'Domain inputs are normalised for matching' {
        Assert-Equal 'example.com' (ConvertTo-RuleDomain 'https://user:pass@Example.COM.:443/path?x=1')
        Assert-Equal 'example.com' (ConvertTo-RuleDomain 'Example.COM.')
        Assert-Equal 'example.com' (ConvertTo-RuleDomain 'Example.COM.:7890')
        Assert-Equal 'sub.example.com' (ConvertTo-RuleDomain 'Sub.Example.COM/path?q=1')
        Assert-Equal '' (ConvertTo-RuleDomain 'bad host')
        Assert-Equal '' (ConvertTo-RuleDomain 'user@example.com')
        Assert-Equal '' (ConvertTo-RuleDomain 'example.com:abc')
        Assert-Equal '' (ConvertTo-RuleDomain '')
    }

    Test-Case 'Wildcard question marks and dotted suffixes match correctly' {
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-WILDCARD' -Payload '?.wild.example.com' -Domain 'a.wild.example.com')
        Assert-False (Test-DomainRule -RuleType 'DOMAIN-WILDCARD' -Payload '?.wild.example.com' -Domain 'ab.wild.example.com')
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-SUFFIX' -Payload '.Example.COM.' -Domain 'x.example.com')
        Assert-True (Test-DomainRule -RuleType 'DOMAIN-SUFFIX' -Payload 'example.com' -Domain 'example.com')
        Assert-False (Test-DomainRule -RuleType 'DOMAIN-SUFFIX' -Payload '...' -Domain 'example.com')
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

    Test-Case 'Controller URLs reject credentials, paths and query strings without echoing them' {
        $credentialError = ''
        try {
            [void](Resolve-ClashApiBase -ClashApi 'http://leakuser:leaksecret@127.0.0.1:9090')
        } catch {
            $credentialError = $_.Exception.Message
        }
        Assert-Match $credentialError 'must not contain credentials'
        Assert-False ($credentialError -match 'leakuser|leaksecret') 'The controller URL error echoed credentials.'
        Assert-Throws { Resolve-ClashApiBase -ClashApi 'http://127.0.0.1:9090/api' } 'must not contain a path'
        Assert-Throws { Resolve-ClashApiBase -ClashApi 'http://127.0.0.1:9090/?token=abc' } 'query string or fragment'
        Assert-Throws { Resolve-ClashApiBase -ClashApi 'http://127.0.0.1:9090/#frag' } 'query string or fragment'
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

    Test-Case 'Host names are normalised before comparison' {
        Assert-Equal '127.0.0.1' (ConvertTo-NetmonHost 'LOCALHOST.')
        Assert-Equal '127.0.0.1' (ConvertTo-NetmonHost '::ffff:127.0.0.1')
        Assert-Equal '127.0.0.1' (ConvertTo-NetmonHost '::ffff:7f00:1')
        Assert-Equal '::1' (ConvertTo-NetmonHost '0:0:0:0:0:0:0:1')
        Assert-Equal 'example.com' (ConvertTo-NetmonHost 'Example.COM.')
        Assert-Equal '' (ConvertTo-NetmonHost '')
    }

    Test-Case 'Localhost, IPv4-mapped IPv6 and expanded IPv6 samples match the proxy' {
        $logPath = Join-Path $tempRoot 'netmon-normalised.log'
        $lines = @(
            '10:00:00|100|Antigravity.exe|[::ffff:127.0.0.1]:7897',
            '10:00:00|100|Antigravity.exe|[::1]:7897',
            '10:00:00|100|Antigravity.exe|localhost:7897'
        )
        [System.IO.File]::WriteAllLines($logPath, $lines, (New-Object System.Text.UTF8Encoding($false)))

        $summary = Get-NetmonSummary -LogPath $logPath -Proxy 'localhost:7897'
        Assert-Equal '127.0.0.1:7897' $summary.ProxyKey
        Assert-Equal 3 $summary.Lines
        Assert-Equal 3 $summary.Considered
        Assert-Equal 0 $summary.Skipped
        Assert-Equal 1 $summary.Proxied.Count
        Assert-Equal 2 $summary.Proxied[0].Samples
        Assert-Equal 0 $summary.Direct.Count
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

        $expired = Get-GoogleAiErrorKind -StatusCode 400 -Body '{"error":{"code":400,"message":"API key expired. Please renew the API key.","status":"INVALID_ARGUMENT"}}'
        Assert-Equal 'credentials' $expired.Kind
        Assert-Equal 'not-evaluated' $expired.RegionVerdict

        $coded = Get-GoogleAiErrorKind -StatusCode 400 -Body '{"error":{"code":400,"message":"API_KEY_INVALID","status":"INVALID_ARGUMENT"}}'
        Assert-Equal 'credentials' $coded.Kind
        Assert-Equal 'not-evaluated' $coded.RegionVerdict
    }

    Test-Case 'Invalid requests and non-location preconditions are not region verdicts' {
        $request = Get-GoogleAiErrorKind -StatusCode 400 -Body '{"error":{"code":400,"message":"Invalid JSON payload received.","status":"INVALID_ARGUMENT"}}'
        Assert-Equal 'request' $request.Kind
        Assert-Equal 'not-evaluated' $request.RegionVerdict

        $precondition = Get-GoogleAiErrorKind -StatusCode 400 -Body '{"error":{"code":400,"message":"Request cannot be executed in the current state.","status":"FAILED_PRECONDITION"}}'
        Assert-Equal 'precondition' $precondition.Kind
        Assert-Equal 'unknown' $precondition.RegionVerdict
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

        Test-Case 'Setup.ps1 reports an invalid proxy with exit code 2 and no credential echo' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'Setup.ps1') `
                -ScriptArguments @('-SkipNetwork', '-ProxyUrl', 'http://leakuser:leakpass@127.0.0.1:7897')
            Assert-Equal 2 $result.ExitCode ("Setup exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'Proxy credentials in the endpoint are not supported'
            Assert-False ($result.Output -match 'leakuser|leakpass') 'Setup echoed the proxy credentials.'
        }

        Test-Case 'Setup.ps1 rejects proxy ports outside 1-65535 with exit code 2' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'Setup.ps1') `
                -ScriptArguments @('-SkipNetwork', '-ProxyUrl', '127.0.0.1:0')
            Assert-Equal 2 $result.ExitCode ("Setup exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'port must be between 1 and 65535'
        }

        Test-Case 'Setup.ps1 validates CLASH_API without echoing controller credentials' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'Setup.ps1') `
                -ScriptArguments @('-SkipNetwork', '-ProxyUrl', '127.0.0.1:7897') `
                -Environment @{ CLASH_API = 'http://leakuser:leaksecret@127.0.0.1:9090' }
            Assert-Equal 0 $result.ExitCode ("Setup exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'CLASH_API is set but not usable'
            Assert-False ($result.Output -match 'leakuser|leaksecret') 'Setup echoed the controller credentials.'
        }

        Test-Case 'doctor.ps1 works offline with a config file' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\doctor.ps1') `
                -ScriptArguments @('-SkipNetwork', '-SkipWinHttp', '-ConfigPath', $fixturePath)
            Assert-Equal 0 $result.ExitCode ("doctor exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'daily-cloudcode-pa\.googleapis\.com'
        }

        Test-Case 'doctor.ps1 redacts proxy secrets and keeps NO_PROXY readable' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\doctor.ps1') `
                -ScriptArguments @('-SkipNetwork', '-SkipWinHttp', '-SkipRules', '-ProxyUrl', '127.0.0.1:7897', '-ConfigPath', $fixturePath) `
                -Environment @{
                    HTTPS_PROXY = 'http://leakuser:leakpass@127.0.0.1:7897'
                    HTTP_PROXY  = 'http://leakuser:leakpass@127.0.0.1:7897'
                    ALL_PROXY   = 'socks5://leakuser:leakpass@127.0.0.1:1080'
                    NO_PROXY    = 'localhost,corp.local'
                }
            Assert-Equal 0 $result.ExitCode ("doctor exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'HTTPS_PROXY=http://\*\*\*@127\.0\.0\.1:7897'
            Assert-Match $result.Output 'ALL_PROXY=socks5://\*\*\*@127\.0\.0\.1:1080'
            Assert-Match $result.Output 'NO_PROXY=localhost,corp\.local'
            Assert-Match $result.Output 'Skipped because -SkipRules was specified'
            Assert-False ($result.Output -match 'leakuser|leakpass') 'doctor echoed proxy credentials.'
            Assert-False ($result.Output -match '=>') 'doctor evaluated rules even though -SkipRules was passed.'
        }

        Test-Case 'doctor.ps1 warns without failing when the running rule source is unavailable' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\doctor.ps1') `
                -ScriptArguments @('-SkipNetwork', '-SkipWinHttp', '-ProxyUrl', '127.0.0.1:7897', '-ClashApi', 'http://127.0.0.1:9') `
                -Environment @{ HTTPS_PROXY = $null; HTTP_PROXY = $null; ALL_PROXY = $null; NO_PROXY = $null; CLASH_API = $null; CLASH_SECRET = $null }
            Assert-Equal 0 $result.ExitCode ("doctor exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'No rule source available'
        }

        Test-Case 'rule-match.ps1 reports a matching rule' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\rule-match.ps1') `
                -ScriptArguments @('daily-cloudcode-pa.googleapis.com', '-ConfigPath', $fixturePath)
            Assert-Equal 0 $result.ExitCode ("rule-match exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'DOMAIN-KEYWORD,cloudcode-pa'
        }

        Test-Case 'rule-match.ps1 emits a single JSON object and preserves its exit code' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\rule-match.ps1') `
                -ScriptArguments @('daily-cloudcode-pa.googleapis.com', '-ConfigPath', $fixturePath, '-Json')
            Assert-Equal 0 $result.ExitCode ("rule-match exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            $json = $result.Output | ConvertFrom-Json
            Assert-True $json.Ok
            Assert-True $json.Matched
            Assert-Equal 'daily-cloudcode-pa.googleapis.com' $json.Domain
            Assert-Equal 3 ([int]$json.Rule.Index)
            Assert-Equal 'DOMAIN-KEYWORD' $json.Rule.Type
            Assert-Equal 'AI-ONLY' $json.Rule.Policy
            Assert-Equal 0 (@($json.SkippedTypes.PSObject.Properties).Count)
        }

        Test-Case 'rule-match.ps1 -Json reports unmatched rules and invalid domains with exit code 2' {
            $configPath = Join-Path $tempRoot 'rules-nomatch.yaml'
            [System.IO.File]::WriteAllLines($configPath, @(
                    'rules:',
                    '  - GEOIP,CN,DIRECT',
                    '  - DOMAIN,only.example,PROXY'
                ), (New-Object System.Text.UTF8Encoding($false)))

            $noMatch = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\rule-match.ps1') `
                -ScriptArguments @('other.example', '-ConfigPath', $configPath, '-Json')
            Assert-Equal 2 $noMatch.ExitCode ("rule-match exited with {0}.`n{1}" -f $noMatch.ExitCode, $noMatch.Output)
            $json = $noMatch.Output | ConvertFrom-Json
            Assert-True $json.Ok
            Assert-False $json.Matched
            Assert-Null $json.Rule
            Assert-Equal 1 ([int]$json.SkippedTypes.GEOIP)
            Assert-Match $json.Message 'No offline-evaluable rule matched'

            $invalid = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\rule-match.ps1') `
                -ScriptArguments @('bad host', '-ConfigPath', $configPath, '-Json')
            Assert-Equal 2 $invalid.ExitCode ("rule-match exited with {0}.`n{1}" -f $invalid.ExitCode, $invalid.Output)
            $invalidJson = $invalid.Output | ConvertFrom-Json
            Assert-False $invalidJson.Ok
            Assert-Match $invalidJson.Message 'Invalid or empty domain'
        }

        Test-Case 'rule-match.ps1 -Json reports controller errors without the controller secret' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\rule-match.ps1') `
                -ScriptArguments @('example.com', '-ClashApi', 'http://127.0.0.1:9', '-ClashSecret', 'super-secret-controller-token', '-TimeoutSeconds', '1', '-Json')
            Assert-Equal 1 $result.ExitCode ("rule-match exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            $json = $result.Output | ConvertFrom-Json
            Assert-False $json.Ok
            Assert-Match $json.Message 'Cannot reach the proxy controller'
            Assert-False ($result.Output -match 'super-secret-controller-token') 'rule-match echoed the controller secret.'
        }

        Test-Case 'proxy-chains.ps1 fails cleanly when the controller is unreachable' {
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\proxy-chains.ps1') `
                -ScriptArguments @('-ClashApi', 'http://127.0.0.1:9', '-TimeoutSeconds', '1')
            Assert-Equal 1 $result.ExitCode ("proxy-chains exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'Cannot reach the proxy controller'
        }

        Test-Case 'proxy-chains.ps1 -Json reports sanitized failures and rejects controller credentials' {
            $failed = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\proxy-chains.ps1') `
                -ScriptArguments @('-ClashApi', 'http://127.0.0.1:9', '-ClashSecret', 'super-secret-controller-token', '-TimeoutSeconds', '1', '-Json')
            Assert-Equal 1 $failed.ExitCode ("proxy-chains exited with {0}.`n{1}" -f $failed.ExitCode, $failed.Output)
            $failedJson = $failed.Output | ConvertFrom-Json
            Assert-False $failedJson.Ok
            Assert-Equal '' $failedJson.Controller
            Assert-Match $failedJson.Error 'Cannot reach the proxy controller'
            Assert-False ($failed.Output -match 'super-secret-controller-token') 'proxy-chains echoed the controller secret.'

            $credential = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\proxy-chains.ps1') `
                -ScriptArguments @('-ClashApi', 'http://leakuser:leaksecret@127.0.0.1:9090', '-Json')
            Assert-Equal 1 $credential.ExitCode ("proxy-chains exited with {0}.`n{1}" -f $credential.ExitCode, $credential.Output)
            $credentialJson = $credential.Output | ConvertFrom-Json
            Assert-False $credentialJson.Ok
            Assert-Match $credentialJson.Error 'must not contain credentials'
            Assert-False ($credential.Output -match 'leakuser|leaksecret') 'proxy-chains echoed controller credentials.'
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

        Test-Case 'netmon.ps1 refuses to overwrite an existing log without -Force' {
            $logPath = Join-Path $tempRoot 'netmon-existing.log'
            [System.IO.File]::WriteAllText($logPath, 'sentinel', (New-Object System.Text.UTF8Encoding($false)))
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\netmon.ps1') `
                -ScriptArguments @('-DurationSeconds', '1', '-OutputFile', $logPath)
            Assert-Equal 2 $result.ExitCode ("netmon exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'already exists'
            Assert-Equal 'sentinel' ([System.IO.File]::ReadAllText($logPath))
        }

        Test-Case 'netmon.ps1 overwrites an existing log when -Force is given' {
            $logPath = Join-Path $tempRoot 'netmon-force.log'
            [System.IO.File]::WriteAllText($logPath, 'sentinel', (New-Object System.Text.UTF8Encoding($false)))
            $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\netmon.ps1') `
                -ScriptArguments @('-DurationSeconds', '1', '-OutputFile', $logPath, '-Force')
            Assert-Equal 0 $result.ExitCode ("netmon exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-False (([System.IO.File]::ReadAllText($logPath)) -match 'sentinel') 'netmon did not replace the existing log.'
        }

        if ($null -ne $testServer) {
            $checkScript = Join-Path $root 'tools\check-api-region.ps1'
            $serverBase = 'http://127.0.0.1:' + $testServer.Port

            Test-Case 'proxy-chains.ps1 -Json returns filtered connection rows' {
                $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\proxy-chains.ps1') `
                    -ScriptArguments @('-ClashApi', $serverBase, '-Keyword', 'cloudcode', '-Json', '-TimeoutSeconds', '5')
                Assert-Equal 0 $result.ExitCode ("proxy-chains exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                $json = $result.Output | ConvertFrom-Json
                Assert-True $json.Ok
                Assert-Equal $serverBase $json.Controller
                Assert-Equal 1 ([int]$json.ConnectionCount)
                Assert-Equal 1 ([int]$json.UniqueHosts)
                $rows = @($json.Rows)
                Assert-Equal 1 $rows.Count
                Assert-Equal 'daily-cloudcode-pa.googleapis.com' $rows[0].Host
                Assert-Equal 'AI-ONLY > node-1' $rows[0].Chain
            }

            Test-Case 'exit-probe.ps1 reports a missing group as invalid input' {
                $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\exit-probe.ps1') `
                    -ScriptArguments @('-Group', 'missing-group', '-ClashApi', $serverBase)
                Assert-Equal 2 $result.ExitCode ("exit-probe exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'was not found by the proxy controller'
            }

            Test-Case 'exit-probe.ps1 refuses non-Selector groups' {
                $result = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\exit-probe.ps1') `
                    -ScriptArguments @('-Group', 'notselector', '-ClashApi', $serverBase)
                Assert-Equal 2 $result.ExitCode ("exit-probe exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'Manual node switching is only supported for Selector groups'
            }

            Test-Case 'exit-probe.ps1 restores the selection and fails when restore fails' {
                $ok = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\exit-probe.ps1') `
                    -ScriptArguments @('-Group', 'AI-ONLY', '-Nodes', 'node-1', '-ClashApi', $serverBase, `
                        '-ProxyUrl', '127.0.0.1:9', '-SettleMilliseconds', '0')
                Assert-Equal 0 $ok.ExitCode ("exit-probe exited with {0}.`n{1}" -f $ok.ExitCode, $ok.Output)
                Assert-Match $ok.Output 'Restored original selection: orig'

                $fail = Invoke-ChildScript -ScriptPath (Join-Path $root 'tools\exit-probe.ps1') `
                    -ScriptArguments @('-Group', 'failrestore', '-Nodes', 'node-1', '-ClashApi', $serverBase, `
                        '-ProxyUrl', '127.0.0.1:9', '-SettleMilliseconds', '0')
                Assert-Equal 1 $fail.ExitCode ("exit-probe exited with {0}.`n{1}" -f $fail.ExitCode, $fail.Output)
                Assert-Match $fail.Output 'Could not restore the original selection'
            }

            Test-Case 'check-api-region.ps1 reports an accepted request' {
                $result = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy',
                    '-BaseUrl', $serverBase,
                    '-Path', '/v1beta/models', '-TimeoutSeconds', '5')
                Assert-Equal 0 $result.ExitCode ("check-api-region exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'Request accepted'
            }

            Test-Case 'check-api-region.ps1 reports a location rejection' {
                $result = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy',
                    '-BaseUrl', $serverBase,
                    '-Path', '/location', '-TimeoutSeconds', '5')
                Assert-Equal 1 $result.ExitCode ("check-api-region exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'rejected this exit region'
            }

            Test-Case 'check-api-region.ps1 never prints the API key' {
                $result = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'secret-key-do-not-print', '-NoProxy',
                    '-BaseUrl', $serverBase,
                    '-Path', '/key-check', '-TimeoutSeconds', '5')
                Assert-Equal 0 $result.ExitCode
                Assert-False ($result.Output -match 'secret-key-do-not-print') 'The API key appeared in the output.'
            }

            Test-Case 'check-api-region.ps1 rejects invalid BaseUrl and Path inputs with exit code 2' {
                $badBase = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy', '-BaseUrl', 'not-a-url', '-TimeoutSeconds', '5')
                Assert-Equal 2 $badBase.ExitCode ("check-api-region exited with {0}.`n{1}" -f $badBase.ExitCode, $badBase.Output)
                Assert-Match $badBase.Output 'Invalid -BaseUrl'

                $credential = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy',
                    '-BaseUrl', 'http://leakuser:leakpass@127.0.0.1:' + $testServer.Port, '-TimeoutSeconds', '5')
                Assert-Equal 2 $credential.ExitCode ("check-api-region exited with {0}.`n{1}" -f $credential.ExitCode, $credential.Output)
                Assert-Match $credential.Output 'must not contain credentials'
                Assert-False ($credential.Output -match 'leakuser|leakpass') 'check-api-region echoed BaseUrl credentials.'

                $query = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy', '-BaseUrl', ($serverBase + '/?token=abc'), '-TimeoutSeconds', '5')
                Assert-Equal 2 $query.ExitCode ("check-api-region exited with {0}.`n{1}" -f $query.ExitCode, $query.Output)
                Assert-Match $query.Output 'query string or fragment'

                $badPath = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy', '-BaseUrl', $serverBase, '-Path', '/bad path', '-TimeoutSeconds', '5')
                Assert-Equal 2 $badPath.ExitCode ("check-api-region exited with {0}.`n{1}" -f $badPath.ExitCode, $badPath.Output)
                Assert-Match $badPath.Output 'Invalid -Path'
            }

            Test-Case 'check-api-region.ps1 classifies credential, request, precondition and quota responses' {
                $key = 'secret-invalid-key-do-not-print'
                $credential = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', $key, '-NoProxy', '-BaseUrl', $serverBase, '-Path', '/key-invalid', '-TimeoutSeconds', '5')
                Assert-Equal 2 $credential.ExitCode ("check-api-region exited with {0}.`n{1}" -f $credential.ExitCode, $credential.Output)
                Assert-Match $credential.Output 'region is still unknown'
                Assert-False ($credential.Output -match $key) 'check-api-region printed the API key.'

                $leak = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', $key, '-NoProxy', '-BaseUrl', $serverBase, '-Path', '/key-leak', '-TimeoutSeconds', '5')
                Assert-Equal 2 $leak.ExitCode ("check-api-region exited with {0}.`n{1}" -f $leak.ExitCode, $leak.Output)
                Assert-Match $leak.Output 'Message: API key not valid: \*\*\*'
                Assert-False ($leak.Output -match $key) 'check-api-region echoed the API key from the upstream message.'

                $precondition = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy', '-BaseUrl', $serverBase, '-Path', '/precondition', '-TimeoutSeconds', '5')
                Assert-Equal 3 $precondition.ExitCode ("check-api-region exited with {0}.`n{1}" -f $precondition.ExitCode, $precondition.Output)
                Assert-Match $precondition.Output 'FAILED_PRECONDITION without a location message'

                $invalidArgument = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy', '-BaseUrl', $serverBase, '-Path', '/invalid-arg', '-TimeoutSeconds', '5')
                Assert-Equal 3 $invalidArgument.ExitCode ("check-api-region exited with {0}.`n{1}" -f $invalidArgument.ExitCode, $invalidArgument.Output)
                Assert-Match $invalidArgument.Output '\[request\]'

                $quota = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy', '-BaseUrl', $serverBase, '-Path', '/quota', '-TimeoutSeconds', '5')
                Assert-Equal 3 $quota.ExitCode ("check-api-region exited with {0}.`n{1}" -f $quota.ExitCode, $quota.Output)
                Assert-Match $quota.Output '\[quota\]'
            }

            Test-Case 'check-api-region.ps1 reports a network failure with exit code 4' {
                $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
                $listener.Start()
                $closedPort = $listener.LocalEndpoint.Port
                $listener.Stop()

                $result = Invoke-ChildScript -ScriptPath $checkScript -ScriptArguments @(
                    '-ApiKey', 'test-key-123', '-NoProxy', '-BaseUrl', ('http://127.0.0.1:' + $closedPort),
                    '-Path', '/v1beta/models', '-TimeoutSeconds', '2')
                Assert-Equal 4 $result.ExitCode ("check-api-region exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'Request failed'
            }

            $arfScript = Join-Path $root 'arf.ps1'

            Test-Case 'arf.ps1 proxy list shows groups from the controller' {
                $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                    'proxy', 'list', '--clash-api', $serverBase)
                Assert-Equal 0 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'AI-ONLY\s+Selector'
                Assert-Match $result.Output 'AUTO\s+URLTest'
            }

            Test-Case 'arf.ps1 proxy passes JSON through and accepts --option=value syntax' {
                $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                    'proxy', 'chains', '--keyword=cloudcode', '--clash-api', $serverBase, '--timeout=5', '--json')
                Assert-Equal 0 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                $trimmed = $result.Output.Trim()
                Assert-True ($trimmed.StartsWith('{') -and $trimmed.EndsWith('}')) 'CLI output is not a single JSON object.'
                $json = $trimmed | ConvertFrom-Json
                Assert-True $json.Ok
                Assert-Equal 1 ([int]$json.ConnectionCount)
                Assert-Equal 'AI-ONLY > node-1' ([string]$json.Rows[0].Chain)
            }

            Test-Case 'arf.ps1 proxy probe propagates exit code 2 for a missing group' {
                $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                    'proxy', 'probe', 'missing-group', '--clash-api', $serverBase)
                Assert-Equal 2 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'was not found by the proxy controller'
            }

            Test-Case 'arf.ps1 region propagates the location-rejected exit code and hides the key' {
                $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                    'region', '--no-proxy', '--base-url', $serverBase, '--path=/location', '--timeout', '5') `
                    -Environment @{ GEMINI_API_KEY = 'cli-secret-key-do-not-print'; GOOGLE_API_KEY = $null }
                Assert-Equal 1 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
                Assert-Match $result.Output 'rejected this exit region'
                Assert-False ($result.Output -match 'cli-secret-key-do-not-print') 'arf.ps1 printed the API key.'
            }
        }

        Write-Section 'Unified CLI (arf.ps1)'

        $arfScript = Join-Path $root 'arf.ps1'

        Test-Case 'arf.ps1 --version reports the VERSION file' {
            $expected = ([System.IO.File]::ReadAllText((Join-Path $root 'VERSION'))).Trim()
            $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('--version')
            Assert-Equal 0 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Equal ("antigravity-region-fix {0}" -f $expected) $result.Output.Trim()
        }

        Test-Case 'arf.ps1 --help, help <command> and <command> --help succeed' {
            $general = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('--help')
            Assert-Equal 0 $general.ExitCode
            Assert-Match $general.Output 'Usage:'
            Assert-Match $general.Output 'proxy\s+Show active proxy chains'

            $proxyHelp = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('help', 'proxy')
            Assert-Equal 0 $proxyHelp.ExitCode
            Assert-Match $proxyHelp.Output 'proxy probe <group>'

            $doctorHelp = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('doctor', '--help')
            Assert-Equal 0 $doctorHelp.ExitCode
            Assert-Match $doctorHelp.Output 'Usage: \.\\arf\.ps1 doctor'
        }

        Test-Case 'arf.ps1 rejects unknown commands and help topics with exit code 2' {
            $command = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('bogus')
            Assert-Equal 2 $command.ExitCode ("arf exited with {0}.`n{1}" -f $command.ExitCode, $command.Output)
            Assert-Match $command.Output "Unknown command 'bogus'"

            $topic = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('help', 'bogus')
            Assert-Equal 2 $topic.ExitCode ("arf exited with {0}.`n{1}" -f $topic.ExitCode, $topic.Output)
            Assert-Match $topic.Output "Unknown command 'bogus'"
        }

        Test-Case 'arf.ps1 rejects single-dash options with a --kebab-case hint' {
            $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                'doctor', '-ProxyUrl', '127.0.0.1:7897')
            Assert-Equal 2 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'Options use --kebab-case'
        }

        Test-Case 'arf.ps1 rejects out-of-range, missing and switch values for options' {
            $range = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('monitor', '--duration', '0')
            Assert-Equal 2 $range.ExitCode ("arf exited with {0}.`n{1}" -f $range.ExitCode, $range.Output)
            Assert-Match $range.Output 'between 1 and 3600'

            $missing = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('doctor', '--proxy-url')
            Assert-Equal 2 $missing.ExitCode ("arf exited with {0}.`n{1}" -f $missing.ExitCode, $missing.Output)
            Assert-Match $missing.Output 'requires a value'

            $switchValue = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @('doctor', '--skip-rules=yes')
            Assert-Equal 2 $switchValue.ExitCode ("arf exited with {0}.`n{1}" -f $switchValue.ExitCode, $switchValue.Output)
            Assert-Match $switchValue.Output 'does not take a value'
        }

        Test-Case 'arf.ps1 region refuses --api-key and does not echo the value' {
            $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                'region', '--api-key=super-secret-value')
            Assert-Equal 2 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'API keys are not accepted as CLI options'
            Assert-False ($result.Output -match 'super-secret-value') 'arf.ps1 echoed the rejected API key.'
        }

        Test-Case 'arf.ps1 doctor dispatches with skipped network and offline rules' {
            $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                'doctor', '--skip-network', '--skip-winhttp', '--config', $fixturePath)
            Assert-Equal 0 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'daily-cloudcode-pa\.googleapis\.com'
        }

        Test-Case 'arf.ps1 rules --json emits one JSON object with no banners' {
            $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                'rules', 'daily-cloudcode-pa.googleapis.com', '--config', $fixturePath, '--json')
            Assert-Equal 0 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            $trimmed = $result.Output.Trim()
            Assert-True ($trimmed.StartsWith('{') -and $trimmed.EndsWith('}')) 'CLI output is not a single JSON object.'
            $json = $trimmed | ConvertFrom-Json
            Assert-True $json.Ok
            Assert-True $json.Matched
            Assert-Equal 'DOMAIN-KEYWORD' ([string]$json.Rule.Type)
            Assert-Equal 'AI-ONLY' ([string]$json.Rule.Policy)
            Assert-Equal 0 (@($json.SkippedTypes.PSObject.Properties).Count)
        }

        Test-Case 'arf.ps1 monitor maps options and refuses to overwrite without --force' {
            $logPath = Join-Path $tempRoot 'cli-netmon.log'
            [System.IO.File]::WriteAllText($logPath, 'sentinel', (New-Object System.Text.UTF8Encoding($false)))
            $refused = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                'monitor', '--duration', '1', '--output', $logPath)
            Assert-Equal 2 $refused.ExitCode ("arf exited with {0}.`n{1}" -f $refused.ExitCode, $refused.Output)
            Assert-Match $refused.Output 'already exists'
            Assert-Equal 'sentinel' ([System.IO.File]::ReadAllText($logPath))
        }

        Test-Case 'arf.ps1 launch --wait returns the application exit code' {
            $result = Invoke-ChildScript -ScriptPath $arfScript -ScriptArguments @(
                'launch', '--no-proxy-check', '--wait', 'cmd.exe', '/c', 'exit', '7')
            Assert-Equal 7 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
        }

        Test-Case 'arf.ps1 interactive menu exits on choice 0' {
            $result = Invoke-ChildScript -ScriptPath $arfScript -PipeInput -InputText '0'
            Assert-Equal 0 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Match $result.Output 'interactive menu'
            Assert-Match $result.Output 'Full diagnostics'
        }

        Test-Case 'arf.ps1 interactive menu ends on EOF instead of looping' {
            $result = Invoke-ChildScript -ScriptPath $arfScript -PipeInput -InputText ''
            Assert-Equal 0 $result.ExitCode ("arf exited with {0}.`n{1}" -f $result.ExitCode, $result.Output)
            Assert-Equal 2 ([regex]::Matches($result.Output, '=== Menu ===')).Count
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
