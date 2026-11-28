# Builds the Windows installer from a release build of elaris.exe.
#
# WiX Toolset 3 is expected on PATH, under WIX, or in its usual install folder. The MSI is per-machine and
# installs into Program Files, so installing it needs administrator approval.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Executable,
    [Parameter(Mandatory)][string] $ProductVersion,
    [Parameter(Mandatory)][string] $DisplayVersion,
    [Parameter(Mandatory)][string] $OutputPath
)

$ErrorActionPreference = "Stop"

$root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path

function Resolve-RepoPath([string] $Path) {
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return (Resolve-Path -LiteralPath $Path).Path
    }
    return (Resolve-Path -LiteralPath (Join-Path $root $Path)).Path
}

function New-OutputPath([string] $Path) {
    $full = [System.IO.Path]::GetFullPath($(if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $root $Path }))
    $directory = Split-Path -Parent $full
    if ($directory) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }
    return $full
}

function Find-VCRuntime {
    $roots = @()
    $vswhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
    if ($vswhere -and (Test-Path -LiteralPath $vswhere)) {
        $roots += ("$( & $vswhere -latest -products * -property installationPath )".Trim())
    }
    $visualStudio = Join-Path $env:ProgramFiles "Microsoft Visual Studio"
    if (Test-Path -LiteralPath $visualStudio) {
        $roots += (Get-ChildItem -LiteralPath $visualStudio -Directory | ForEach-Object { $_.FullName })
    }
    foreach ($root in $roots) {
        if (-not $root) {
            continue
        }
        $redist = Join-Path $root "VC\Redist\MSVC"
        if (-not (Test-Path -LiteralPath $redist)) {
            continue
        }
        $versions = Get-ChildItem -LiteralPath $redist -Directory | Sort-Object Name -Descending
        foreach ($version in $versions) {
            # The toolset version in the folder name follows Visual Studio, but the runtime files keep their names.
            $x64 = Join-Path $version.FullName "x64"
            $crt = Get-ChildItem -LiteralPath $x64 -Directory -Filter "Microsoft.VC*.CRT" -ErrorAction SilentlyContinue |
                Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName "vcruntime140.dll") } |
                Select-Object -First 1
            if ($crt) {
                return $crt.FullName
            }
        }
    }
    throw "The Visual C++ runtime was not found. Install the Visual Studio C++ build tools with the x64 redistributables."
}

function Find-WixBin {
    $candidates = @()
    if ($env:WIX) {
        $candidates += (Join-Path $env:WIX "bin")
    }
    $programFiles = $env:ProgramFiles
    $programFilesX86 = ${env:ProgramFiles(x86)}
    foreach ($base in @($programFilesX86, $programFiles)) {
        if ($base) {
            $candidates += (Join-Path $base "WiX Toolset v3.14\bin")
            $candidates += (Join-Path $base "WiX Toolset v3.11\bin")
        }
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath (Join-Path $candidate "candle.exe"))) {
            return $candidate
        }
    }
    $command = Get-Command candle.exe -ErrorAction SilentlyContinue
    if ($command) {
        return (Split-Path -Parent $command.Source)
    }
    throw "WiX Toolset 3 was not found. Install it, add its bin folder to PATH, or set WIX to its install directory."
}

# Windows Installer's version fields are numbers only: major and minor fit in 255, the build in 65535.
if ($ProductVersion -notmatch '^(\d+)\.(\d+)\.(\d+)$') {
    throw "The MSI product version must be three numbers, not '$ProductVersion'."
}
if ([int]$Matches[1] -gt 255 -or [int]$Matches[2] -gt 255 -or [int]$Matches[3] -gt 65535) {
    throw "The MSI product version '$ProductVersion' is out of range."
}

$executablePath = Resolve-RepoPath $Executable
$icon = Join-Path $PSScriptRoot "elaris.ico"
$license = Join-Path $root "LICENSE"
$licenseRtf = Join-Path $PSScriptRoot "License.rtf"
$output = New-OutputPath $OutputPath
$work = Join-Path $root "build\windows\msi"

if (-not (Test-Path -LiteralPath $executablePath)) {
    throw "The executable '$executablePath' does not exist; build it with 'cargo build --release' first."
}
if (Test-Path -LiteralPath $work) {
    Remove-Item -LiteralPath $work -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $work | Out-Null

# The executable links the Visual C++ runtime dynamically, so the package carries it beside the app.
$runtimeSource = Find-VCRuntime
$runtimeDir = Join-Path $work "runtime"
New-Item -ItemType Directory -Force -Path $runtimeDir | Out-Null
foreach ($name in @("vcruntime140.dll", "vcruntime140_1.dll")) {
    $source = Join-Path $runtimeSource $name
    if (-not (Test-Path -LiteralPath $source)) {
        throw "The Visual C++ runtime file '$source' is missing."
    }
    Copy-Item -LiteralPath $source -Destination (Join-Path $runtimeDir $name)
}

$wix = Find-WixBin
$candle = Join-Path $wix "candle.exe"
$light = Join-Path $wix "light.exe"

& $candle -nologo -arch x64 -ext WixUIExtension `
    "-dProductVersion=$ProductVersion" `
    "-dDisplayVersion=$DisplayVersion" `
    "-dExecutable=$executablePath" `
    "-dIconFile=$icon" `
    "-dLicenseFile=$license" `
    "-dLicenseRtf=$licenseRtf" `
    "-dRuntimeDir=$runtimeDir" `
    -out (Join-Path $work "Elaris.wixobj") `
    (Join-Path $PSScriptRoot "Elaris.wxs")
if ($LASTEXITCODE -ne 0) {
    throw "candle.exe failed with exit code $LASTEXITCODE"
}

& $light -nologo -ext WixUIExtension -cultures:en-us -out $output (Join-Path $work "Elaris.wixobj")
if ($LASTEXITCODE -ne 0) {
    throw "light.exe failed with exit code $LASTEXITCODE"
}

# light leaves its debug symbols next to the package; they belong with the build, not in dist/.
$wixpdb = [System.IO.Path]::ChangeExtension($output, ".wixpdb")
if (Test-Path -LiteralPath $wixpdb) {
    Move-Item -LiteralPath $wixpdb -Destination (Join-Path $work "Elaris.wixpdb") -Force
}

$size = [math]::Round((Get-Item -LiteralPath $output).Length / 1MB, 1)
Write-Host "Built $output ($size MB)"
