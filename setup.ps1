param(
    [string]$Root = (Resolve-Path "$PSScriptRoot").Path
)

# One-shot setup: fetch toolchains and dependencies, build LSPlant static libs,
# then build the Zygisk module.
# ASCII-only on purpose: Windows PowerShell 5.1 reads BOM-less files as ANSI.

$ErrorActionPreference = "Stop"

$tc = Join-Path $Root ".zygisk-build"
$tool = Join-Path $Root ".toolchain"
New-Item -ItemType Directory -Force $tc, $tool | Out-Null

function Get-File([string]$Url, [string]$Out) {
    if (Test-Path $Out) {
        Write-Host "  exists: $(Split-Path $Out -Leaf)"
        return
    }
    Write-Host "  download: $Url"
    & curl.exe -sS -L --max-time 1800 -o $Out $Url
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Out)) { throw "download failed: $Url" }
}

function Expand-Zip([string]$Zip, [string]$Dest) {
    New-Item -ItemType Directory -Force $Dest | Out-Null
    Expand-Archive -Path $Zip -DestinationPath $Dest -Force
}

$ghMirrors = @("https://ghproxy.net/", "https://gh-proxy.com/", "https://mirror.ghproxy.com/")

function Clone-Repo([string]$Url, [string]$Dest) {
    if (Test-Path (Join-Path $Dest ".git")) {
        Write-Host "  exists: $Dest"
        return
    }
    Remove-Item -Recurse -Force $Dest -ErrorAction SilentlyContinue
    foreach ($m in $ghMirrors) {
        & git clone --depth 1 "${m}${Url}" $Dest 2>$null
        if (Test-Path $Dest) { return }
    }
    throw "git clone failed: $Url"
}

Write-Host "[1/6] toolchains"
Get-File "https://mirrors.cloud.tencent.com/AndroidSDK/android-ndk-r30-windows.zip" (Join-Path $tc "ndk30.zip")
Get-File "https://mirrors.cloud.tencent.com/AndroidSDK/cmake-3.31.6-windows.zip" (Join-Path $tc "cmake.zip")
Get-File "https://github.com/ninja-build/ninja/releases/download/v1.12.1/ninja-win.zip" (Join-Path $tc "ninja.zip")
Get-File "https://mirrors.tuna.tsinghua.edu.cn/Adoptium/17/jdk/x64/windows/OpenJDK17U-jdk_x64_windows_hotspot_17.0.21.1_2.zip" (Join-Path $tool "jdk17.zip")
Get-File "https://mirrors.cloud.tencent.com/AndroidSDK/build-tools_r35_windows.zip" (Join-Path $tool "build-tools-35.zip")
Get-File "https://mirrors.cloud.tencent.com/AndroidSDK/platform-35_r02.zip" (Join-Path $tool "platform-35.zip")

$ndkDir = Join-Path $tc "ndk30\android-ndk-r30"
if (-not (Test-Path (Join-Path $ndkDir "build\cmake\android.toolchain.cmake"))) {
    Expand-Zip (Join-Path $tc "ndk30.zip") (Join-Path $tc "ndk30")
}
if (-not (Test-Path (Join-Path $tc "cmake\bin\cmake.exe"))) {
    Expand-Zip (Join-Path $tc "cmake.zip") (Join-Path $tc "cmake")
}
if (-not (Test-Path (Join-Path $tc "ninja\ninja.exe"))) {
    Expand-Zip (Join-Path $tc "ninja.zip") (Join-Path $tc "ninja")
}
if (-not (Test-Path (Join-Path $tool "jdk\bin\javac.exe"))) {
    $tmp = Join-Path $tool "jdk-unpack"
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    Expand-Zip (Join-Path $tool "jdk17.zip") $tmp
    Move-Item (Get-ChildItem $tmp -Directory | Select-Object -First 1).FullName (Join-Path $tool "jdk")
    Remove-Item -Recurse -Force $tmp
}
$btDir = Join-Path $tool "sdk\build-tools\35.0.0"
if (-not (Test-Path (Join-Path $btDir "lib\d8.jar"))) {
    $tmp = Join-Path $tool "bt-unpack"
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    Expand-Zip (Join-Path $tool "build-tools-35.zip") $tmp
    New-Item -ItemType Directory -Force (Split-Path $btDir -Parent) | Out-Null
    Move-Item (Get-ChildItem $tmp -Directory | Select-Object -First 1).FullName $btDir
    Remove-Item -Recurse -Force $tmp
}
$pfDir = Join-Path $tool "sdk\platforms\android-35"
if (-not (Test-Path (Join-Path $pfDir "android.jar"))) {
    $tmp = Join-Path $tool "pf-unpack"
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    Expand-Zip (Join-Path $tool "platform-35.zip") $tmp
    New-Item -ItemType Directory -Force (Split-Path $pfDir -Parent) | Out-Null
    Move-Item (Get-ChildItem $tmp -Directory | Select-Object -First 1).FullName $pfDir
    Remove-Item -Recurse -Force $tmp
}

Write-Host "[2/6] zygisk api + xdl + dobby"
Get-File "https://ghproxy.net/https://raw.githubusercontent.com/topjohnwu/zygisk-module-sample/master/module/jni/zygisk.hpp" (Join-Path $tc "zygisk.hpp")
Clone-Repo "https://github.com/hexhacking/xDL.git" (Join-Path $tc "xDL")
if (-not (Test-Path (Join-Path $tc "dobby-prefab\prefab\modules\dobby\libs\android.arm64-v8a\libdobby.a"))) {
    Get-File "https://repo1.maven.org/maven2/io/github/vvb2060/ndk/dobby/1.2/dobby-1.2.aar" (Join-Path $tc "dobby-1.2.aar")
    Expand-Zip (Join-Path $tc "dobby-1.2.aar") (Join-Path $tc "dobby-prefab")
}

Write-Host "[3/6] LSPlant + DexBuilder"
Clone-Repo "https://github.com/LSPosed/LSPlant.git" (Join-Path $tc "LSPlant")
Clone-Repo "https://github.com/LSPosed/DexBuilder.git" (Join-Path (Join-Path $tc "LSPlant\lsplant\src\main\jni\external") "dex_builder")
$phmap = Join-Path $tc "LSPlant\lsplant\src\main\jni\external\dex_builder\external\parallel_hashmap"
if (-not (Test-Path (Join-Path $phmap "parallel_hashmap\phmap.h"))) {
    Clone-Repo "https://github.com/greg7mdp/parallel-hashmap.git" $phmap
}

Write-Host "[4/6] patch LSPlant"
& py -3 (Join-Path $Root "patch_lsplant.py") (Join-Path $tc "LSPlant\lsplant\src\main\jni") (Join-Path $tc "lsplant-patched")
if ($LASTEXITCODE -ne 0) { throw "patch_lsplant failed" }
$cm = Join-Path $tc "lsplant-patched\CMakeLists.txt"
$text = [System.IO.File]::ReadAllText($cm)
if ($text -notmatch "use NDK libc\+\+") {
    $start = $text.IndexOf("find_package(cxx REQUIRED CONFIG)")
    $end = $text.IndexOf("set(SOURCES lsplant.cc)")
    if ($start -ge 0 -and $end -gt $start) {
        $text = $text.Substring(0, $start) + "# use NDK libc++ (std headers included directly)`n" + $text.Substring($end)
        [System.IO.File]::WriteAllText($cm, $text, (New-Object System.Text.UTF8Encoding($false)))
    }
}

Write-Host "[5/6] build LSPlant static"
$cmake = Join-Path $tc "cmake\bin\cmake.exe"
$ninja = Join-Path $tc "ninja\ninja.exe"
$buildDir = Join-Path $tc "lsplant-build"
if (-not (Test-Path (Join-Path $buildDir "liblsplant_static.a"))) {
    & $cmake -G Ninja -S (Join-Path $tc "lsplant-patched") -B $buildDir `
        "-DCMAKE_MAKE_PROGRAM=$ninja" `
        "-DCMAKE_TOOLCHAIN_FILE=$ndkDir\build\cmake\android.toolchain.cmake" `
        "-DANDROID_ABI=arm64-v8a" "-DANDROID_PLATFORM=android-26" `
        "-DCMAKE_BUILD_TYPE=Release" "-DLSLANT_BUILD_SHARED=OFF" 2>$null
    & $cmake --build $buildDir --target lsplant_static
    if ($LASTEXITCODE -ne 0) { throw "lsplant build failed" }
}

Write-Host "[6/6] build module"
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root "build.ps1")

Write-Host ""
Write-Host "done. flash dist/honorfacez-0.2.0.zip with KernelSU / Magisk."
