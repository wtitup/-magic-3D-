param(
    [string]$Root = (Resolve-Path "$PSScriptRoot").Path
)

# Build the Zygisk module from source:
#   1. javac/d8 -> hooker.dex, embedded as a C header (app cannot read /data/adb)
#   2. compile module native + link static LSPlant/DexBuilder/Dobby + xDL
#   3. zip the module folder
# Keep this file ASCII-only: Windows PowerShell 5.1 reads BOM-less files as ANSI.

$ErrorActionPreference = "Stop"

$parent = Split-Path $Root -Parent
$tc = Join-Path $parent ".zygisk-build"
$ndk = Join-Path $tc "ndk30\android-ndk-r30"
$sdkBt = Join-Path $parent ".toolchain\sdk\build-tools\35.0.0"
$androidJar = Join-Path $parent ".toolchain\sdk\platforms\android-35\android.jar"
$jdk = Join-Path $parent ".toolchain\jdk"

$lsplant = Join-Path $tc "lsplant-patched"
$lsplantBuild = Join-Path $tc "lsplant-build"

$clang = Join-Path $ndk "toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android26-clang++.cmd"
$cc = Join-Path $ndk "toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android26-clang.cmd"
$javac = Join-Path $jdk "bin\javac.exe"
$d8Jar = Join-Path $sdkBt "lib\d8.jar"
$java = Join-Path $jdk "bin\java.exe"

foreach ($p in @($clang, $cc, $javac, $d8Jar, $androidJar, (Join-Path $lsplantBuild "liblsplant_static.a"))) {
    if (-not (Test-Path $p)) { throw "Missing tool/artifact: $p" }
}

$jni = Join-Path $Root "jni"
$out = Join-Path $Root "module"
$zygiskDir = Join-Path $out "zygisk"
New-Item -ItemType Directory -Force -Path $zygiskDir | Out-Null

$build = Join-Path $Root "build"
$tmp = Join-Path $build "tmp"
$objDir = Join-Path $build "obj"
New-Item -ItemType Directory -Force -Path $tmp, $objDir | Out-Null
$env:TMP = $tmp
$env:TEMP = $tmp

Write-Host "[1/4] hooker.dex"
$classes = Join-Path $build "hooker-classes"
New-Item -ItemType Directory -Force -Path $classes | Out-Null
& $javac -encoding UTF-8 -source 17 -target 17 -nowarn -classpath $androidJar -d $classes `
    (Get-ChildItem (Join-Path $Root "hooker") -Recurse -Filter *.java | ForEach-Object FullName)
if ($LASTEXITCODE -ne 0) { throw "javac failed" }
$dexDir = Join-Path $build "hooker-dex"
New-Item -ItemType Directory -Force -Path $dexDir | Out-Null
& $java -cp $d8Jar com.android.tools.r8.D8 --lib $androidJar --min-api 26 --output $dexDir `
    (Get-ChildItem $classes -Recurse -Filter *.class | ForEach-Object FullName)
if ($LASTEXITCODE -ne 0) { throw "d8 failed" }
$hookerDex = Join-Path $build "hooker.dex"
Copy-Item (Join-Path $dexDir "classes.dex") $hookerDex -Force
& py -3 (Join-Path $Root "embed_dex.py") $hookerDex (Join-Path $jni "hooker_dex.h")
if ($LASTEXITCODE -ne 0) { throw "embed failed" }

Write-Host "[2/4] module native"
$includes = @(
    "-I$jni",
    "-I$(Join-Path $jni 'external')",
    "-I$(Join-Path $jni 'prebuilt')",
    "-I$(Join-Path $jni 'prebuilt\lsplant-include')",
    "-I$lsplant"
)
$flags = @("-fPIC", "-O2", "-std=c++23", "-fexceptions", "-frtti", "-include", "bit") + $includes
$mainObj = Join-Path $objDir "main.o"
& $clang -c @flags -o $mainObj (Join-Path $jni "main.cpp")
if ($LASTEXITCODE -ne 0) { throw "main.cpp failed" }

Write-Host "[3/4] xDL"
$objs = @()
foreach ($c in Get-ChildItem (Join-Path $jni "external") -Filter *.c) {
    $obj = Join-Path $objDir ($c.BaseName + ".o")
    & $cc -c -fPIC -O2 "-I$(Join-Path $jni 'external')" -o $obj $c.FullName
    if ($LASTEXITCODE -ne 0) { throw "C compile failed: $($c.Name)" }
    $objs += $obj
}

Write-Host "[4/4] link + package"
& $clang -shared -o (Join-Path $zygiskDir "arm64-v8a.so") $mainObj @objs `
    (Join-Path $lsplantBuild "liblsplant_static.a") `
    (Join-Path $lsplantBuild "external\dex_builder\libdex_builder_static.a") `
    (Join-Path $jni "prebuilt\libdobby.a") `
    -llog -lz -landroid -static-libstdc++
if ($LASTEXITCODE -ne 0) { throw "link failed" }

$zip = Join-Path $parent "dist\honorfacez-0.2.0.zip"
New-Item -ItemType Directory -Force -Path (Split-Path $zip -Parent) | Out-Null
& py -3 (Join-Path $Root "mkzip.py") $out $zip
if ($LASTEXITCODE -ne 0) { throw "zip failed" }

Write-Host ""
Write-Host "module dir: $out"
Write-Host "zip: $zip"
