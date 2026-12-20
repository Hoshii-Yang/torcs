# Android 正式游戏 APK（alpha2.0.0_100）

日期：2026-12-20。目标机：Redmi Turbo 3（arm64，Android 14+）。
结论：**正式游戏主循环已打包**（不是探针升级版）：桌面 `client/`
原样编成 arm64 `libmain.so`，SDL3 窗口/输入/触控 + Vulkan 后端 +
三主题菜单 + SimuV2.1 物理 + miniaudio 引擎声，精选内容包内置。
**未真机/模拟器验证**（本机无设备），静态验证见下，第一次装机
可能暴露 SDL/Vulkan 生命周期细节问题。

产物（`dist/` 被 .gitignore 覆盖，不进 git）：

- `dist/torcs-odin-alpha2.0.0_100-android-arm64.apk`
  64,162,852 字节（62 MiB），sha256
  `0abcac453b0d5dd532fa97681ef7e48f6618c1833e02dfbc8399213b709f2dc6`
- 包名 `org.hoshii.torcs`，versionCode 100 /
  versionName `2.0.0_100-android`，minSdk 29，targetSdk 35，
  仅 arm64-v8a，debug 签名（`~/.android/debug.keystore`）。
- 一键复现：`android/build_game_apk.sh`（约 90 秒；工具链在
  `~/workspace/tools`：Odin、JDK 21、NDK r30、SDK build-tools
  35.0.0 + platform android-35、SDL3 3.2.28 arm64 自编库与源码）。

## 怎么打的（无 gradle）

1. `odin build client -target:linux_arm64 -subtarget:android
   -minimum-os-version:29 -build-mode:shared -o:speed` →
   `libmain.so`（strip 后 2.0 MiB），链 `libSDL3.so`（1.8 MiB）。
2. 入口 `client/android_entry.odin`（`#+build linux:android`，
   桌面构建不含此文件）：导出 `SDL_main`，SDLActivity 调用。
   启动时把 assets 里的精选内容按 `content-manifest.txt` 解包到
   app 私有 files 目录并 chdir 过去，桌面相对路径
   （`data/`、`reference/`、`settings.cfg` 等）原样可用；
   `content-version.txt` 变化才重解包，`settings.cfg` 已存在
   永不覆盖。默认参数强制
   `--menu --backend vulkan --fullscreen --touch-ui on
   --dynamic-res on`；画质默认值在首装 `settings.cfg`
   （render_scale 0.85、shadows 1024、msaa 0、aniso 4），菜单
   改动持久化。Odin 检查器要求导入 `native_app_glue` 才允许
   package main 上 Android，故空导入之：其
   `ANativeActivity_onCreate` 在 SDLActivity 下不会被调用，实际
   效果只有 `@(init)` 把 stdout/stderr 重定向到 logcat。
3. Java 侧：SDL 源码的 `SDLActivity` 等 11 个文件 javac 对
   android.jar 编译 + d8 出 `classes.dex`（86 KiB），无
   androidx/R 依赖。`android/game/AndroidManifest.xml` 横屏、
   `extractNativeLibs=false`、Vulkan feature 非必需。
4. aapt2 编资源（图标为 alpha2 黄昏截图中心裁切）+ link
   assets；`classes.dex` 与两个 `.so` 以 stored 方式入包；
   `zipalign -P 16` 后 apksigner 签名。
5. 工具链一次性补丁（脚本自动、幂等，只动 `~/workspace/tools`）：
   miniaudio 用其自带脚本编 Android 静态库；stb_image 上游只带
   x86_64 库且对所有 Linux 目标都选它（lld 对 aarch64 直接
   报错），脚本编 arm64 库并给 vendor `stb_image.odin` 的 LIB
   选择加 Android 分支。

## 精选内容包（416 文件，72.0 MiB 原始，APK 内压缩后约 58 MiB）

4 赛道 + 4 车 + 共享纹理，菜单里即全部目录：

| 内容 | 来源 | 说明 |
|---|---|---|
| Jarama | reference 基础包 | 桌面默认赛道，含 ACC 场景 |
| e-track-5 | data/speedway | 椭圆高速环，1.1 MiB |
| e-track-4 | data/road | 公路，1.8 MiB |
| Spring | data/road | 公路，5.4 MiB（裁剪后） |
| Cavallo 360 (sc) | reference 基础包 | 桌面默认车 |
| Cavallo 360RB (trb1) | data/cars | |
| Zaxxon RB (trb1) | data/cars | |
| Morley R900 (ls2) | data/cars | 含多张皮肤 |

外加 `reference/.../data/data/textures` 共享纹理（场景纹理回退
搜索路径，缺了会大面积纯色）和仓库 `graphics.cfg`/`input.cfg`。
裁剪规则：去掉源美术（`*.xcf`、`*.xcf.bz2`、`*-src.ac`、
`*-preview*`、`.osg`、`CMakeLists.txt`）和与同名 `.png` 重复的
`.rgb`（省 15.3 MiB；无 png 的 `.rgb` 保留）。全量 75 赛道/93 车
（5.1 GiB）不进 APK。

TIME 按 2026-12-20 决定只留 DAY/DUSK（黑夜隐藏禁用、代码保留，
见 alpha2.0.0_99）；APK 与桌面同一份菜单逻辑，首装
`settings.cfg` 的 `time=` 为 DAY。

## 静态验证结果

- `apksigner verify`：通过，v3 签名，1 signer，debug 证书。
- `zipalign -c -P 16`：通过；两个 `.so` 在包内 offset 均为
  16 KiB 对齐（stored + `extractNativeLibs=false` 可直接 mmap）。
- ELF：`libmain.so`/`libSDL3.so` 均为 ELF64 AArch64 shared
  object，全部 LOAD 段对齐 `0x4000`（16 KiB 页设备兼容）；
  `libmain.so` NEEDED 只有系统库 + `libSDL3.so`
  （libandroid/liblog/libdl/libm/libc），导出 `SDL_main`。
- `aapt dump badging`：包名/版本/sdk/label/图标/
  launchable-activity `org.libsdl.app.SDLActivity`/
  native-code `arm64-v8a` 如上。
- 桌面回归：`odin test client` 24 个测试 1 个失败
  （`test_menu_touch_hit` 期望 settings_cursor==2），该失败在
  当前 HEAD 上与 Android 改动无关（入口文件被 build tag 排除
  在桌面构建外），疑似 _96 设置行几何变更后未同步，待菜单线修。

## 已知差距 / 未完成（真机验证前如实标注）

1. **未真机运行**：SDLActivity→SDL_main→解包→菜单→Vulkan
   swapchain→触控驾驶整条链只有代码级与静态验证。切后台/
   回前台靠 SDL 生命周期 + rhi 的 OUT_OF_DATE/SUBOPTIMAL
   swapchain 重建，未实测；miniaudio 在 Android 的音频后端
   未实测（失败时游戏静音继续，代码已有兜底）。
2. **内容下载行在 Android 上不可用**：设置里 CONTENT DOWNLOAD
   靠 spawn `tools/fetch_content.py`（桌面路径），手机无
   python 且脚本未打包，点了会失败。APK 内只有精选 4+4；
   全量内容需要原生下载器或改走外部文件目录
   （getExternalFilesDir + adb 拷贝）——下一步再做。私有
   files 目录外部不可写，手动加内容目前无通道。
3. **菜单 BACKEND 行别切 GL/D3D11**：代码编进去了但 Android
   无桌面 GL 4.6、D3D11 无 present，切过去大概率黑屏/失败
   回退未实测。默认与首装设置均为 Vulkan。
4. 蓝牙手柄未声明 BLUETOOTH_CONNECT 权限（SDL HID 路径可能
   需要）；USB/有线手柄走 SDL gamepad 应可用，未实测。
   返回键行为为 SDL 默认，未实测。
5. debug 签名、单 ABI（arm64）、无 AAB/商店包；正式发布需
   release keystore。图标是截图裁切的占位图。
6. 首启解包 72 MiB 到私有存储（约数秒，logcat 有
   `[android] content unpack: ...`），占双份空间
   （APK + 解包），后续可改 assets 直读或外部目录。

## 装机验证（用户真机）

```sh
adb install -r dist/torcs-odin-alpha2.0.0_100-android-arm64.apk
adb shell am start -n org.hoshii.torcs/org.libsdl.app.SDLActivity
adb logcat | grep -E "\[android\]|\[client\]|\[menu\]"
```

或把 APK 拷到手机直接点装（debug 签名，允许未知来源即可）。
预期：横屏全屏进三主题菜单（XMB），logcat 依次出现
`[android] files dir ...`、content unpack 416 文件、
`[client] catalog: 4 tracks, 4 cars`、`[client] backend vulkan`；
选 Jarama + Cavallo 进比赛，触控按钮驾驶，TIME 只有
DAY/DUSK。切后台再回来应恢复画面。
