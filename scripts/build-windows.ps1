param(
    [string]$VcpkgRoot = $env:VCPKG_ROOT
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'

if (-not (Get-Command premake5 -ErrorAction SilentlyContinue)) {
    throw 'premake5 was not found on PATH.'
}

if (-not $VcpkgRoot) {
    $vcpkgCommand = Get-Command vcpkg.exe -ErrorAction SilentlyContinue
    if ($vcpkgCommand) {
        $VcpkgRoot = Split-Path -Parent $vcpkgCommand.Source
    }
}
if (-not $VcpkgRoot) {
    throw 'Set VCPKG_ROOT or add vcpkg.exe to PATH.'
}

$vcpkg = Join-Path $VcpkgRoot 'vcpkg.exe'
if (-not (Test-Path $vcpkg)) {
    throw "vcpkg.exe was not found at $vcpkg."
}
$env:VCPKG_ROOT = $VcpkgRoot

$vsPath = & $vswhere -latest -products '*' -property installationPath
if (-not $vsPath) {
    throw 'Visual Studio 2022 was not found.'
}

$msbuild = Join-Path $vsPath 'MSBuild\Current\Bin\MSBuild.exe'
if (-not (Test-Path $msbuild)) {
    throw "MSBuild was not found at $msbuild."
}

Push-Location $repoRoot
try {
    & $vcpkg install '--triplet' 'x64-windows'
    if ($LASTEXITCODE -ne 0) {
        throw 'vcpkg dependency installation failed.'
    }

    $sdlDirectory = Join-Path $repoRoot 'vcpkg_installed\x64-windows'
    foreach ($relativePath in 'include', 'lib', 'bin') {
        if (-not (Test-Path (Join-Path $sdlDirectory $relativePath))) {
            throw "The vcpkg SDL installation is incomplete: missing $relativePath."
        }
    }
    $env:SDL2_DIR = $sdlDirectory
    $env:SDL2_IMAGE_DIR = $sdlDirectory
    $env:SDL2_TTF_DIR = $sdlDirectory

    & premake5 vs2022
    if ($LASTEXITCODE -ne 0) {
        throw 'Premake project generation failed.'
    }

    & $msbuild 'build\th06.sln' '/m' '/v:minimal' '/p:Configuration=Release' '/p:Platform=x64' `
        '/p:VcpkgEnableManifest=true' '/p:VcpkgApplocalDeps=false'
    if ($LASTEXITCODE -ne 0) {
        throw 'The Windows Release build failed.'
    }

    $dist = Join-Path $repoRoot 'build\dist'
    New-Item -ItemType Directory -Force -Path $dist | Out-Null
    Copy-Item (Join-Path $repoRoot 'th06.exe') $dist -Force
    Copy-Item (Join-Path $repoRoot 'th06_config.exe') $dist -Force
    Copy-Item (Join-Path $repoRoot 'NotoSans-Regular.ttf') $dist -Force

    $dlls = @(Get-ChildItem (Join-Path $sdlDirectory 'bin') -Filter '*.dll' -File | Sort-Object Name -Unique)
    foreach ($requiredDll in 'SDL2.dll', 'SDL2_image.dll', 'SDL2_ttf.dll', 'jpeg62.dll') {
        if ($dlls.Name -notcontains $requiredDll) {
            throw "$requiredDll was not found in the SDL package directories."
        }
    }

    foreach ($dll in $dlls) {
        Copy-Item $dll.FullName $dist -Force
    }

    $crtDirectory = Get-ChildItem (Join-Path $vsPath 'VC\Redist\MSVC') -Directory |
        Where-Object { $_.Name -match '^\d+(\.\d+){1,3}$' } |
        Sort-Object { [version]$_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName 'x64\Microsoft.VC143.CRT' } |
        Where-Object { Test-Path $_ } |
        Select-Object -First 1
    if (-not $crtDirectory) {
        throw 'The x64 MSVC runtime redistributable was not found.'
    }

    Copy-Item (Join-Path $crtDirectory '*.dll') $dist -Force

    Write-Output "Runnable build files were created in $dist"
}
finally {
    Pop-Location
}
