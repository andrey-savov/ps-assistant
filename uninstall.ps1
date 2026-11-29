# ps-assistant uninstaller (compatible with PowerShell 5.1 and 7.x)
# Usage:
#   irm https://raw.githubusercontent.com/andrey-savov/ps-assistant/main/uninstall.ps1 | iex
#   .\uninstall.ps1

param(
    [string]$InstallDir,
    [string[]]$ProfilePaths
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

if (-not [string]::IsNullOrWhiteSpace($InstallDir)) {
    $resolvedDir = $InstallDir.Trim()
}
elseif (-not [string]::IsNullOrWhiteSpace($env:AI_PSHELL_INSTALL_DIR)) {
    $resolvedDir = $env:AI_PSHELL_INSTALL_DIR.Trim()
}
else {
    $resolvedDir = Join-Path $HOME '.ps-assistant'
}

function _ResolveUninstallProfiles {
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
        $candidates.Add($ps51Profile)
        $candidates.Add($ps7Profile)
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

$targetProfiles = _ResolveUninstallProfiles -ExplicitPaths $ProfilePaths
$cleanedProfiles = New-Object System.Collections.Generic.List[string]
$pattern = '(?ms)(\r?\n)*# >>> ps-assistant >>>.*?# <<< ps-assistant <<<(\r?\n)*'

foreach ($p in $targetProfiles) {
    if (Test-Path -LiteralPath $p) {
        $content = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        if ($content -match $pattern) {
            $updated = [System.Text.RegularExpressions.Regex]::Replace($content, $pattern, "`r`n")
            $updated = $updated.Trim()
            if ([string]::IsNullOrEmpty($updated)) {
                [System.IO.File]::WriteAllText($p, '', (New-Object System.Text.UTF8Encoding($false)))
            }
            else {
                [System.IO.File]::WriteAllText($p, ($updated + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
            }
            $cleanedProfiles.Add($p)
        }
    }
}

$psrlMod = Get-Module -Name PSReadLine -ErrorAction SilentlyContinue
if ($psrlMod) {
    try {
        if ('Microsoft.PowerShell.PSConsoleReadLine' -as [type]) {
            Set-PSReadLineKeyHandler -Key Enter -Function AcceptLine -ErrorAction SilentlyContinue
        }
    }
    catch {
        # Ignore in non-interactive hosts
    }
}

$removedDir = $false
if (Test-Path -LiteralPath $resolvedDir) {
    Remove-Item -LiteralPath $resolvedDir -Recurse -Force
    $removedDir = $true
}

Remove-Item -Path 'Function:\global:/ai' -ErrorAction SilentlyContinue
Remove-Item -Path 'Function:\/ai' -ErrorAction SilentlyContinue
Get-ChildItem -Path 'Function:\_AiPshell*' -ErrorAction SilentlyContinue | Remove-Item -ErrorAction SilentlyContinue

Write-Output "Uninstalled ps-assistant:"
Write-Output "  Install dir removed : $(if ($removedDir) { $resolvedDir } else { '(not present)' })"
if ($cleanedProfiles.Count -gt 0) {
    Write-Output "  Profiles cleaned    : $($cleanedProfiles -join ', ')"
}
else {
    Write-Output "  Profiles cleaned    : (none)"
}
