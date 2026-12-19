# Android 适配迭代 1 报告：最小 APK 可行性

日期：2026-12-19。目标机：Redmi Turbo 3（arm64，Android 14+）。
结论：**可行，且已打出可安装的最小 APK**。Odin 自带 Android 打包
（`odin bundle android`），不需要 gradle。probe 是 NativeActivity +
Vulkan 清屏（彩色循环、触摸变色、logcat 打 FPS），未改
client/rhi/sim 任何现有代码。

产物（均已被 .gitignore 覆盖，不进 git）：

- `dist/torcs-probe.apk` — 829K，sha256
  `376455995579d5b7b4961c0416b8b5358c97579ddfab7d54330aa4db65cc9537`
- `android/app/lib/arm64-v8a/libtorcsprobe.so` — 805K（未 strip）

**未真机/模拟器验证**（本机无设备）。装机验证方法见文末。

## 工具链（装在 ~/workspace/tools/，共约 4.3G）

| 组件 | 版本 | 路径 |
|---|---|---|
| Odin | dev-2026-12-nightly:709b1cf（原有） | `tools/odin/odin` |
| JDK | Temurin 21.0.13.1+2 LTS | `tools/jdk21/` |
| Android NDK | r30（30.0.16248370，与 Odin 绑定生成版本一致） | `tools/android-ndk-r30/` |
| SDK build-tools | 35.0.0 | `tools/android-sdk/build-tools/35.0.0/` |
| SDK platform | android-35（r02） | `tools/android-sdk/platforms/android-35/` |
| cmdline-tools | 11076708 | `tools/android-sdk/cmdline-tools/latest/` |
| SDL3 arm64 | 3.2.28 源码自编，strip 后 1.8M | `tools/sdl3-android/lib/arm64-v8a/libSDL3.so` |

下载包留底在 `tools/android-dl/`（1.2G，可删）。

卡点记录：`sdkmanager` 过不了本机带认证的出口代理（Java 隧道解析
`user:pass@host` 失败，NoSuchElementException），所以 SDK 组件全部
用 curl 直下 dl.google.com 的 zip 手工解压到 SDK 目录布局
（Odin bundler 明确支持手工解压的包）。NDK r30 zip 705M，
curl `-C - --retry` 断点续传完成。

## Odin Android 目标用法

```sh
odin build android/probe -target:linux_arm64 -subtarget:android \
    -minimum-os-version:29 -build-mode:shared \
    -out:android/app/lib/arm64-v8a/libtorcsprobe.so
odin bundle android android/app -minimum-os-version:29 \
    -android-keystore:~/.android/debug.keystore \
    -android-keystore-alias:androiddebugkey \
    -android-keystore-password:android \
    -out:dist/torcs-probe.apk
```

要点：

- `-subtarget:android` 挂在 linux 目标下；arm64 用 `linux_arm64`。
- `-minimum-os-version` build 与 bundle 必须一致；默认 34，最低 29。
  probe 用 29（Android 10），目标机 14+ 无压力，也留兼容余量。
  targetSdk 由 SDK platform 决定（35）。
- 环境变量：`ODIN_ANDROID_NDK`、`ODIN_ANDROID_SDK`、`JAVA_HOME`。
- `odin bundle android` 内部跑 aapt2 编资源、塞入 Odin 自己的
  classes.dex（`org.odin_lang.OdinActivity`，NativeActivity 子类）、
  apksigner 签名。app 目录布局：`AndroidManifest.xml` + `res/` +
  `assets/` + `lib/<abi>/*.so`，manifest 里
  `android.app.lib_name` 指要加载的库名。
- 入口：`core:sys/android/native_app_glue` 把 ANativeActivity 回调
  转成普通 `main` + `APP_CMD_*` 命令 + ALooper 轮询；Back 结束
  main 即结束进程。`core:os` 能读 `/android_asset/...`（probe 已用
  assets/hello.txt 验证这条路径的代码，待真机确认）。
- 签名用标准 debug keystore（`~/.android/debug.keystore`，
  keytool 现生成，密码 android），脚本里自动补。

一键复现：`android/build_apk.sh`（路径/版本可用环境变量覆盖）。

## probe 设计与选择

`android/probe/main.odin`（约 530 行，单文件）：

- **选 Vulkan 不选 GLES**：游戏 RHI 已有 Vulkan 后端，Android 上
  桌面 GL 4.6 不存在（只有 GLES），手机端迟早只能走 Vulkan；
  probe 直接验证 `VK_KHR_android_surface` + swapchain 这条最关键的
  链。GLES 清屏证明不了任何游戏需要的东西。
- **选 NativeActivity 不选 SDL_main 做 probe**：Odin 官方
  examples/android 就是这条路，零 Java、零 gradle，先把
  Odin→.so→APK→Vulkan surface 打通。SDL 路径单独验证了原生库
  （见下），游戏正式移植时再二选一（见"还差什么"）。
- Vulkan 加载方式与 rhi 一致：`foreign import "system:vulkan"`
  只链 `vkGetInstanceProcAddr`，其余函数指针加载
  （`vk.load_proc_addresses_*`）。注意 vendor:vulkan 的
  non-dispatchable handle 是 `distinct u64`，判空用 `!= {}` 不是 nil。
- 生命周期：INIT_WINDOW 建 surface/swapchain，TERM_WINDOW 销毁，
  RESIZED/OUT_OF_DATE/SUBOPTIMAL 重建 swapchain；FIFO present；
  单 command buffer + 一组 semaphore/fence；清屏色随帧循环，
  触摸横坐标偏移色相；每 240 帧 logcat 打一次 FPS（tag
  `TorcsProbe`）。横屏锁定。

## SDL3 Android 路径（已验证原生库，打包未做）

- 官方 release 没有现成的 Android 预编译 libSDL3.so 可靠来源，
  但本机已有 SDL 3.2.28 源码（`tools/sdl3-src`），用 NDK CMake
  工具链直接编 arm64 成功（configure 56s + build 64s，-j2）：

  ```sh
  cmake -S tools/sdl3-src -B /tmp/sdl3-android-build \
    -DCMAKE_TOOLCHAIN_FILE=$NDK/build/cmake/android.toolchain.cmake \
    -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-29 \
    -DCMAKE_BUILD_TYPE=Release -DSDL_TEST_LIBRARY=OFF -DSDL_EXAMPLES=OFF
  cmake --build /tmp/sdl3-android-build -j2
  ```

  产物 strip 后 1.8M，依赖 libandroid/liblog/libGLESv2/libOpenSLES
  等系统库，已存 `tools/sdl3-android/lib/arm64-v8a/libSDL3.so`。
- Java 侧 `SDLActivity` 等在
  `tools/sdl3-src/android-project/app/src/main/java/org/libsdl/app/`，
  入口约定是导出 `SDL_main`，SDLActivity.nativeRunMain 调用。
- 打包二选一：(a) android-project 的 gradle 工程（要下 gradle +
  AGP 依赖，本机代理下大概率和 sdkmanager 一样卡，内存也吃紧）；
  (b) 手工 javac 编 SDLActivity 对 android.jar + d8 + aapt2 +
  apksigner（工具都已就位，约半天活）。正式移植若走 SDL 路径，
  选 (b)，和现有无 gradle 路线一致。

## 验证结果（本机静态验证）

- `file`：libtorcsprobe.so 为 ELF 64-bit ARM aarch64 shared object。
- `llvm-readelf`：Machine AArch64；NEEDED 只有系统库
  （libandroid/liblog/libvulkan/libnativewindow/libm/libc/libdl）；
  导出 `ANativeActivity_onCreate`；LOAD 段对齐 0x4000
  （16KB 页设备兼容）。
- `apksigner verify`：通过，v3 签名，debug 证书
  CN=Android Debug。
- `aapt dump badging`：package `org.hoshii.torcs.probe`，
  versionCode 1 / versionName 0.1-probe，sdkVersion 29，
  targetSdkVersion 35，launchable-activity
  `org.odin_lang.OdinActivity`，native-code `arm64-v8a`，
  label "T-Odin-RCS Probe"。
- `zipalign -c -P 16`：通过。
- APK 内容：AndroidManifest.xml、resources.arsc、
  assets/hello.txt、classes.dex（3.8K，OdinActivity）、
  lib/arm64-v8a/libtorcsprobe.so。
- **未做**：真机/模拟器运行。清屏、触摸、生命周期重建都只是
  代码级正确，第一次装机可能暴露 surface/swapchain 细节问题。

## 游戏主循环移植还差什么

1. **入口二选一（先拍板）**：
   - SDL 路径：client 已是 SDL3 窗口/输入，导出 `SDL_main` +
     链 libSDL3.so + SDLActivity 手工打包，改动面最小；
     Vulkan surface 走 `SDL_Vulkan_CreateSurface`。
   - NativeActivity 路径：不用 SDL，窗口/输入/音频全自己接
     （vendor:android 有 aaudio 等绑定），但 client 的 SDL 依赖
     要逐个替换。probe 证明这条路通，但工作量大。
   - 倾向 SDL 路径；probe 的 swapchain 代码两种路径都能复用。
2. **渲染后端**：Android 无桌面 GL 4.6，gl46 后端手机上不可用，
   必须走 Vulkan 后端；shader/SPIR-V 与纹理格式（ASTC/ETC2）
   按移动 GPU（Adreno）再核一遍。D3D11 与手机无关。
3. **内容包与文件路径**：`data/` 全量 5.1G 进不了 APK assets
   （也装不下安装包体积）。方案：首包只带一车一赛道最小集进
   assets（只读，`/android_asset/`），其余内容放 app 外部文件目录
   （`getExternalFilesDir`，adb/文件管理器可拷）或后续下载；
   存档/配置写内部存储。现有代码里相对路径读 data/ 的地方要
   统一改成可配置根目录。
4. **输入**：触摸驾驶（client/touch.odin 已在并行线出现）、
   手柄（SDL 路径免费）、陀螺仪可选；菜单/HUD 触摸适配归前端。
5. **生命周期与性能**：切后台 TERM_WINDOW 销毁 swapchain、
   回前台重建（probe 已有骨架）；帧率上限/发热、分辨率缩放、
   2GB 级显存预算（目标机内存比桌面机宽裕，但纹理仍要压）。
6. **音频**：SDL 路径直接用 SDL audio；NativeActivity 路径走
   AAudio（vendor:android/aaudio 有绑定）。
7. **打包细节**：正式包名/图标/版本号规则、release 签名、
   只打 arm64-v8a（目标机够用，包体最小）。

## 装机验证（用户真机）

```sh
adb install -r dist/torcs-probe.apk
adb shell am start -n org.hoshii.torcs.probe/org.odin_lang.OdinActivity
adb logcat -s TorcsProbe org.hoshii.torcs.probe
```

或把 APK 拷到手机直接点装（debug 签名，允许未知来源即可）。
预期：横屏全屏颜色缓慢循环，手指横滑变色；logcat 能看到
Vulkan 版本、GPU 名、swapchain 尺寸和 FPS。切后台再回来应恢复。
