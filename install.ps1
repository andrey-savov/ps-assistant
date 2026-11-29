# ps-assistant installer (compatible with PowerShell 5.1 and 7.x)
# Usage:
#   irm https://raw.githubusercontent.com/andrey-savov/ps-assistant/main/install.ps1 | iex
#   .\install.ps1

param(
    [string]$InstallUrl,
    [string]$InstallDir,
    [string[]]$ProfilePaths,
    [switch]$Remote,
    [switch]$NoLoad
)

$ErrorActionPreference = 'Stop'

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

$defaultInstallUrl = 'https://raw.githubusercontent.com/andrey-savov/ps-assistant/main'
$hasExplicitUrl = $PSBoundParameters.ContainsKey('InstallUrl') -and -not [string]::IsNullOrWhiteSpace($InstallUrl)
$hasEnvUrl = -not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_INSTALL_URL)

if ($hasExplicitUrl) {
    $resolvedUrl = $InstallUrl.Trim().TrimEnd('/')
}
elseif ($hasEnvUrl) {
    $resolvedUrl = $env:AI_PSHELL_INSTALL_URL.Trim().TrimEnd('/')
}
else {
    $resolvedUrl = $defaultInstallUrl
}

if (-not [string]::IsNullOrWhiteSpace($InstallDir)) {
    $resolvedDir = $InstallDir.Trim()
}
elseif (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_INSTALL_DIR)) {
    $resolvedDir = $env:AI_PSHELL_INSTALL_DIR.Trim()
}
else {
    $resolvedDir = Join-Path $HOME '.ps-assistant'
}

function _ResolveTargetProfiles {
    param([string[]]$ExplicitPaths)

    if ($ExplicitPaths -and $ExplicitPaths.Count -gt 0) {
        $seenExplicit = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
        $listExplicit = New-Object System.Collections.Generic.List[string]
        foreach ($p in $ExplicitPaths) {
            if (-not [string]::IsNullOrWhiteSpace($p) -and $seenExplicit.Add($p.Trim())) {
                $listExplicit.Add($p.Trim())
            }
        }
        return $listExplicit.ToArray()
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    if ($PROFILE) {
        $curr = if ($PROFILE.CurrentUserCurrentHost) { [string]$PROFILE.CurrentUserCurrentHost } else { [string]$PROFILE }
        if (-not [string]::IsNullOrWhiteSpace($curr)) {
            $candidates.Add($curr)
        }
    }

    $isWin = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
    if ($isWin) {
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

        if ($hasPs51) { $candidates.Add($ps51Profile) }
        if ($hasPs7) { $candidates.Add($ps7Profile) }
    }

    $seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($c in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and $seen.Add($c)) {
            $result.Add($c)
        }
    }
    return $result.ToArray()
}

function _UpsertProfileBlock {
    param(
        [string]$ProfilePath,
        [string]$MainScriptPath
    )

    $parentDir = Split-Path -Path $ProfilePath -Parent
    if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
        $null = New-Item -ItemType Directory -Path $parentDir -Force
    }

    $escapedPath = $MainScriptPath.Replace("'", "''")
    $nl = [Environment]::NewLine
    $block = "# >>> ps-assistant >>>$nl" +
             "if (Test-Path '$escapedPath') { . '$escapedPath' }$nl" +
             "# <<< ps-assistant <<<"

    $existing = ''
    if (Test-Path -LiteralPath $ProfilePath) {
        $existing = [System.IO.File]::ReadAllText($ProfilePath, [System.Text.Encoding]::UTF8)
    }

    $pattern = '(?ms)# >>> ps-assistant >>>.*?# <<< ps-assistant <<<'
    if ($existing -match $pattern) {
        $updated = [System.Text.RegularExpressions.Regex]::Replace($existing, $pattern, $block)
    }
    elseif ([string]::IsNullOrWhiteSpace($existing)) {
        $updated = $block + $nl
    }
    else {
        $trimmed = $existing.TrimEnd("`r", "`n")
        $updated = $trimmed + $nl + $nl + $block + $nl
    }

    [System.IO.File]::WriteAllText($ProfilePath, $updated, (New-Object System.Text.UTF8Encoding($false)))
}

$localMain = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'ps-assistant.ps1' } else { $null }
$localUninstall = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'uninstall.ps1' } else { $null }
$useLocal = (-not $Remote) -and (-not $hasExplicitUrl) -and (-not $hasEnvUrl) -and $localMain -and (Test-Path -LiteralPath $localMain)

$tempMain = [System.IO.Path]::GetTempFileName()
$tempUninstall = [System.IO.Path]::GetTempFileName()

try {
    if ($useLocal) {
        $mainContent = [System.IO.File]::ReadAllText($localMain, [System.Text.Encoding]::UTF8)
        [System.IO.File]::WriteAllText($tempMain, $mainContent, (New-Object System.Text.UTF8Encoding($false)))

        if ($localUninstall -and (Test-Path -LiteralPath $localUninstall)) {
            $unContent = [System.IO.File]::ReadAllText($localUninstall, [System.Text.Encoding]::UTF8)
            [System.IO.File]::WriteAllText($tempUninstall, $unContent, (New-Object System.Text.UTF8Encoding($false)))
        }
    }
    else {
        $mainDownloadUrl = "$resolvedUrl/ps-assistant.ps1"
        $rawMain = Invoke-RestMethod -Uri $mainDownloadUrl -Method Get -TimeoutSec 30
        if ($rawMain -is [byte[]]) {
            $mainContent = [System.Text.Encoding]::UTF8.GetString($rawMain)
        }
        else {
            $mainContent = [string]$rawMain
        }
        if ([string]::IsNullOrWhiteSpace($mainContent)) {
            throw "Downloaded '$mainDownloadUrl' was empty."
        }
        [System.IO.File]::WriteAllText($tempMain, $mainContent, (New-Object System.Text.UTF8Encoding($false)))

        try {
            $unDownloadUrl = "$resolvedUrl/uninstall.ps1"
            $rawUn = Invoke-RestMethod -Uri $unDownloadUrl -Method Get -TimeoutSec 30
            if ($rawUn -is [byte[]]) {
                $unContent = [System.Text.Encoding]::UTF8.GetString($rawUn)
            }
            else {
                $unContent = [string]$rawUn
            }
            if (-not [string]::IsNullOrWhiteSpace($unContent)) {
                [System.IO.File]::WriteAllText($tempUninstall, $unContent, (New-Object System.Text.UTF8Encoding($false)))
            }
        }
        catch {
            # uninstall.ps1 download is best-effort
        }
    }

    $tokens = $null
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseInput($mainContent, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count -gt 0) {
        throw "ps-assistant.ps1 failed syntax validation: $($parseErrors[0].Message)"
    }

    if (-not (Test-Path -LiteralPath $resolvedDir)) {
        $null = New-Item -ItemType Directory -Path $resolvedDir -Force
    }

    $destMain = Join-Path $resolvedDir 'ps-assistant.ps1'
    Copy-Item -LiteralPath $tempMain -Destination $destMain -Force

    if ((Get-Item -LiteralPath $tempUninstall).Length -gt 0) {
        $destUninstall = Join-Path $resolvedDir 'uninstall.ps1'
        Copy-Item -LiteralPath $tempUninstall -Destination $destUninstall -Force
    }
}
finally {
    if (Test-Path -LiteralPath $tempMain) { Remove-Item -LiteralPath $tempMain -Force -ErrorAction SilentlyContinue }
    if (Test-Path -LiteralPath $tempUninstall) { Remove-Item -LiteralPath $tempUninstall -Force -ErrorAction SilentlyContinue }
}

$targetProfiles = _ResolveTargetProfiles -ExplicitPaths $ProfilePaths
foreach ($profilePath in $targetProfiles) {
    _UpsertProfileBlock -ProfilePath $profilePath -MainScriptPath $destMain
}

if (-not $NoLoad) {
    . $destMain
}

Write-Output "Installed ps-assistant:"
Write-Output "  Install dir : $resolvedDir"
if ($targetProfiles.Count -gt 0) {
    Write-Output "  Profiles    : $($targetProfiles -join ', ')"
}
else {
    Write-Output "  Profiles    : (none)"
}
Write-Output "  Next step   : Set `$env:AI_PSHELL_API_KEY (unless using local Ollama) and run '/ai --help'"
