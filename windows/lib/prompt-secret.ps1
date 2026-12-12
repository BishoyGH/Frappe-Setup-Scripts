# Asks for the passwords that settings.env leaves empty, with hidden input, and writes KEY=value lines
# to stdout. 2-restore.bat pipes that output straight into the distro, so the secrets never reach a
# command line, a log file or the screen.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File prompt-secret.ps1 -SettingsFile <path>
param(
    [Parameter(Mandatory = $true)][string]$SettingsFile
)

$ErrorActionPreference = 'Stop'
$keys = @('DB_ROOT_PASSWORD', 'ADMIN_PASSWORD', 'LINUX_USER_PASSWORD')
$labels = @{
    'DB_ROOT_PASSWORD'     = 'MariaDB root password'
    'ADMIN_PASSWORD'       = 'Administrator password of the site'
    'LINUX_USER_PASSWORD'  = 'Linux user password'
}

# Values already in settings.env are not asked again.
$current = @{}
foreach ($line in Get-Content -LiteralPath $SettingsFile) {
    if ($line -match '^\s*([A-Z_]+)=(.*)$') { $current[$matches[1]] = $matches[2].Trim() }
}

foreach ($key in $keys) {
    if ($current[$key]) { continue }
    while ($true) {
        $first = Read-Host -AsSecureString -Prompt ("New " + $labels[$key] + " (hidden)")
        $second = Read-Host -AsSecureString -Prompt 'Type it again'
        $a = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($first))
        $b = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($second))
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
