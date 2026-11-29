# ps-assistant: PowerShell /ai meta-command (compatible with PowerShell 5.1 and 7.x)
# Configured exclusively through AI_PSHELL_* environment variables.

function global:_AiPshellGetVersion {
    return '0.1.0'
}

function global:_AiPshellEnableTls12 {
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        try {
            $tls12 = [Net.SecurityProtocolType]::Tls12
            if (([Net.ServicePointManager]::SecurityProtocol -band $tls12) -eq 0) {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor $tls12
            }
        }
        catch {
            # Ignore if platform restricts SecurityProtocol mutation
        }
    }
}

function global:_AiPshellIsWindowsPlatform {
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        return $true
    }
    return [bool]$IsWindows
}

function global:_AiPshellGetConfig {
    $baseUrl = 'https://openrouter.ai/api/v1'
    if (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_BASE_URL)) {
        $baseUrl = $env:AI_PSHELL_BASE_URL.Trim()
    }

    $model = 'google/gemini-2.5-flash'
    if (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_MODEL)) {
        $model = $env:AI_PSHELL_MODEL.Trim()
    }

    $timeout = 30
    if (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_TIMEOUT)) {
        $parsedTimeout = 0
        if ([int]::TryParse($env:AI_PSHELL_TIMEOUT.Trim(), [ref]$parsedTimeout) -and $parsedTimeout -gt 0) {
            $timeout = $parsedTimeout
        }
    }

    $systemPrompt = $null
    if (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_SYSTEM_PROMPT)) {
        $systemPrompt = $env:AI_PSHELL_SYSTEM_PROMPT.Trim()
    }

    $installUrl = 'https://raw.githubusercontent.com/andrey-savov/ps-assistant/main'
    if (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_INSTALL_URL)) {
        $installUrl = $env:AI_PSHELL_INSTALL_URL.Trim()
    }

    $installDir = Join-Path $HOME '.ps-assistant'
    if (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_INSTALL_DIR)) {
        $installDir = $env:AI_PSHELL_INSTALL_DIR.Trim()
    }

    $apiKey = ''
    if (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_API_KEY)) {
        $apiKey = $env:AI_PSHELL_API_KEY.Trim()
    }

    return [PSCustomObject]@{
        ApiKey       = $apiKey
        BaseUrl      = $baseUrl
        Model        = $model
        Timeout      = $timeout
        SystemPrompt = $systemPrompt
        InstallUrl   = $installUrl
        InstallDir   = $installDir
    }
}

function global:_AiPshellIsLocalUrl {
    param([string]$Url)

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return $false
    }

    try {
        $uri = [System.Uri]$Url
        if ($uri.IsLoopback) {
            return $true
        }
        $urlHost = $uri.Host.Trim('[', ']').ToLowerInvariant()
        return ($urlHost -eq 'localhost' -or $urlHost -eq '127.0.0.1' -or $urlHost -eq '::1' -or $urlHost -eq '0.0.0.0')
    }
    catch {
        return $false
    }
}

function global:_AiPshellResolveEndpoint {
    param([string]$BaseUrl)

    if ([string]::IsNullOrWhiteSpace($BaseUrl)) {
        $BaseUrl = 'https://openrouter.ai/api/v1'
    }

    $clean = $BaseUrl.Trim().TrimEnd('/')
    if ($clean -match '(?i)/chat/completions$') {
        return $clean
    }
    if ($clean -match '(?i)^https?://openrouter\.ai$') {
        return "$clean/api/v1/chat/completions"
    }
    return "$clean/chat/completions"
}

function global:_AiPshellGetDefaultSystemPrompt {
    $ver = $PSVersionTable.PSVersion
    $major = $ver.Major
    $minor = $ver.Minor
    if ($major -lt 6) {
        $psName = "Windows PowerShell $major.$minor"
    }
    else {
        $psName = "PowerShell $major.$minor"
    }

    $osDesc = 'Windows'
    if (-not (_AiPshellIsWindowsPlatform)) {
        if ($PSVersionTable.OS) {
            $osDesc = $PSVersionTable.OS
        }
        else {
            $osDesc = 'non-Windows'
        }
    }
    else {
        try {
            $osDesc = [System.Environment]::OSVersion.VersionString
        }
        catch {
            $osDesc = 'Windows'
        }
    }

    return "You are a $psName expert on $osDesc. Return ONLY the raw, executable PowerShell command compatible with $psName to accomplish the user's request. No markdown, no code fences, no backticks wrapping the command, and no explanations."
}

function global:_AiPshellCleanCommand {
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return ''
    }

    $cleaned = $Text.Trim()

    # Strip outer markdown code fence (```powershell ... ``` or ``` ... ```)
    if ($cleaned -match '(?s)^```(?:powershell|pwsh|ps1|ps)?\s*\r?\n?(.*?)\r?\n?```$') {
        $cleaned = $matches[1].Trim()
    }

    # Strip single outer backticks only if there are no internal backticks
    if ($cleaned.Length -ge 2 -and $cleaned.StartsWith('`') -and $cleaned.EndsWith('`')) {
        $inner = $cleaned.Substring(1, $cleaned.Length - 2)
        if ($inner.IndexOf([char]96) -eq -1) {
            $cleaned = $inner.Trim()
        }
    }

    return $cleaned
}

function global:_AiPshellMaskSecret {
    param([string]$Secret)

    if ([string]::IsNullOrWhiteSpace($Secret)) {
        return '(not set)'
    }
    $trimmed = $Secret.Trim()
    if ($trimmed.Length -le 8) {
        return '****'
    }
    return $trimmed.Substring(0, 4) + '...' + $trimmed.Substring($trimmed.Length - 4)
}

function global:_AiPshellFormatHttpError {
    param($ErrorRecord)

    $rawBody = $null
    if ($ErrorRecord.ErrorDetails -and -not [string]::IsNullOrWhiteSpace($ErrorRecord.ErrorDetails.Message)) {
        $rawBody = $ErrorRecord.ErrorDetails.Message
    }
    elseif ($ErrorRecord.Exception -and $ErrorRecord.Exception.Response) {
        try {
            $resp = $ErrorRecord.Exception.Response
            $stream = $resp.GetResponseStream()
            if ($stream) {
                $reader = New-Object System.IO.StreamReader($stream)
                $rawBody = $reader.ReadToEnd()
                $reader.Dispose()
            }
        }
        catch {
            $rawBody = $null
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($rawBody)) {
        try {
            $jsonErr = $rawBody | ConvertFrom-Json
            if ($jsonErr -and $jsonErr.error -and $jsonErr.error.message) {
                return "AI API error: $($jsonErr.error.message)"
            }
            if ($jsonErr -and $jsonErr.message) {
                return "AI API error: $($jsonErr.message)"
            }
        }
        catch {
            # Not JSON, fall back to raw body snippet
        }
        return "AI API error: $rawBody"
    }

    if ($ErrorRecord.Exception -and $ErrorRecord.Exception.Message) {
        return "AI request failed: $($ErrorRecord.Exception.Message)"
    }
    return "AI request failed: $ErrorRecord"
}

function global:_AiPshellInvokeCompletion {
    param([Parameter(Mandatory = $true)][string]$Prompt)

    $cfg = _AiPshellGetConfig
    $endpoint = _AiPshellResolveEndpoint -BaseUrl $cfg.BaseUrl
    $isLocal = _AiPshellIsLocalUrl -Url $endpoint

    if ([string]::IsNullOrWhiteSpace($cfg.ApiKey) -and -not $isLocal) {
        throw "AI_PSHELL_API_KEY is not set. Set `$env:AI_PSHELL_API_KEY (not required for local endpoints like Ollama at http://localhost:11434/v1). Run '/ai --help' for details."
    }

    $headers = @{}
    if (-not [string]::IsNullOrWhiteSpace($cfg.ApiKey)) {
        $headers['Authorization'] = "Bearer $($cfg.ApiKey)"
    }

    $sysPrompt = if ($cfg.SystemPrompt) { $cfg.SystemPrompt } else { _AiPshellGetDefaultSystemPrompt }

    $payload = @{
        model       = $cfg.Model
        temperature = 0
        messages    = @(
            @{
                role    = 'system'
                content = $sysPrompt
            },
            @{
                role    = 'user'
                content = $Prompt
            }
        )
    }

    $bodyJson = $payload | ConvertTo-Json -Depth 5
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyJson)

    _AiPshellEnableTls12

    try {
        $response = Invoke-RestMethod `
            -Uri $endpoint `
            -Method Post `
            -Headers $headers `
            -Body $bodyBytes `
            -ContentType 'application/json; charset=utf-8' `
            -TimeoutSec $cfg.Timeout
    }
    catch {
        $msg = _AiPshellFormatHttpError -ErrorRecord $_
        throw $msg
    }

    $choices = @($response.choices)
    if ($choices.Count -eq 0 -or -not $choices[0] -or -not $choices[0].message) {
        throw 'AI API returned no completion choices.'
    }

    $rawContent = [string]$choices[0].message.content
    $cmd = _AiPshellCleanCommand -Text $rawContent
    if ([string]::IsNullOrWhiteSpace($cmd)) {
        throw 'AI API returned an empty command.'
    }

    return $cmd
}

function global:_AiPshellParseLine {
    param([string]$Line)

    if ([string]::IsNullOrWhiteSpace($Line)) {
        return $null
    }

    if ($Line -notmatch '^\s*/ai(?:\s+(.*))?$') {
        return $null
    }

    $rest = ''
    if ($matches.Count -gt 1 -and $null -ne $matches[1]) {
        $rest = $matches[1].Trim()
    }

    if ([string]::IsNullOrWhiteSpace($rest)) {
        return [PSCustomObject]@{
            Kind   = 'Command'
            Flag   = '--help'
            Prompt = ''
        }
    }

    if ($rest -match '^(?i)(--help|-h|-\?|--version|-v|--status|--upgrade|--uninstall)(?:\s+.*)?$') {
        return [PSCustomObject]@{
            Kind   = 'Command'
            Flag   = $matches[1].ToLowerInvariant()
            Prompt = ''
        }
    }

    $promptText = $rest
    if ($rest -match '^"((?:[^"\\]|\\.)*)"$') {
        $promptText = $matches[1].Replace('\"', '"')
    }
    elseif ($rest -match "^'((?:[^']|'')*)'$") {
        $promptText = $matches[1].Replace("''", "'")
    }

    return [PSCustomObject]@{
        Kind   = 'Prompt'
        Flag   = ''
        Prompt = $promptText
    }
}

function global:_AiPshellGetTargetProfiles {
    $candidates = New-Object System.Collections.Generic.List[string]

    if ($PROFILE) {
        $currentProfile = $null
        if ($PROFILE.CurrentUserCurrentHost) {
            $currentProfile = [string]$PROFILE.CurrentUserCurrentHost
        }
        else {
            $currentProfile = [string]$PROFILE
        }
        if (-not [string]::IsNullOrWhiteSpace($currentProfile)) {
            $candidates.Add($currentProfile)
        }
    }

    if (_AiPshellIsWindowsPlatform) {
        $docs = $null
        try {
            $docs = [Environment]::GetFolderPath('MyDocuments')
        }
        catch {
            $docs = $null
        }
        if ([string]::IsNullOrWhiteSpace($docs)) {
            $docs = Join-Path $HOME 'Documents'
        }

        $ps51Profile = Join-Path (Join-Path $docs 'WindowsPowerShell') 'Microsoft.PowerShell_profile.ps1'
        $ps7Profile = Join-Path (Join-Path $docs 'PowerShell') 'Microsoft.PowerShell_profile.ps1'

        $hasPs51 = ($PSVersionTable.PSVersion.Major -lt 6) -or (Test-Path $ps51Profile) -or (Test-Path (Split-Path $ps51Profile -Parent)) -or ($null -ne (Get-Command 'powershell.exe' -ErrorAction SilentlyContinue))
        $hasPs7 = ($PSVersionTable.PSVersion.Major -ge 6) -or (Test-Path $ps7Profile) -or (Test-Path (Split-Path $ps7Profile -Parent)) -or ($null -ne (Get-Command 'pwsh.exe' -ErrorAction SilentlyContinue)) -or ($null -ne (Get-Command 'pwsh' -ErrorAction SilentlyContinue))

        if ($hasPs51) {
            $candidates.Add($ps51Profile)
        }
        if ($hasPs7) {
            $candidates.Add($ps7Profile)
        }
    }

    $seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($p in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($p) -and $seen.Add($p)) {
            $result.Add($p)
        }
    }
    return $result.ToArray()
}

function global:_AiPshellRemoveProfileMarkerBlock {
    param([string]$ProfilePath)

    if ([string]::IsNullOrWhiteSpace($ProfilePath) -or -not (Test-Path -LiteralPath $ProfilePath)) {
        return $false
    }

    $content = [System.IO.File]::ReadAllText($ProfilePath, [System.Text.Encoding]::UTF8)
    $pattern = '(?ms)(\r?\n)*# >>> ps-assistant >>>.*?# <<< ps-assistant <<<(\r?\n)*'
    if ($content -notmatch $pattern) {
        return $false
    }

    $updated = [System.Text.RegularExpressions.Regex]::Replace($content, $pattern, "`r`n")
    $updated = $updated.Trim()
    if ([string]::IsNullOrEmpty($updated)) {
        [System.IO.File]::WriteAllText($ProfilePath, '', (New-Object System.Text.UTF8Encoding($false)))
    }
    else {
        [System.IO.File]::WriteAllText($ProfilePath, ($updated + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
    }
    return $true
}

function global:_AiPshellShowHelp {
    $ver = _AiPshellGetVersion
    $helpText = @"
ps-assistant v$ver - PowerShell /ai command generator (PS 5.1 & 7.x)

USAGE:
  /ai "<natural language prompt>"    Generate a command into the editable prompt buffer
  /ai <natural language prompt>      Unquoted prompt also works

MANAGEMENT FLAGS:
  /ai --help, -h, -?                 Show this help (also shown on bare /ai)
  /ai --status                       Show current configuration and PSReadLine hook status
  /ai --upgrade                      Download and reload the latest ps-assistant.ps1
  /ai --uninstall                    Remove profile hooks, install folder, and session commands
  /ai --version, -v                  Show installed version

ENVIRONMENT VARIABLES (sole configuration mechanism):
  AI_PSHELL_API_KEY        API key for Bearer auth (required for remote endpoints;
                           optional for localhost/127.0.0.1/::1/0.0.0.0 such as Ollama)
  AI_PSHELL_BASE_URL       Chat Completions base or full URL
                           Default: https://openrouter.ai/api/v1
  AI_PSHELL_MODEL          Model identifier passed in the request payload
                           Default: google/gemini-2.5-flash
  AI_PSHELL_TIMEOUT        HTTP request timeout in seconds (positive integer)
                           Default: 30
  AI_PSHELL_SYSTEM_PROMPT  Override the auto-generated PowerShell version system prompt
  AI_PSHELL_INSTALL_URL    Base raw URL used by iex install and /ai --upgrade
                           Default: https://raw.githubusercontent.com/andrey-savov/ps-assistant/main
  AI_PSHELL_INSTALL_DIR    Directory where ps-assistant scripts are installed
                           Default: ~/.ps-assistant

PROVIDER EXAMPLES:
  # OpenRouter (default base URL)
  `$env:AI_PSHELL_API_KEY = "sk-or-..."
  `$env:AI_PSHELL_MODEL   = "google/gemini-2.5-flash"

  # LiteLLM proxy
  `$env:AI_PSHELL_BASE_URL = "http://localhost:4000/v1"
  `$env:AI_PSHELL_API_KEY  = "sk-litellm-..."
  `$env:AI_PSHELL_MODEL    = "gpt-4o-mini"

  # Ollama (local, no API key needed)
  `$env:AI_PSHELL_BASE_URL = "http://localhost:11434/v1"
  `$env:AI_PSHELL_MODEL    = "qwen2.5-coder:7b"

  # Persist across sessions on Windows:
  [Environment]::SetEnvironmentVariable("AI_PSHELL_API_KEY", "sk-or-...", "User")

INSTALL / UPGRADE / UNINSTALL:
  Install via iex:   irm https://raw.githubusercontent.com/andrey-savov/ps-assistant/main/install.ps1 | iex
  Upgrade in place:  /ai --upgrade
  Uninstall:         /ai --uninstall
  Remote uninstall:  irm https://raw.githubusercontent.com/andrey-savov/ps-assistant/main/uninstall.ps1 | iex
"@
    Write-Output $helpText
}

function global:_AiPshellShowStatus {
    $cfg = _AiPshellGetConfig
    $endpoint = _AiPshellResolveEndpoint -BaseUrl $cfg.BaseUrl
    $isLocal = _AiPshellIsLocalUrl -Url $endpoint
    $maskedKey = _AiPshellMaskSecret -Secret $cfg.ApiKey

    $hookStatus = 'Not active (PSReadLine not loaded)'
    $psrlMod = Get-Module -Name PSReadLine -ErrorAction SilentlyContinue
    if ($psrlMod) {
        try {
            $enterBinding = Get-PSReadLineKeyHandler -Bound -ErrorAction SilentlyContinue | Where-Object { $_.Key -eq 'Enter' } | Select-Object -First 1
            if ($enterBinding -and $enterBinding.Function -eq 'AiPshellEnter') {
                $hookStatus = 'Active (PSReadLine Enter -> AiPshellEnter)'
            }
            elseif ($enterBinding -and $enterBinding.Description -like '*AiPshell*' -or ($enterBinding.Function -and $enterBinding.Function -like '*AiPshell*')) {
                $hookStatus = 'Active (PSReadLine Enter hook)'
            }
            else {
                $hookStatus = 'PSReadLine loaded, Enter hook not bound (fallback output mode)'
            }
        }
        catch {
            $hookStatus = 'PSReadLine loaded'
        }
    }

    $psInfo = "$($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion)"
    $lines = @(
        "ps-assistant version : $(_AiPshellGetVersion)"
        "PowerShell           : $psInfo"
        "PSReadLine hook      : $hookStatus"
        "Install dir          : $($cfg.InstallDir)"
        "Install URL          : $($cfg.InstallUrl)"
        "Resolved endpoint    : $endpoint (local=$isLocal)"
        "Model                : $($cfg.Model)"
        "Timeout (sec)        : $($cfg.Timeout)"
        "API key              : $maskedKey"
        "Custom system prompt : $(if ($cfg.SystemPrompt) { 'Yes' } else { 'No (auto-detected)' })"
    )
    Write-Output ($lines -join [Environment]::NewLine)
}

function global:_AiPshellInvokeUpgrade {
    $cfg = _AiPshellGetConfig
    $oldVer = _AiPshellGetVersion
    $baseInstallUrl = $cfg.InstallUrl.TrimEnd('/')
    $mainUrl = "$baseInstallUrl/ps-assistant.ps1"
    $uninstallUrl = "$baseInstallUrl/uninstall.ps1"

    _AiPshellEnableTls12

    $tempMain = [System.IO.Path]::GetTempFileName()
    $tempUninstall = [System.IO.Path]::GetTempFileName()

    try {
        try {
            Invoke-WebRequest -Uri $mainUrl -OutFile $tempMain -UseBasicParsing -TimeoutSec $cfg.Timeout
        }
        catch {
            throw "Failed to download '$mainUrl': $($_.Exception.Message)"
        }

        $content = [System.IO.File]::ReadAllText($tempMain, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($content)) {
            throw "Downloaded '$mainUrl' was empty."
        }

        $tokens = $null
        $parseErrors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseInput($content, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors -and $parseErrors.Count -gt 0) {
            throw "Downloaded ps-assistant.ps1 failed syntax validation: $($parseErrors[0].Message)"
        }

        if (-not (Test-Path -LiteralPath $cfg.InstallDir)) {
            $null = New-Item -ItemType Directory -Path $cfg.InstallDir -Force
        }

        $destMain = Join-Path $cfg.InstallDir 'ps-assistant.ps1'
        [System.IO.File]::WriteAllText($destMain, $content, (New-Object System.Text.UTF8Encoding($false)))

        try {
            Invoke-WebRequest -Uri $uninstallUrl -OutFile $tempUninstall -UseBasicParsing -TimeoutSec $cfg.Timeout
            $unContent = [System.IO.File]::ReadAllText($tempUninstall, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($unContent)) {
                $destUninstall = Join-Path $cfg.InstallDir 'uninstall.ps1'
                [System.IO.File]::WriteAllText($destUninstall, $unContent, (New-Object System.Text.UTF8Encoding($false)))
            }
        }
        catch {
            # uninstall.ps1 update is best-effort
        }

        . $destMain
        $newVer = _AiPshellGetVersion
        if ($oldVer -eq $newVer) {
            Write-Output "ps-assistant is up to date (v$newVer) at '$destMain'."
        }
        else {
            Write-Output "Upgraded ps-assistant from v$oldVer to v$newVer at '$destMain'."
        }
    }
    finally {
        if (Test-Path -LiteralPath $tempMain) { Remove-Item -LiteralPath $tempMain -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $tempUninstall) { Remove-Item -LiteralPath $tempUninstall -Force -ErrorAction SilentlyContinue }
    }
}

function global:_AiPshellUnregisterKeyHandler {
    $psrlMod = Get-Module -Name PSReadLine -ErrorAction SilentlyContinue
    if (-not $psrlMod) {
        return
    }
    try {
        $type = [Microsoft.PowerShell.PSConsoleReadLine]
        if ($type) {
            Set-PSReadLineKeyHandler -Key Enter -Function AcceptLine -ErrorAction SilentlyContinue
        }
    }
    catch {
        # Ignore if PSReadLine key handler cannot be modified in current host
    }
}

function global:_AiPshellInvokeUninstall {
    $cfg = _AiPshellGetConfig
    $profiles = _AiPshellGetTargetProfiles
    $cleanedProfiles = New-Object System.Collections.Generic.List[string]

    foreach ($p in $profiles) {
        if (_AiPshellRemoveProfileMarkerBlock -ProfilePath $p) {
            $cleanedProfiles.Add($p)
        }
    }

    _AiPshellUnregisterKeyHandler

    $removedDir = $false
    if (Test-Path -LiteralPath $cfg.InstallDir) {
        Remove-Item -LiteralPath $cfg.InstallDir -Recurse -Force
        $removedDir = $true
    }

    Write-Output "Uninstalled ps-assistant:"
    Write-Output "  Install dir removed : $(if ($removedDir) { $cfg.InstallDir } else { '(not present)' })"
    if ($cleanedProfiles.Count -gt 0) {
        Write-Output "  Profiles cleaned    : $($cleanedProfiles -join ', ')"
    }
    else {
        Write-Output "  Profiles cleaned    : (none)"
    }

    # Remove session functions last
    Remove-Item -Path 'Function:\global:/ai' -ErrorAction SilentlyContinue
    Remove-Item -Path 'Function:\/ai' -ErrorAction SilentlyContinue
    Get-ChildItem -Path 'Function:\_AiPshell*' -ErrorAction SilentlyContinue | Remove-Item -ErrorAction SilentlyContinue
}

function global:_AiPshellRegisterKeyHandler {
    $psrlMod = Get-Module -Name PSReadLine -ErrorAction SilentlyContinue
    if (-not $psrlMod) {
        return
    }

    $psrlType = 'Microsoft.PowerShell.PSConsoleReadLine' -as [type]
    if (-not $psrlType) {
        return
    }

    try {
        Set-PSReadLineKeyHandler -Key Enter -BriefDescription 'AiPshellEnter' -Description 'Intercept /ai prompts and inject generated command into the prompt buffer' -ScriptBlock {
            param($key, $arg)

            $line = $null
            $cursor = $null
            [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref]$line, [ref]$cursor)

            $parsed = _AiPshellParseLine -Line $line
            if (-not $parsed -or $parsed.Kind -eq 'Command') {
                [Microsoft.PowerShell.PSConsoleReadLine]::AcceptLine()
                return
            }

            $origLine = $line
            $thinking = '# /ai: thinking...'
            [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $origLine.Length, $thinking)

            try {
                $cmd = _AiPshellInvokeCompletion -Prompt $parsed.Prompt
                [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory($origLine)
                [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $thinking.Length, $cmd)
            }
            catch {
                [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $thinking.Length, $origLine)
                [Console]::WriteLine()
                [Console]::Error.WriteLine("[/ai] $($_.Exception.Message)")
                [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt($null, $null)
            }
        }
    }
    catch {
        # Ignore in non-interactive hosts where Set-PSReadLineKeyHandler is unsupported
    }
}

function global:/ai {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]]$Prompt
    )

    if (-not $Prompt -or $Prompt.Count -eq 0) {
        _AiPshellShowHelp
        return
    }

    $first = $Prompt[0]
    if (-not [string]::IsNullOrWhiteSpace($first)) {
        $flag = $first.Trim().ToLowerInvariant()
        switch ($flag) {
            '--help'      { _AiPshellShowHelp; return }
            '-h'          { _AiPshellShowHelp; return }
            '-?'          { _AiPshellShowHelp; return }
            '--version'   { Write-Output ("ps-assistant " + (_AiPshellGetVersion)); return }
            '-v'          { Write-Output ("ps-assistant " + (_AiPshellGetVersion)); return }
            '--status'    { _AiPshellShowStatus; return }
            '--upgrade'   { _AiPshellInvokeUpgrade; return }
            '--uninstall' { _AiPshellInvokeUninstall; return }
        }
    }

    $query = ($Prompt -join ' ').Trim()
    if ([string]::IsNullOrWhiteSpace($query)) {
        _AiPshellShowHelp
        return
    }

    try {
        $cmd = _AiPshellInvokeCompletion -Prompt $query
        $psrlMod = Get-Module -Name PSReadLine -ErrorAction SilentlyContinue
        if ($psrlMod) {
            try {
                [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory($cmd)
            }
            catch {
                # Ignore if AddToHistory fails in non-interactive host
            }
        }
        Write-Output $cmd
    }
    catch {
        Write-Error $_.Exception.Message
    }
}

_AiPshellRegisterKeyHandler
