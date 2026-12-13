# Asks for secrets with hidden input and writes KEY=value lines to stdout. The .bat files pipe that
# output straight into the distro, so the secrets never reach a command line, a log file or the screen.
#
# Usage:
#   prompt-secret.ps1 -SettingsFile <path>                       passwords that settings.env leaves empty (2-restore.bat)
#   prompt-secret.ps1 -SettingsFile <path> -Keys GITHUB_TOKEN -Optional
#                                                                 one optional secret; Enter skips it (menu, sync)
#
# -Optional: each key is asked once, may be left empty, and is always written (as KEY= when empty).
param(
    [Parameter(Mandatory = $true)][string]$SettingsFile,
    [string[]]$Keys = @('DB_ROOT_PASSWORD', 'ADMIN_PASSWORD', 'LINUX_USER_PASSWORD'),
    [switch]$Optional
)

$ErrorActionPreference = 'Stop'
$labels = @{
    'DB_ROOT_PASSWORD'    = 'MariaDB root password'
    'ADMIN_PASSWORD'      = 'Administrator password of the sites'
    'LINUX_USER_PASSWORD' = 'Linux user password'
    'GITHUB_TOKEN'        = 'GitHub token for private repositories (Enter to skip)'
}

function Read-Secret([string]$prompt) {
    $secure = Read-Host -AsSecureString -Prompt $prompt
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

if ($Optional) {
    foreach ($key in $Keys) {
        $value = Read-Secret ($labels[$key] + ' (hidden)')
        [Console]::Out.WriteLine("$key=$value")
        $value = $null
    }
    exit 0
}

# Values already in settings.env are not asked again.
$current = @{}
foreach ($line in Get-Content -LiteralPath $SettingsFile) {
    if ($line -match '^\s*([A-Z_]+)=(.*)$') { $current[$matches[1]] = $matches[2].Trim() }
}

foreach ($key in $Keys) {
    if ($current[$key]) { continue }
    while ($true) {
        $a = Read-Secret ('New ' + $labels[$key] + ' (hidden)')
        $b = Read-Secret 'Type it again'
        if ($a.Length -lt 12) {
            [Console]::Error.WriteLine('Use at least 12 characters.')
            $a = $null; $b = $null
            continue
        }
        if ($a -ne $b) {
            [Console]::Error.WriteLine('The two entries differ. Try again.')
            $a = $null; $b = $null
            continue
        }
        [Console]::Out.WriteLine("$key=$a")
        $a = $null; $b = $null
        break
    }
}
