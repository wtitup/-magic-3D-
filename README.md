# honorfacez

让 **荣耀 / MagicOS** 的统一认证弹窗（`com.hihonor.coauthservice`）支持 **3D 人脸**，
用来替代"只能按指纹"的 USB 传输验证、安装应用验证等场景。

**纯 Zygisk 模块，不需要 LSPosed / Xposed。**

## 效果

刷入后，荣耀统一认证弹窗会同时提供：

- **人脸**（`輕觸此處以重試臉部識別`）
- **指纹**（`請按壓屏幕內指紋感應區域驗證指紋`）
- **密码**（`使用密碼`，兜底）

实测机型：荣耀 Magic8 Pro（BKQ-AN90），MagicOS 10 / Android 16，KernelSU + Zygisk Next。

## 原理

荣耀统一认证的参数是一个 `Bundle`，其中：

```
auth_biometricType = 5      # 原值 = 1|4 = 屏幕锁凭据 + 指纹
```

`HnCoAuthService.apk` 里的位定义（从 smali 逆出）：

| 位 | 含义 |
| --- | --- |
| 1 | 屏幕锁凭据（PIN / 图案 / 密码） |
| 2 | 人脸 |
| 4 | 指纹 |
| 8 | 自定义密码 |

本模块 Hook 了：

```java
com.hihonor.unifiedauthwidget.common.AuthenticationParams
    .parse(Bundle)          // 把 auth_biometricType 改成 7（1|2|4）
    .getBiometricType()     // 兜底：始终返回 7
```

第二个 Hook 是为了应对"开机时 `parse()` 已经执行完、钩子装晚了"的竞态。

## 实现要点

- Zygisk 原生模块：`zygisk/arm64-v8a.so`；
- ART Hook 使用 **LSPlant master**（静态链接）+ **Dobby**（静态）+ **xDL**（符号解析）；
- LSPlant master 只提供 C++23 modules 源码，NDK 的 libc++ 没有 `std` 模块，
  因此 `patch_lsplant.py` 把 15 个源文件的 `import std;` 替换成全局模块片段里的
  头文件包含；
- 需要 **NDK r30**（clang 21）才能编译 LSPlant master；
- Hooker 回调类编译成 dex 后**嵌入 .so**：`/data/adb/modules` 对 app 进程有
  SELinux 限制，运行时写到 `com.hihonor.coauthservice` 自己的 cache 目录再加载；
- Android 14+ 禁止从可写文件动态加载 dex，写入后 `chmod 0400`；
- `api->getModuleDir()` 只能在 `preAppSpecialize` 里调用；
- Dobby 在 Android 16 上需要先 `mprotect` 目标页为 RWX。

## 目录

```
.
├── jni/
│   ├── main.cpp                  # Zygisk 入口、LSPlant 初始化、Hook 逻辑
│   ├── zygisk.hpp                # Zygisk API（来自 zygisk-module-sample）
│   ├── external/                 # xDL 源码
│   └── prebuilt/                 # Dobby 头 + libdobby.a + LSPlant 头
├── hooker/                       # LSPlant 回调宿主（Java）
├── module/                       # 模块骨架（module.prop / customize.sh）
├── build.ps1                     # 编译：dex -> 嵌入 -> .so -> zip
├── setup.ps1                     # 一键下载依赖 + 编译 LSPlant + 构建模块
├── patch_lsplant.py              # 去掉 LSPlant master 的 import std
├── embed_dex.py                  # dex -> C 头
└── mkzip.py                      # 打包成模块 zip（POSIX 路径）
```

## 构建

### 一键（Windows，需要 PowerShell 5.1+、Python 3、git、curl）

```powershell
powershell -ExecutionPolicy Bypass -File setup.ps1
```

脚本会下载 JDK 17、Android build-tools 35 / platform-35、NDK r30、CMake、Ninja、
LSPlant、DexBuilder、xDL、Dobby，然后编译并输出：

```
dist/honorfacez-0.2.0.zip
```

### 手动

依赖：

| 依赖 | 位置（默认） |
| --- | --- |
| JDK 17 | `.toolchain/jdk` |
| Android build-tools 35（d8）+ platform-35（android.jar） | `.toolchain/sdk` |
| NDK r30 | `.zygisk-build/ndk30/android-ndk-r30` |
| CMake 3.31 + Ninja | `.zygisk-build/cmake`、`.zygisk-build/ninja` |
| LSPlant（已打补丁） | `.zygisk-build/lsplant-patched` |
| LSPlant 静态库 | `.zygisk-build/lsplant-build/*.a` |

```powershell
# 1) 编译 LSPlant 静态库
cmake -G Ninja -S .zygisk-build/lsplant-patched -B .zygisk-build/lsplant-build `
  -DCMAKE_MAKE_PROGRAM=.zygisk-build/ninja/ninja.exe `
  -DCMAKE_TOOLCHAIN_FILE=.zygisk-build/ndk30/android-ndk-r30/build/cmake/android.toolchain.cmake `
  -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-26 -DCMAKE_BUILD_TYPE=Release
cmake --build .zygisk-build/lsplant-build --target lsplant_static

# 2) 构建模块
powershell -File build.ps1
```

## 安装

KernelSU / Magisk 刷入 `dist/honorfacez-0.2.0.zip`，重启。

```bash
# 命令行
ksud module install /data/local/tmp/honorfacez-0.2.0.zip
```

## 日志 / 排查

```bash
adb logcat -s HonorFaceZ:V
```

正常应看到：

```
HonorFaceZ: target process: com.hihonor.coauthservice
HonorFaceZ: lsplant init: 1
HonorFaceZ: hooked AuthenticationParams (parse + getBiometricType) -> 7
```

## 卸载

KernelSU 里删除 `honorfacez` 模块后重启，系统无残留。

## 已知问题

- 开机后**立刻**弹出的验证框存在竞态：Hook 线程要等应用初始化完成才能装钩子，
  系统负载高时可能赶不上这一次；v0.2.0 已用 10ms 轮询 + `getBiometricType()`
  兜底缓解，但极端情况下仍可能漏一次。
- Hook 作用于所有走统一认证的弹窗（USB、安装应用、应用锁等），不做白名单。

## 免责声明

仅供个人学习研究。修改系统认证行为可能带来安全风险，刷机有风险，后果自负。
请遵守当地法律法规。

## 致谢

- [LSPlant](https://github.com/LSPosed/LSPlant)（LGPL-3.0）
- [Dobby](https://github.com/jmpews/Dobby)（Apache-2.0）
- [xDL](https://github.com/hexhacking/xDL)（MIT）
- [Zygisk Module Sample](https://github.com/topjohnwu/zygisk-module-sample)（0BSD）

## License

GPL-3.0（因为静态链接了 LGPL-3.0 的 LSPlant，整体按 GPL-3.0 发布）。
