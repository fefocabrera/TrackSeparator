param(
    [Parameter(Mandatory)] [string] $Toolchain,
    [string] $SdkRoot
)
$ErrorActionPreference = 'Stop'
$Toolchain = (Resolve-Path -LiteralPath $Toolchain).Path
$revision = 'ea608c2a1f2db45a6aac5d4c23bf9446ff9a1548'
$ggmlRevision = '4789417a650f598c3fa70cfe59f9544d15d81a7a'
$source = Join-Path $Toolchain 'stems-src'
if (!(Test-Path -LiteralPath $source)) {
    git clone --depth 1 --branch v0.1.10 --recursive --shallow-submodules https://github.com/betweentwomidnights/stems.cpp.git $source
    if ($LASTEXITCODE -ne 0) { throw 'No se pudo clonar stems.cpp' }
}
if ((git -C $source rev-parse HEAD) -ne $revision -or
    (git -C "$source/ggml" rev-parse HEAD) -ne $ggmlRevision) { throw 'Revisiones inesperadas para stems.cpp/ggml' }
$sdk = if ($SdkRoot) { (Resolve-Path -LiteralPath $SdkRoot).Path } else { Join-Path $Toolchain 'sdk' }
$cmakeBin = Join-Path $sdk 'cmake/3.22.1/bin'
$androidToolchain = Join-Path $sdk 'ndk/27.2.12479018/build/cmake/android.toolchain.cmake'
foreach ($abi in 'arm64-v8a','x86_64') {
    $build = Join-Path $Toolchain "track-neural-$abi"
    & "$cmakeBin/cmake.exe" -S "$PSScriptRoot/neural" -B $build -G Ninja "-DCMAKE_MAKE_PROGRAM=$cmakeBin/ninja.exe" "-DCMAKE_TOOLCHAIN_FILE=$androidToolchain" "-DSTEMS_SOURCE=$source" "-DANDROID_ABI=$abi" -DANDROID_PLATFORM=android-34 -DCMAKE_BUILD_TYPE=Release
    if ($LASTEXITCODE -ne 0) { throw "CMake falló para $abi" }
    & "$cmakeBin/cmake.exe" --build $build --parallel 4 --target track_stem_probe
    if ($LASTEXITCODE -ne 0) { throw "Compilación falló para $abi" }
    $destination = Join-Path $Toolchain "neural-libs/$abi"
    New-Item -ItemType Directory -Force -Path $destination | Out-Null
    Copy-Item -LiteralPath "$build/libtrack_stem_probe.so" -Destination $destination
}
Write-Output "Usá -PneuralLibs=$Toolchain/neural-libs al ejecutar :app:assembleDebug."
