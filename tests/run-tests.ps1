# Automated test suite for ps-assistant (compatible with PowerShell 5.1 and 7.x)
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Path $PSScriptRoot -Parent
$mainScriptPath = Join-Path $repoRoot 'ps-assistant.ps1'
$installScriptPath = Join-Path $repoRoot 'install.ps1'
$uninstallScriptPath = Join-Path $repoRoot 'uninstall.ps1'

$script:Passed = 0
$script:Failed = 0
$script:FailureMessages = New-Object System.Collections.Generic.List[string]

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )
    if ($Condition) {
        $script:Passed++
        Write-Host "[PASS] $Message" -ForegroundColor Green
    }
    else {
        $script:Failed++
        $script:FailureMessages.Add($Message)
        Write-Host "[FAIL] $Message" -ForegroundColor Red
    }
}

function Assert-Equal {
    param(
        $Expected,
        $Actual,
        [string]$Message
    )
    if ($Expected -ceq $Actual) {
        $script:Passed++
        Write-Host "[PASS] $Message" -ForegroundColor Green
    }
    else {
        $script:Failed++
        $detail = "$Message (Expected: '$Expected', Actual: '$Actual')"
        $script:FailureMessages.Add($detail)
        Write-Host "[FAIL] $detail" -ForegroundColor Red
    }
}

# Save original AI_PSHELL_* environment variables
$envVarNames = @(
    'AI_PSHELL_API_KEY',
    'AI_PSHELL_BASE_URL',
    'AI_PSHELL_MODEL',
    'AI_PSHELL_TIMEOUT',
    'AI_PSHELL_SYSTEM_PROMPT',
    'AI_PSHELL_INSTALL_URL',
    'AI_PSHELL_INSTALL_DIR'
)
$savedEnv = @{}
foreach ($name in $envVarNames) {
    $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ps-assistant-test-" + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $tempRoot -Force

$tcpListener = $null
$runspace = $null
$psWorker = $null
$usingHttpMock = $false

try {
    Write-Host "Running ps-assistant tests on $($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion)"

    # 1. Parser validation on all scripts
    foreach ($scriptFile in @($mainScriptPath, $installScriptPath, $uninstallScriptPath)) {
        $tokens = $null
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($scriptFile, [ref]$tokens, [ref]$errors)
        $errCount = if ($errors) { $errors.Count } else { 0 }
        Assert-Equal -Expected 0 -Actual $errCount -Message ("Syntax check: " + (Split-Path $scriptFile -Leaf))

        # Verify pure 7-bit ASCII
        $bytes = [System.IO.File]::ReadAllBytes($scriptFile)
        $nonAscii = @($bytes | Where-Object { $_ -gt 127 })
        Assert-Equal -Expected 0 -Actual $nonAscii.Count -Message ("7-bit ASCII check: " + (Split-Path $scriptFile -Leaf))
    }

    # Load main script
    . $mainScriptPath

    # 2. Unit tests
    Assert-Equal -Expected '0.1.0' -Actual (_AiPshellGetVersion) -Message 'Version is 0.1.0'

    # _AiPshellParseLine tests
    Assert-True ($null -eq (_AiPshellParseLine -Line 'Get-ChildItem')) 'ParseLine returns null for non-/ai command'
    Assert-True ($null -eq (_AiPshellParseLine -Line '   ')) 'ParseLine returns null for whitespace'

    $pBare = _AiPshellParseLine -Line '/ai'
    Assert-Equal -Expected 'Command' -Actual $pBare.Kind -Message 'ParseLine bare /ai is Command'
    Assert-Equal -Expected '--help' -Actual $pBare.Flag -Message 'ParseLine bare /ai defaults to --help'

    foreach ($flag in @('--help', '-h', '-?', '--version', '-v', '--status', '--upgrade', '--uninstall')) {
        $pFlag = _AiPshellParseLine -Line "  /ai $flag  "
        Assert-Equal -Expected 'Command' -Actual $pFlag.Kind -Message "ParseLine /ai $flag is Command"
        Assert-Equal -Expected $flag.ToLowerInvariant() -Actual $pFlag.Flag -Message "ParseLine /ai $flag flag parsed"
    }

    $pQuoted = _AiPshellParseLine -Line '/ai "find all PDF files"'
    Assert-Equal -Expected 'Prompt' -Actual $pQuoted.Kind -Message 'ParseLine double-quoted prompt Kind'
    Assert-Equal -Expected 'find all PDF files' -Actual $pQuoted.Prompt -Message 'ParseLine double-quoted prompt unwrapped'

    $pSingleQuoted = _AiPshellParseLine -Line "/ai 'list running services'"
    Assert-Equal -Expected 'Prompt' -Actual $pSingleQuoted.Kind -Message 'ParseLine single-quoted prompt Kind'
    Assert-Equal -Expected 'list running services' -Actual $pSingleQuoted.Prompt -Message 'ParseLine single-quoted prompt unwrapped'

    $pUnquoted = _AiPshellParseLine -Line '/ai uninstall winget package'
    Assert-Equal -Expected 'Prompt' -Actual $pUnquoted.Kind -Message 'ParseLine "/ai uninstall winget package" is Prompt (no flag collision)'
    Assert-Equal -Expected 'uninstall winget package' -Actual $pUnquoted.Prompt -Message 'ParseLine unquoted prompt preserved'

    $pHelpPrompt = _AiPshellParseLine -Line '/ai help me find files'
    Assert-Equal -Expected 'Prompt' -Actual $pHelpPrompt.Kind -Message 'ParseLine "/ai help me find files" is Prompt'

    $pInnerQuotes = _AiPshellParseLine -Line '/ai find "foo" and "bar"'
    Assert-Equal -Expected 'Prompt' -Actual $pInnerQuotes.Kind -Message 'ParseLine inner quotes prompt Kind'
    Assert-Equal -Expected 'find "foo" and "bar"' -Actual $pInnerQuotes.Prompt -Message 'ParseLine inner quotes preserved'

    # _AiPshellResolveEndpoint tests
    Assert-Equal -Expected 'https://openrouter.ai/api/v1/chat/completions' -Actual (_AiPshellResolveEndpoint -BaseUrl 'https://openrouter.ai') -Message 'ResolveEndpoint bare openrouter.ai'
    Assert-Equal -Expected 'https://openrouter.ai/api/v1/chat/completions' -Actual (_AiPshellResolveEndpoint -BaseUrl 'https://openrouter.ai/api/v1/') -Message 'ResolveEndpoint openrouter.ai/api/v1/'
    Assert-Equal -Expected 'http://localhost:11434/v1/chat/completions' -Actual (_AiPshellResolveEndpoint -BaseUrl 'http://localhost:11434/v1') -Message 'ResolveEndpoint Ollama'
    Assert-Equal -Expected 'http://localhost:4000/v1/chat/completions' -Actual (_AiPshellResolveEndpoint -BaseUrl 'http://localhost:4000/v1/chat/completions/') -Message 'ResolveEndpoint full /chat/completions URL'

    # _AiPshellIsLocalUrl tests
    Assert-True (_AiPshellIsLocalUrl -Url 'http://localhost:11434/v1') 'IsLocalUrl localhost'
    Assert-True (_AiPshellIsLocalUrl -Url 'http://127.0.0.1:4000/v1') 'IsLocalUrl 127.0.0.1'
    Assert-True (_AiPshellIsLocalUrl -Url 'http://[::1]:8080/v1') 'IsLocalUrl ::1'
    Assert-True (_AiPshellIsLocalUrl -Url 'http://0.0.0.0:8080/v1') 'IsLocalUrl 0.0.0.0'
    Assert-True (-not (_AiPshellIsLocalUrl -Url 'https://openrouter.ai/api/v1')) 'IsLocalUrl openrouter.ai is false'

    # _AiPshellCleanCommand tests
    $bt = [char]96
    $fencedPs = "$bt$bt$bt" + "powershell`nGet-ChildItem -Recurse`n" + "$bt$bt$bt"
    Assert-Equal -Expected 'Get-ChildItem -Recurse' -Actual (_AiPshellCleanCommand -Text $fencedPs) -Message 'CleanCommand strips powershell fence'

    $fencedPlain = "$bt$bt$bt`nGet-Process | Sort-Object CPU -Descending`n$bt$bt$bt"
    Assert-Equal -Expected 'Get-Process | Sort-Object CPU -Descending' -Actual (_AiPshellCleanCommand -Text $fencedPlain) -Message 'CleanCommand strips plain fence'

    $singleWrapped = "$bt" + "Get-Date" + "$bt"
    Assert-Equal -Expected 'Get-Date' -Actual (_AiPshellCleanCommand -Text $singleWrapped) -Message 'CleanCommand strips single outer backticks'

    $internalBt = 'Write-Output "a' + $bt + 'nb"'
    Assert-Equal -Expected $internalBt -Actual (_AiPshellCleanCommand -Text $internalBt) -Message 'CleanCommand preserves internal PowerShell backtick escapes'

    # _AiPshellMaskSecret tests
    Assert-Equal -Expected '(not set)' -Actual (_AiPshellMaskSecret -Secret '') -Message 'MaskSecret empty'
    Assert-Equal -Expected '****' -Actual (_AiPshellMaskSecret -Secret 'short') -Message 'MaskSecret short'
    Assert-Equal -Expected 'sk-o...6789' -Actual (_AiPshellMaskSecret -Secret 'sk-or-123456789') -Message 'MaskSecret long'

    # _AiPshellGetDefaultSystemPrompt test
    $sysPrompt = _AiPshellGetDefaultSystemPrompt
    $expectedMajor = [string]$PSVersionTable.PSVersion.Major
    Assert-True ($sysPrompt -match [regex]::Escape($expectedMajor)) "DefaultSystemPrompt references PS major version $expectedMajor"

    # 3. Start in-process TcpListener HTTP/1.1 server for end-to-end HTTP and iex/upgrade tests
    $tcpListener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $tcpListener.Start()
    $port = $tcpListener.LocalEndpoint.Port
    $baseMockUrl = "http://127.0.0.1:$port"

    $serverState = [hashtable]::Synchronized(@{
        Listener        = $tcpListener
        Stop            = $false
        Requests        = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
        MainScript      = [System.IO.File]::ReadAllText($mainScriptPath, [System.Text.Encoding]::UTF8)
        InstallScript   = [System.IO.File]::ReadAllText($installScriptPath, [System.Text.Encoding]::UTF8)
        UninstallScript = [System.IO.File]::ReadAllText($uninstallScriptPath, [System.Text.Encoding]::UTF8)
        NextStatusCode  = 200
        NextChatBody    = '{"choices":[{"message":{"content":"```powershell\nGet-ChildItem -Recurse -Filter *.pdf\n```"}}]}'
    })
    $global:AiPshellTestServerState = $serverState

    $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('ServerState', $serverState)

    $psWorker = [System.Management.Automation.PowerShell]::Create()
    $psWorker.Runspace = $runspace
    $null = $psWorker.AddScript({
        $lst = $ServerState.Listener
        while (-not $ServerState.Stop) {
            try {
                $client = $lst.AcceptTcpClient()
            }
            catch {
                break
            }

            $stream = $null
            try {
                $stream = $client.GetStream()
                $buf = New-Object byte[] 4096
                $ms = New-Object System.IO.MemoryStream
                $headerEndIdx = -1

                while ($headerEndIdx -lt 0) {
                    $read = $stream.Read($buf, 0, $buf.Length)
                    if ($read -le 0) {
                        break
                    }
                    $ms.Write($buf, 0, $read)
                    $arr = $ms.ToArray()
                    for ($i = 0; $i -le ($arr.Length - 4); $i++) {
                        if ($arr[$i] -eq 13 -and $arr[$i + 1] -eq 10 -and $arr[$i + 2] -eq 13 -and $arr[$i + 3] -eq 10) {
                            $headerEndIdx = $i
                            break
                        }
                    }
                }

                if ($headerEndIdx -lt 0) {
                    continue
                }

                $allBytes = $ms.ToArray()
                $headerText = [System.Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEndIdx)
                $headerLines = $headerText -split "`r`n"
                $reqParts = $headerLines[0] -split ' '
                $method = $reqParts[0]
                $rawUrl = if ($reqParts.Length -gt 1) { $reqParts[1] } else { '/' }

                $headers = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
                for ($h = 1; $h -lt $headerLines.Length; $h++) {
                    $colonIdx = $headerLines[$h].IndexOf(':')
                    if ($colonIdx -gt 0) {
                        $hName = $headerLines[$h].Substring(0, $colonIdx).Trim()
                        $hVal = $headerLines[$h].Substring($colonIdx + 1).Trim()
                        $headers[$hName] = $hVal
                    }
                }

                if ($headers['Expect'] -and $headers['Expect'] -match '(?i)100-continue') {
                    $contBytes = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n")
                    $stream.Write($contBytes, 0, $contBytes.Length)
                    $stream.Flush()
                }

                $contentLength = 0
                if ($headers['Content-Length']) {
                    $null = [int]::TryParse([string]$headers['Content-Length'], [ref]$contentLength)
                }

                $bodyStart = $headerEndIdx + 4
                $initialBodyLen = $allBytes.Length - $bodyStart
                $bodyMs = New-Object System.IO.MemoryStream
                if ($initialBodyLen -gt 0) {
                    $bodyMs.Write($allBytes, $bodyStart, $initialBodyLen)
                }

                while ($bodyMs.Length -lt $contentLength) {
                    $readMore = $stream.Read($buf, 0, $buf.Length)
                    if ($readMore -le 0) {
                        break
                    }
                    $bodyMs.Write($buf, 0, $readMore)
                }

                $bodyText = ''
                if ($contentLength -gt 0 -and $bodyMs.Length -gt 0) {
                    $takeLen = [Math]::Min([int]$bodyMs.Length, $contentLength)
                    $bodyText = [System.Text.Encoding]::UTF8.GetString($bodyMs.ToArray(), 0, $takeLen)
                }

                $null = $ServerState.Requests.Add(@{
                    Method      = $method
                    RawUrl      = $rawUrl
                    AuthHeader  = $headers['Authorization']
                    ContentType = $headers['Content-Type']
                    BodyText    = $bodyText
                })

                $statusCode = 200
                $contentType = 'text/plain; charset=utf-8'
                $outText = ''

                if ($rawUrl -eq '/v1/chat/completions') {
                    $statusCode = [int]$ServerState.NextStatusCode
                    $contentType = 'application/json; charset=utf-8'
                    $outText = [string]$ServerState.NextChatBody
                }
                elseif ($rawUrl -eq '/ps-assistant.ps1') {
                    $outText = [string]$ServerState.MainScript
                }
                elseif ($rawUrl -eq '/install.ps1') {
                    $outText = [string]$ServerState.InstallScript
                }
                elseif ($rawUrl -eq '/uninstall.ps1') {
                    $outText = [string]$ServerState.UninstallScript
                }
                else {
                    $statusCode = 404
                    $outText = 'Not found'
                }

                $reason = switch ($statusCode) {
                    200 { 'OK' }
                    401 { 'Unauthorized' }
                    404 { 'Not Found' }
                    default { 'Error' }
                }

                $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($outText)
                $respHeader = "HTTP/1.1 $statusCode $reason`r`n" +
                              "Content-Type: $contentType`r`n" +
                              "Content-Length: $($bodyBytes.Length)`r`n" +
                              "Connection: close`r`n`r`n"
                $respHeaderBytes = [System.Text.Encoding]::ASCII.GetBytes($respHeader)
                $stream.Write($respHeaderBytes, 0, $respHeaderBytes.Length)
                $stream.Write($bodyBytes, 0, $bodyBytes.Length)
                $stream.Flush()
            }
            catch {
                # Ignore individual response write errors during teardown
            }
            finally {
                if ($stream) { try { $stream.Dispose() } catch {} }
                if ($client) { try { $client.Close() } catch {} }
            }
        }
    })
    $asyncHandle = $psWorker.BeginInvoke()

    # Probe loopback connectivity; fall back to PowerShell HTTP mocks if sandbox blocks sockets
    $loopbackOk = $false
    $probe = $null
    try {
        $probe = New-Object System.Net.Sockets.TcpClient
        $probe.Connect('127.0.0.1', $port)
        $loopbackOk = $true
    }
    catch {
        $loopbackOk = $false
    }
    finally {
        if ($probe) { try { $probe.Close() } catch {} }
    }

    if (-not $loopbackOk) {
        Write-Host '[INFO] Loopback sockets blocked by sandbox; using in-process HTTP cmdlet mocks'
        $serverState.Stop = $true
        try { $tcpListener.Stop() } catch {}
        $baseMockUrl = 'http://127.0.0.1:18080'
        $usingHttpMock = $true

        function global:_TestMockDispatchHttp {
            param(
                [string]$Uri,
                [string]$Method,
                [hashtable]$Headers,
                $Body,
                [string]$ContentType,
                [System.Management.Automation.PSCmdlet]$CallerCmdlet
            )

            $state = $global:AiPshellTestServerState
            if ($Headers -and $Headers.ContainsKey('Content-Type')) {
                throw 'Content-Type must not be passed in -Headers (incompatible with Windows PowerShell 5.1)'
            }

            $bodyText = ''
            if ($null -ne $Body) {
                if ($Body -is [byte[]]) {
                    $bodyText = [System.Text.Encoding]::UTF8.GetString($Body)
                }
                else {
                    $bodyText = [string]$Body
                }
            }

            $parsedUri = [System.Uri]$Uri
            $rawUrl = $parsedUri.AbsolutePath
            $authHeader = $null
            if ($Headers -and $Headers.ContainsKey('Authorization')) {
                $authHeader = [string]$Headers['Authorization']
            }

            $null = $state.Requests.Add(@{
                Method      = $(if ($Method) { $Method.ToUpperInvariant() } else { 'GET' })
                RawUrl      = $rawUrl
                AuthHeader  = $authHeader
                ContentType = $ContentType
                BodyText    = $bodyText
            })

            if ($rawUrl -eq '/v1/chat/completions') {
                $statusCode = [int]$state.NextStatusCode
                $respText = [string]$state.NextChatBody
                if ($statusCode -ge 400) {
                    $webEx = New-Object System.Net.WebException("Response status code does not indicate success: $statusCode")
                    $errRec = New-Object System.Management.Automation.ErrorRecord($webEx, 'HttpMockError', [System.Management.Automation.ErrorCategory]::InvalidOperation, $Uri)
                    $errRec.ErrorDetails = New-Object System.Management.Automation.ErrorDetails($respText)
                    $CallerCmdlet.ThrowTerminatingError($errRec)
                }
                return [PSCustomObject]@{
                    IsJson = $true
                    Text   = $respText
                }
            }
            elseif ($rawUrl -eq '/ps-assistant.ps1') {
                return [PSCustomObject]@{ IsJson = $false; Text = [string]$state.MainScript }
            }
            elseif ($rawUrl -eq '/install.ps1') {
                return [PSCustomObject]@{ IsJson = $false; Text = [string]$state.InstallScript }
            }
            elseif ($rawUrl -eq '/uninstall.ps1') {
                return [PSCustomObject]@{ IsJson = $false; Text = [string]$state.UninstallScript }
            }

            $notFoundEx = New-Object System.Net.WebException('The remote server returned an error: (404) Not Found.')
            $nfRec = New-Object System.Management.Automation.ErrorRecord($notFoundEx, 'HttpMock404', [System.Management.Automation.ErrorCategory]::ObjectNotFound, $Uri)
            $CallerCmdlet.ThrowTerminatingError($nfRec)
        }

        function global:Invoke-RestMethod {
            [CmdletBinding()]
            param(
                [string]$Uri,
                [string]$Method = 'Get',
                [hashtable]$Headers,
                $Body,
                [string]$ContentType,
                [int]$TimeoutSec
            )
            $res = _TestMockDispatchHttp -Uri $Uri -Method $Method -Headers $Headers -Body $Body -ContentType $ContentType -CallerCmdlet $PSCmdlet
            if ($res.IsJson) {
                return ($res.Text | ConvertFrom-Json)
            }
            return $res.Text
        }

        function global:Invoke-WebRequest {
            [CmdletBinding()]
            param(
                [string]$Uri,
                [string]$Method = 'Get',
                [hashtable]$Headers,
                $Body,
                [string]$ContentType,
                [int]$TimeoutSec,
                [string]$OutFile,
                [switch]$UseBasicParsing
            )
            $res = _TestMockDispatchHttp -Uri $Uri -Method $Method -Headers $Headers -Body $Body -ContentType $ContentType -CallerCmdlet $PSCmdlet
            if ($OutFile) {
                [System.IO.File]::WriteAllText($OutFile, $res.Text, (New-Object System.Text.UTF8Encoding($false)))
                return
            }
            return [PSCustomObject]@{
                StatusCode = 200
                Content    = $res.Text
            }
        }
    }

    # 3a. Authenticated request with Unicode prompt (OpenRouter/LiteLLM style)
    $env:AI_PSHELL_BASE_URL = "$baseMockUrl/v1"
    $env:AI_PSHELL_API_KEY = 'sk-test-123456789'
    $env:AI_PSHELL_MODEL = 'test/model-v1'
    $env:AI_PSHELL_TIMEOUT = '15'
    $env:AI_PSHELL_SYSTEM_PROMPT = ''

    $unicodePrompt = 'list files matching caf' + [char]0x00E9
    $resultCmd = /ai $unicodePrompt
    Assert-Equal -Expected 'Get-ChildItem -Recurse -Filter *.pdf' -Actual $resultCmd -Message 'Authenticated /ai cleans fenced response'

    $req1 = $serverState.Requests[$serverState.Requests.Count - 1]
    Assert-Equal -Expected 'POST' -Actual $req1.Method -Message 'Chat request used POST'
    Assert-Equal -Expected '/v1/chat/completions' -Actual $req1.RawUrl -Message 'Chat request hit /v1/chat/completions'
    Assert-Equal -Expected 'Bearer sk-test-123456789' -Actual $req1.AuthHeader -Message 'Chat request sent Bearer token'
    Assert-True ($req1.ContentType -match 'application/json') 'Chat request sent application/json Content-Type'
    $parsedPayload = $req1.BodyText | ConvertFrom-Json
    Assert-Equal -Expected 'test/model-v1' -Actual $parsedPayload.model -Message 'Payload included configured model'
    Assert-Equal -Expected $unicodePrompt -Actual $parsedPayload.messages[1].content -Message 'Payload preserved UTF-8 Unicode prompt'

    # 3b. Unauthenticated local request (Ollama style)
    $env:AI_PSHELL_API_KEY = ''
    $serverState.NextChatBody = '{"choices":[{"message":{"content":"Get-Process"}}]}'
    $ollamaResult = /ai 'show processes'
    Assert-Equal -Expected 'Get-Process' -Actual $ollamaResult -Message 'Local endpoint succeeds without API key'
    $req2 = $serverState.Requests[$serverState.Requests.Count - 1]
    Assert-True ([string]::IsNullOrEmpty($req2.AuthHeader)) 'Local request without API key omits Authorization header'

    # 3c. Missing API key against remote endpoint fails fast
    $env:AI_PSHELL_BASE_URL = 'https://openrouter.ai/api/v1'
    $env:AI_PSHELL_API_KEY = ''
    $remoteErr = ''
    try {
        $null = _AiPshellInvokeCompletion -Prompt 'list files'
    }
    catch {
        $remoteErr = $_.Exception.Message
    }
    Assert-True ($remoteErr -match 'AI_PSHELL_API_KEY') 'Remote endpoint without API key throws AI_PSHELL_API_KEY error'

    # 3d. HTTP 401 error formatting
    $env:AI_PSHELL_BASE_URL = "$baseMockUrl/v1"
    $env:AI_PSHELL_API_KEY = 'bad-key'
    $serverState.NextStatusCode = 401
    $serverState.NextChatBody = '{"error":{"message":"Invalid API key"}}'
    $http401Err = ''
    try {
        $null = _AiPshellInvokeCompletion -Prompt 'list files'
    }
    catch {
        $http401Err = $_.Exception.Message
    }
    Assert-True ($http401Err -match 'Invalid API key') 'HTTP 401 JSON error message surfaced cleanly'
    $serverState.NextStatusCode = 200

    # 3e. Management commands: --help, bare /ai, --version, --status
    $helpOut = (/ai --help) -join "`n"
    foreach ($v in $envVarNames) {
        Assert-True ($helpOut -match [regex]::Escape($v)) "Help documents env var $v"
    }
    $bareOut = (/ai) -join "`n"
    Assert-True ($bareOut -match 'AI_PSHELL_API_KEY') 'Bare /ai prints help'
    $verOut = /ai --version
    Assert-Equal -Expected 'ps-assistant 0.1.0' -Actual $verOut -Message '/ai --version output'
    $statusOut = (/ai --status) -join "`n"
    Assert-True ($statusOut -match 'test/model-v1') '/ai --status shows model'
    Assert-True ($statusOut -notmatch 'sk-test-123456789') '/ai --status does not leak raw API key'

    # 4. End-to-end iex install, idempotency, upgrade, and uninstall tests (isolated temp paths)
    $mockInstallDir = Join-Path $tempRoot 'installed'
    $mockProfile51 = Join-Path $tempRoot 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1'
    $mockProfile7 = Join-Path $tempRoot 'PowerShell\Microsoft.PowerShell_profile.ps1'
    $null = New-Item -ItemType Directory -Path (Split-Path $mockProfile51 -Parent) -Force
    $null = New-Item -ItemType Directory -Path (Split-Path $mockProfile7 -Parent) -Force
    [System.IO.File]::WriteAllText($mockProfile51, "# user ps51 line`r`n", (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText($mockProfile7, "# user ps7 line`r`n", (New-Object System.Text.UTF8Encoding($false)))

    $env:AI_PSHELL_INSTALL_URL = $baseMockUrl
    $env:AI_PSHELL_INSTALL_DIR = $mockInstallDir

    $fetchedInstall = Invoke-RestMethod -Uri "$baseMockUrl/install.ps1" -Method Get
    $esc51 = $mockProfile51.Replace("'", "''")
    $esc7 = $mockProfile7.Replace("'", "''")
    $null = Invoke-Expression "& { $fetchedInstall } -ProfilePaths @('$esc51', '$esc7')"

    $installedMain = Join-Path $mockInstallDir 'ps-assistant.ps1'
    $installedUninstall = Join-Path $mockInstallDir 'uninstall.ps1'
    Assert-True (Test-Path -LiteralPath $installedMain) 'iex install wrote ps-assistant.ps1'
    Assert-True (Test-Path -LiteralPath $installedUninstall) 'iex install wrote uninstall.ps1'

    $p51Text = [System.IO.File]::ReadAllText($mockProfile51, [System.Text.Encoding]::UTF8)
    $p7Text = [System.IO.File]::ReadAllText($mockProfile7, [System.Text.Encoding]::UTF8)
    Assert-True ($p51Text -match '# user ps51 line' -and $p51Text -match '# >>> ps-assistant >>>') 'PS 5.1 profile has marker and preserves user lines'
    Assert-True ($p7Text -match '# user ps7 line' -and $p7Text -match '# >>> ps-assistant >>>') 'PS 7 profile has marker and preserves user lines'

    # Idempotency check
    $null = Invoke-Expression "& { $fetchedInstall } -ProfilePaths @('$esc51', '$esc7')"
    $p51Text2 = [System.IO.File]::ReadAllText($mockProfile51, [System.Text.Encoding]::UTF8)
    $markerMatches = [regex]::Matches($p51Text2, '# >>> ps-assistant >>>')
    Assert-Equal -Expected 1 -Actual $markerMatches.Count -Message 'Second install is idempotent (single marker block)'

    # Upgrade check
    $serverState.MainScript = $serverState.MainScript.Replace("return '0.1.0'", "return '9.9.9'")
    $upgradeOut = (/ai --upgrade) -join "`n"
    Assert-True ($upgradeOut -match '9\.9\.9') '/ai --upgrade reports upgraded version 9.9.9'
    Assert-Equal -Expected 'ps-assistant 9.9.9' -Actual (/ai --version) -Message '/ai --version after upgrade is 9.9.9'

    # /ai --uninstall check (override _AiPshellGetTargetProfiles to protect real user profiles)
    $testProfiles = @($mockProfile51, $mockProfile7)
    function global:_AiPshellGetTargetProfiles { return $testProfiles }
    $uninstallOut = (/ai --uninstall) -join "`n"
    Assert-True ($uninstallOut -match 'Uninstalled ps-assistant') '/ai --uninstall printed confirmation'
    Assert-True (-not (Test-Path -LiteralPath $mockInstallDir)) '/ai --uninstall removed install dir'

    $p51After = [System.IO.File]::ReadAllText($mockProfile51, [System.Text.Encoding]::UTF8)
    $p7After = [System.IO.File]::ReadAllText($mockProfile7, [System.Text.Encoding]::UTF8)
    Assert-True ($p51After -match '# user ps51 line' -and $p51After -notmatch '# >>> ps-assistant >>>') 'PS 5.1 profile cleaned while preserving user lines'
    Assert-True ($p7After -match '# user ps7 line' -and $p7After -notmatch '# >>> ps-assistant >>>') 'PS 7 profile cleaned while preserving user lines'
    Assert-True ($null -eq (Get-Command '/ai' -ErrorAction SilentlyContinue)) '/ai --uninstall removed /ai command from session'

    # Standalone uninstall.ps1 check
    $null = Invoke-Expression "& { $fetchedInstall } -ProfilePaths @('$esc51', '$esc7')"
    Assert-True (Test-Path -LiteralPath $mockInstallDir) 'Re-installed before standalone uninstall.ps1 test'
    $null = & $uninstallScriptPath -InstallDir $mockInstallDir -ProfilePaths @($mockProfile51, $mockProfile7)
    Assert-True (-not (Test-Path -LiteralPath $mockInstallDir)) 'Standalone uninstall.ps1 removed install dir'
    $p51Standalone = [System.IO.File]::ReadAllText($mockProfile51, [System.Text.Encoding]::UTF8)
    Assert-True ($p51Standalone -match '# user ps51 line' -and $p51Standalone -notmatch '# >>> ps-assistant >>>') 'Standalone uninstall.ps1 cleaned profile'

    # 5. PSReadLine key handler check
    Import-Module PSReadLine -ErrorAction Stop
    . $mainScriptPath
    $enterHandler = Get-PSReadLineKeyHandler -Bound -ErrorAction SilentlyContinue | Where-Object { $_.Key -eq 'Enter' } | Select-Object -First 1
    Assert-True ($null -ne $enterHandler) 'PSReadLine Enter handler is bound'
    $isAiHandler = ($enterHandler.Function -eq 'AiPshellEnter') -or ($enterHandler.Description -like '*AiPshell*') -or ($enterHandler.Description -like '*Intercept /ai*')
    Assert-True $isAiHandler 'PSReadLine Enter handler is registered by ps-assistant'

    _AiPshellUnregisterKeyHandler
    $restoredHandler = Get-PSReadLineKeyHandler -Bound -ErrorAction SilentlyContinue | Where-Object { $_.Key -eq 'Enter' } | Select-Object -First 1
    Assert-True ($null -ne $restoredHandler -and $restoredHandler.Function -eq 'AcceptLine') 'Unregister restores PSReadLine Enter to AcceptLine'
}
finally {
    if ($usingHttpMock) {
        Remove-Item -Path 'Function:\global:Invoke-RestMethod' -ErrorAction SilentlyContinue
        Remove-Item -Path 'Function:\global:Invoke-WebRequest' -ErrorAction SilentlyContinue
        Remove-Item -Path 'Function:\global:_TestMockDispatchHttp' -ErrorAction SilentlyContinue
    }
    Remove-Variable -Name 'AiPshellTestServerState' -Scope Global -ErrorAction SilentlyContinue

    if ($serverState) {
        $serverState.Stop = $true
    }
    if ($tcpListener) {
        try { $tcpListener.Stop() } catch {}
    }
    if ($psWorker) {
        try { $psWorker.Dispose() } catch {}
    }
    if ($runspace) {
        try { $runspace.Close() } catch {}
        try { $runspace.Dispose() } catch {}
    }

    foreach ($name in $envVarNames) {
        [Environment]::SetEnvironmentVariable($name, $savedEnv[$name], 'Process')
    }

    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host ("Summary: {0} passed, {1} failed." -f $script:Passed, $script:Failed)
if ($script:Failed -gt 0) {
    exit 1
}
exit 0
