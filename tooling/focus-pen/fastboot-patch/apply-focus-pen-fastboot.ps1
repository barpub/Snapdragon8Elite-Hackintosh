<#
.SYNOPSIS
Non-destructive Xiaomi Pad 8 Pro Focus Pen incremental Fastboot patcher.

.DESCRIPTION
Builds a RAM-bootable `piano-focus-pen-patcher.img` from ANY upstream
`piano-installer.img` (without modifying upstream files) and runs
`fastboot boot` (NEVER `fastboot flash` on Android boot_a/boot_b).

When booted on the tablet, it mounts only the existing ESP (`EFI/UniXNU/`),
stages Focus Pen payloads under `EFI/UniXNU/Payloads/focus-pen/`, and adds
(or cleanly reverts) a delimited `macos-focus-pen` entry in `unixnu.toml`.
Upstream's `macos` entry and `Payloads/kernel.macho` stay 100% untouched so
future upstream updates apply cleanly with zero conflict.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$InstallerImg,

    [ValidateSet('apply', 'revert')]
    [string]$Action = 'apply',

    [ValidateSet('readonly', 'tx')]
    [string]$ChargerMode = 'readonly',

    [string]$UserlandTar = '',
    [string]$PatchedKc = '',
    [string]$OutputImg = '',
    [string]$Serial = '',
    [switch]$SkipProductCheck,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-NativeCapture {
    param(
        [Parameter(Mandatory = $true)][string]$Exe,
        [Parameter(Mandatory = $true)][string[]]$ArgList
    )
    # Under Windows PowerShell 5.1:
    # 1) Redirecting native stderr via 2>&1 with $ErrorActionPreference='Stop'
    #    throws a terminating RemoteException.
    # 2) Passing redirected ErrorRecord objects to Out-String wraps them in
    #    "exe : <msg>\nAt line:..." prose instead of raw stderr lines.
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $Exe @ArgList 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                $_.Exception.Message
            } else {
                "$_"
            }
        })
        $out = ($lines -join "`n")
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    return [PSCustomObject]@{ Output = $out; ExitCode = $code }
}

function Find-Python3 {
    foreach ($name in @('python3', 'python', 'py')) {
        $cmds = @(Get-Command $name -All -ErrorAction SilentlyContinue)
        foreach ($c in $cmds) {
            $src = $c.Source
            if (-not $src) { continue }
            # Skip Microsoft Store execution alias stubs under WindowsApps.
            if ($src -like '*\Microsoft\WindowsApps\*') { continue }
            $probeArgs = if ($name -eq 'py') { @('-3', '--version') } else { @('--version') }
            $probe = Invoke-NativeCapture -Exe $src -ArgList $probeArgs
            if ($probe.ExitCode -eq 0 -and $probe.Output -match 'Python 3\.') {
                return [PSCustomObject]@{ Exe = $src; Prefix = $(if ($name -eq 'py') { @('-3') } else { @() }) }
            }
        }
    }
    throw 'Working Python 3 interpreter not found in PATH (skipped WindowsApps Store alias).'
}

if (-not (Test-Path -LiteralPath $InstallerImg)) {
    throw "Upstream piano-installer.img not found: $InstallerImg"
}
$resolvedInstaller = (Resolve-Path -LiteralPath $InstallerImg).Path
$py = Find-Python3

if ([string]::IsNullOrWhiteSpace($OutputImg)) {
    $outDir = Join-Path (Split-Path -Parent $resolvedInstaller) 'focus-pen-patch'
    $OutputImg = Join-Path $outDir ("piano-focus-pen-{0}-{1}.img" -f $Action, $ChargerMode)
}

$builder = Join-Path $PSScriptRoot 'build_patcher_bootimg.py'
$pyArgs = @()
$pyArgs += $py.Prefix
$pyArgs += @(
    $builder,
    '--installer-img', $resolvedInstaller,
    '--output', $OutputImg,
    '--action', $Action,
    '--mode', $ChargerMode
)
if (-not [string]::IsNullOrWhiteSpace($PatchedKc)) {
    if (-not (Test-Path -LiteralPath $PatchedKc)) { throw "Patched KC not found: $PatchedKc" }
    $pyArgs += @('--patched-kc', (Resolve-Path -LiteralPath $PatchedKc).Path)
}
if (-not [string]::IsNullOrWhiteSpace($UserlandTar)) {
    if (-not (Test-Path -LiteralPath $UserlandTar)) { throw "Userland tar not found: $UserlandTar" }
    $pyArgs += @('--userland-tar', (Resolve-Path -LiteralPath $UserlandTar).Path)
}

Write-Host "Building non-destructive RAM patcher image..."
$buildRes = Invoke-NativeCapture -Exe $py.Exe -ArgList $pyArgs
$buildRes.Output | Write-Host
if ($buildRes.ExitCode -ne 0) {
    throw "build_patcher_bootimg.py failed (exit $($buildRes.ExitCode))"
}

if ($DryRun) {
    Write-Host "DryRun complete. Verified image saved at: $OutputImg"
    exit 0
}

$fb = Get-Command fastboot -ErrorAction SilentlyContinue
if (-not $fb) {
    throw 'fastboot executable not found in PATH. Install Android Platform-Tools and retry.'
}

$devRes = Invoke-NativeCapture -Exe $fb.Source -ArgList @('devices')
if ($devRes.ExitCode -ne 0 -or ($devRes.Output -notmatch '\bfastboot\b')) {
    throw "No Fastboot device detected. Connect Xiaomi Pad 8 Pro in Fastboot mode.`n$($devRes.Output)"
}

$fbBase = @()
if (-not [string]::IsNullOrWhiteSpace($Serial)) {
    if ($devRes.Output -notmatch ("(?m)^" + [regex]::Escape($Serial) + "\s+fastboot\b")) {
        throw "Requested Fastboot serial '$Serial' not found.`nCurrent devices:`n$($devRes.Output)"
    }
    $fbBase += @('-s', $Serial)
}

if (-not $SkipProductCheck) {
    $prodRes = Invoke-NativeCapture -Exe $fb.Source -ArgList ($fbBase + @('getvar', 'product'))
    if ($prodRes.ExitCode -ne 0 -or ($prodRes.Output -notmatch '(?m)^product:\s*piano\s*$')) {
        throw "Connected fastboot device does not report 'product: piano' (got: $($prodRes.Output)). Pass -SkipProductCheck to override."
    }
}

Write-Host "Booting Focus Pen patcher in RAM via fastboot boot (zero flash to boot_a/boot_b)..."
$bootRes = Invoke-NativeCapture -Exe $fb.Source -ArgList ($fbBase + @('boot', $OutputImg))
$bootRes.Output | Write-Host
if ($bootRes.ExitCode -ne 0) {
    throw "fastboot boot failed (exit $($bootRes.ExitCode))"
}
Write-Host "Patcher booted! Tablet will apply/revert EFI/UniXNU Focus Pen overlay and reboot into Silk2 UEFI."
