# T-Odin-RCS

**当前版本：alpha1.6.1_135**（[Release alpha-1.6.1](https://github.com/Hoshii-Yang/torcs/releases/tag/alpha-1.6.1)；版本号于 2026-12-26 由 alpha2.5.0_129 重置为 alpha1.6.0，2026-12-27 回退 alpha1.6.1（别叠第二位、只改最后一位），旧 Release 保留）

**The Odin Racing Car Simulator（TORCS，风格化写法 T-Odin-RCS）**：用 Odin 重写 TORCS / Speed Dreams。保留原版功能与数据兼容，换编译快、支持热重载的语言重构实现。AI 全砍，单人计时。GPLv2-or-later，移植代码保留原作者署名。

## 特性

### 物理
- SimuV2.1 完整移植（500Hz 步进），与原版遥测对账：加速误差 0.026%、刹车 0.116%、转向 0.002%
- SimuV4 功能开关：ABS / TCL / ESP / 单轮制动 / 胎温胎耗 / 空气刹车，全关与 V2.1 黄金 hash 一致
- 确定性回放（逐比特一致）、物理独立线程 + 快照双缓冲
- 黄金 hash 回归：物理指纹 `0efe39548b24880a`（alpha2.3.0 赛道高程修正后重刷，记录在 golden.txt），改画面不误伤物理

### 内容
- 75 条赛道（circuit/road/speedway/dirt/karting，含 Corkscrew、Nordschleife 22.46km）
- 93 台车（22 个等级 23MP1–36GP），ACC 模型 + 贴图 + 引擎声
- 赛道场景加载：建筑/看台/地形，75/75 解析，视锥剔除 + 材质合批
- 内容包脚本拉取（166 包 sha256 校验），不进 git

### 画面（目标 RR3 水准，GT4 打底）
- 自研 RHI 双后端：OpenGL 4.6 / Vulkan 同数学，GL↔Vulkan 运行时 B 键切换（D3D11 代码保留、未启用）
- 动态反射（alpha2.3.0）：AC 式分面摊销环境捕获（每帧 1–2 面）转 equirect 环境图，车漆实时映出赛道场景；MEDIUM/HIGH/ULTRA 预设默认开，设置页 DYN REFL 行可单独开关，关时回退烘焙环境图
- 赛道高程完整解析（alpha2.3.0）：显式 z 与 grade 坡度两种编码都支持，profil 样条 + banking 横向高差 + 真路面法线 + 车身俯仰，Aalborg/Corkscrew/SPA 等起伏赛道不再压平
- 双级联 CSM 阴影 + Blob 柔影（随太阳仰角联动，正午偏深、黄昏柔灰）
- 天空全景/渐变 + 太阳辉光 + 高度雾，场景档：时段（白天/黄昏；黑夜本版隐藏，代码保留）× 天气（晴/阴/雾），菜单与 `--time day|dusk --weather clear|overcast|fog` 可调、settings.cfg 持久化（旧 night 值自动回退白天）
- ACES 色调映射、MSAA 4x、各向异性 8x、程序化路面细节、烘焙 AO
- 车窗浅黑半透明、尾灯自发光、材质分级（草地橄榄绿/护栏高光条/路肩提鲜）
- 近景尾追默认机位，分辨率/全屏 F11

### 开发体验（前端速度第一，后端扎实第一）
- 仪表盘（alpha 1.0.2）：CMRT 极简风，半透明黑面板，彩色转速段条（红线闪烁）、大档位/速度、油门刹车条、方向转角、圈速与 delta（最佳圈参考轨迹）、赛道/车辆/FPS；`graphics.cfg` 里 `dashboard/dashboard_scale/dashboard_alpha` 热调
- 热重载：game.dll 参数 + shader 热重载 + `graphics.cfg` 画面参数热读，改画面不重启
- 常驻验收进程：定格截图批量对照，反射三档 1 秒出图
- 一键验证 `tools/verify.sh`：117 测试 + 黄金 hash + 内容 sweep + backend-test
- Odin 版本锁定 dev-2026-12-nightly，API 严格对齐 core/vendor 源码

### 平台
- Windows / Linux / Android（arm64 APK，Vulkan + 触控）；性能基准 Snapdragon 8s Gen3 至少 60 帧
- 推荐：1080p + GL + HIGH 预设（动态反射开）
- 低配预设 `--preset low`（720p + render_scale 0.5 + MSAA/反射/bloom/AO 关，目标一体机核显 30 帧）；`--preset medium|high|ultra` 同菜单 QUALITY bundle
- 动态分辨率 `--dynamic-res on --dyn-target-ms 33`：帧时 EMA 自动步降 render_scale（下限 0.5），UI 原生分辨率；low 预设默认开
- Android 版已出 APK（alpha2.3.0 起带首帧诊断日志，真机验证中）
- 触控驾驶按钮按住滞回（alpha1.7.0）：拇指漂进转向/油门刹车按钮间隙或边缘外一点不再断油回正，滑入对侧键仍立即切换


## 下载（alpha1.6.1）

到 [Releases](https://github.com/Hoshii-Yang/torcs/releases/tag/alpha-1.6.1) 下载：

- **Windows**：`t-odin-rcs-alpha1.6.1_133-windows-x86_64.zip`，解压整个文件夹，双击 `torcs-odin.exe` 直接玩（内含 SPA 赛道 + 轻量默认车 fun-racer（715kg），启动进主菜单、默认 HIGH 画质 + 动态反射开 + 自动挡开；exe 为 Linux 交叉编译，未经 Windows 真机验证，SmartScreen 提示选「更多信息 → 仍要运行」）
- **Linux**：`t-odin-rcs-alpha1.6.1_133-linux-x86_64.tar.gz`，解压后 `./run.sh`（内容包进游戏 SETTINGS → CONTENT DOWNLOAD 拉取）
- **Android**：`torcs-odin-alpha1.6.1_133-android-arm64.apk`
- 源码包与 `SHA256SUMS-alpha1.6.1_133.txt` 同在 Release 页

画质：设置页 QUALITY 行切换 LOW SPEC / MEDIUM / HIGH / ULTRA，MEDIUM 以上开动态反射；帧数不够就降一档。

## 截图

![LS2 黄昏](docs/shots/hero-ls2-dusk.jpg)
![仪表盘](docs/shots/dashboard-102.jpg)
![菜单主页](docs/shots/menu-alpha-home.jpg)
![黄昏尾追](docs/shots/paint021-hd-dusk.jpg)
![默认尾追](docs/shots/paint021-hd-default.jpg)
![车辆选择](docs/shots/menu-alpha-cars.jpg)
![Boxer](docs/shots/cars-sc-boxer-96.jpg)
![白天](docs/shots/alpha2-scene-day.jpg)
![黄昏](docs/shots/alpha2-scene-dusk.jpg)
![黑夜](docs/shots/alpha2-scene-night.jpg)
![雾](docs/shots/alpha2-scene-fog.jpg)

## 快速开始

```sh
./build.sh release
./build/torcs-odin --menu # 无参数启动也默认进主菜单，预选 SPA（ardennen-spa）+ fun-racer
./build/torcs-odin --res 1920x1080 --backend gl --shadows low --msaa 4 --aniso 8
./build/torcs-odin --track corkscrew --car 36gp-milano-12c36
./build/torcs-odin --time dusk --weather fog
./build/torcs-odin --preset low
```

内容资源（75 赛道 + 93 车，下载约 3.4GB）不随本体小包分发：进游戏
**SETTINGS → CONTENT DOWNLOAD** 点选拉取，进度条显示百分比/速度/剩余时间，
sha256 校验、断点续传（`.part` + Range），完成后自动可用、无需重启
（需 Python 3 在 PATH，游戏调用 `tools/fetch_content.py`）。也可手动跑
`tools/fetch_content.py` / `tools\fetch_content.bat`。

Windows：VS Build Tools（C++ 桌面）+ Odin dev-2026-12-nightly + SDL3 3.2.28 + Python 3：

```bat
build.bat release
build\torcs-odin.exe --menu
```

## 操作

默认车为轻量 fun-racer（715 kg、5 挡），默认赛道为 SPA（ardennen-spa），Aalborg 与 GT-R 等仍在车库可选；未下载内容包时需先跑 CONTENT DOWNLOAD（`reference/` 的 Jarama/Cavallo 仅作基础贴图与引擎声回退）。

驾驶：W/↑ 油门、S/↓ 刹车、A/D 或 ←/→ 转向、空格手刹、E/Q 升降挡（默认开自动挡 AUTO GEAR，E/Q 手动换挡临时干预并暂停自动换挡 3 秒，刹停踩住刹车约 0.3 秒进倒挡；设置页或 `--auto-gear on|off` 切换）；C 切视角（近/远/机盖/保险杠/俯视）、R 重置、P 暂停、Esc/M 菜单、B 切 GL/Vulkan 后端、F11 全屏。菜单：方向键选择、Enter 确认、Esc 返回、PgUp/PgDn 翻页；三主题菜单（XMB / RGUI / WP Metro）设置页切换。

手柄（DualShock 4 / DualSense / Xbox 360 XInput，SDL3 标准映射，热插拔）：左摇杆/十字键转向，R2/RT 油门、L2/LT 刹车（模拟量，右摇杆上下为备用油门/刹车），R1/RB 升挡、L1/LB 降挡，叉/A 油门、圈/B 手刹、方/X 离合、三角/Y 切视角（近/远/机盖/保险杠/俯视），Options/Start 暂停菜单，Share/Back 重置。菜单：十字键/左摇杆选择，叉/A 确认、圈/B 返回、三角/Y 切页、L1/R1 翻页。死区与转向/踏板灵敏度在 `input.cfg` 调（`pad_deadzone`/`pad_trigger_deadzone`/`pad_steer_sensitivity`/`pad_steer_curve`/`pad_pedal_sensitivity`）；设置页 GAMEPAD 行显示当前手柄类型。

开发准则见 `docs/开发准则.md`。

## 许可

GPLv2-or-later。Speed Dreams 代码 GPL、美术 Free Art License 等，内容包许可见 data/assets.json。不向 upstream 提交（NOAI.md 拒绝 genAI 贡献）。
