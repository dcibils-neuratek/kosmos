#  Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
#
# Kosmos for x86-64, under QEMU on Windows - `run-kosmos-x86.sh`'s twin.
#
#   powershell -ExecutionPolicy Bypass -File run-kosmos-x86.ps1
#   ... -Size 2560x1440      at another screen size
#   ... -Memory 8G           with more memory (4G by default)
#   ... -NoSound             without a sound card
#   ... -Shell               the prompt, without starting the desktop
#   ... -Emulate             QEMU's emulator, whatever the machine has
#
# Beside it: `kosmos-<version>-x86_64.bin`, the kernel and the system,
# `kosmos-<version>-home.img.gz`, the disk that is `/Home`, and
# `SHA256SUMS`. The first run checks the downloads against the sums and
# unpacks the disk, which Windows has no `shasum` or `gunzip` for; after
# that the disk keeps what you do between runs.
#
# It needs QEMU for Windows (`winget install --id
# SoftwareFreedomConservancy.QEMU --exact`), found on PATH or where its
# installer puts it. Where Windows Hypervisor Platform is turned on it runs on
# the processor, and under QEMU's emulator otherwise.
# No Telnet: a release never opens port 23.

param(
    [string]$Size = "",
    [string]$Memory = "4G",
    [switch]$NoSound,
    [switch]$Shell,
    [switch]$Emulate
)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here

function Newest($pattern) {
    Get-ChildItem -Path $here -Filter $pattern -ErrorAction SilentlyContinue |
        Sort-Object { [version](($_.Name -replace '^kosmos-([0-9.]+)-.*$', '$1')) } |
        Select-Object -Last 1
}

if ($Size -ne "" -and $Size -notmatch '^[0-9]+x[0-9]+$') {
    Write-Error "-Size wants a size such as 1920x1080, not $Size"
}

$kernel = Newest "kosmos-*-x86_64.bin"
if (-not $kernel) { Write-Error "no kosmos-<version>-x86_64.bin beside this script" }

$home_img = Newest "kosmos-*-home.img"

# The first run: the sums checked, and the disk unpacked beside its .gz.
if (-not $home_img) {
    $gz = Newest "kosmos-*-home.img.gz"
    if (-not $gz) { Write-Error "no kosmos-<version>-home.img.gz beside this script" }

    if (Test-Path (Join-Path $here "SHA256SUMS")) {
        foreach ($line in Get-Content (Join-Path $here "SHA256SUMS")) {
            $parts = $line -split '\s+', 2
            if ($parts.Count -lt 2) { continue }
            $name = $parts[1].TrimStart('*')
            $path = Join-Path $here $name
            if (-not (Test-Path $path)) { continue }
            $got = (Get-FileHash $path -Algorithm SHA256).Hash
            if ($got -ne $parts[0].ToUpper()) {
                Write-Error "$name does not match SHA256SUMS - download it again"
            }
            Write-Host "$name`: OK"
        }
    } else {
        Write-Host "no SHA256SUMS here, so the downloads are not checked"
    }

    $out = $gz.FullName -replace '\.gz$', ''
    Write-Host "unpacking $($gz.Name)"
    $in = [System.IO.File]::OpenRead($gz.FullName)
    $to = [System.IO.File]::Create($out)
    $unzip = New-Object System.IO.Compression.GZipStream($in, [System.IO.Compression.CompressionMode]::Decompress)
    $unzip.CopyTo($to)
    $unzip.Dispose(); $to.Dispose(); $in.Dispose()
    $home_img = Get-Item $out
}

$qemu = (Get-Command qemu-system-x86_64.exe -ErrorAction SilentlyContinue).Source
if (-not $qemu) {
    $guess = Join-Path $env:ProgramFiles "qemu\qemu-system-x86_64.exe"
    if (Test-Path $guess) { $qemu = $guess }
}
if (-not $qemu) {
    Write-Error "QEMU is not installed: winget install --id SoftwareFreedomConservancy.QEMU --exact"
}

Write-Host "kernel: $($kernel.Name)"
Write-Host "home:   $($home_img.Name)"

$a = @("-M", "q35", "-m", $Memory, "-smp", "4", "-no-reboot", "-vga", "none",
       "-device", "virtio-tablet-pci", "-device", "virtio-rng-pci",
       "-netdev", "user,id=n0", "-device", "virtio-net-pci,netdev=n0",
       "-drive", "file=$($home_img.FullName),format=raw,if=none,id=d0",
       "-device", "nvme,drive=d0,serial=kosmos",
       "-device", "ramfb", "-serial", "mon:stdio")

if (-not $NoSound) {
    $a += @("-device", "ich9-intel-hda", "-device", "hda-output,audiodev=a0",
            "-audiodev", "dsound,id=a0")
}

# The desktop, started as typing `wm` at the prompt starts it.
if (-not $Shell) { $a += @("-fw_cfg", "name=opt/kosmos/boot,string=wm") }
if ($Size -ne "") { $a += @("-fw_cfg", "name=opt/kosmos/fb,string=$Size") }
$a += @("-fw_cfg", "name=opt/kosmos/release,string=1")   # a release's menus

$a += @("-kernel", $kernel.FullName)

if ($Emulate) {
    & $qemu @a
    exit $LASTEXITCODE
}

# QEMU tries the two in order. One that takes WHPX and then stops at once is
# started again under the emulator.
$began = Get-Date
& $qemu -accel whpx -accel tcg @a

if ($LASTEXITCODE -ne 0 -and ((Get-Date) - $began).TotalSeconds -lt 10) {
    Write-Host "QEMU stopped at once; starting again under its emulator"
    & $qemu @a
}
exit $LASTEXITCODE
