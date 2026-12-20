# T-Odin-RCS

**当前版本：alpha2.0.0_94**

**The Odin Racing Car Simulator（TORCS，风格化写法 T-Odin-RCS）**：用 Odin 重写 TORCS / Speed Dreams。保留原版功能与数据兼容，换编译快、支持热重载的语言重构实现。AI 全砍，单人计时。GPLv2-or-later，移植代码保留原作者署名。

## 特性

### 物理
- SimuV2.1 完整移植（500Hz 步进），与原版遥测对账：加速误差 0.026%、刹车 0.116%、转向 0.002%
- SimuV4 功能开关：ABS / TCL / ESP / 单轮制动 / 胎温胎耗 / 空气刹车，全关与 V2.1 黄金 hash 一致
- 确定性回放（逐比特一致）、物理独立线程 + 快照双缓冲
- 黄金 hash 回归：物理指纹 `433eadd906ac353a`，改画面不误伤物理

### 内容
- 75 条赛道（circuit/road/speedway/dirt/karting，含 Corkscrew、Nordschleife 22.46km）
- 93 台车（22 个等级 23MP1–36GP），ACC 模型 + 贴图 + 引擎声
- 赛道场景加载：建筑/看台/地形，75/75 解析，视锥剔除 + 材质合批
- 内容包脚本拉取（166 包 sha256 校验），不进 git

### 画面（目标 RR3 水准，GT4 打底）
- 自研 RHI 三后端：OpenGL 4.6 / Vulkan / D3D11 同数学，GL↔Vulkan 运行时 B 键切换
- 烘焙环境反射（静态 env map + Fresnel + 金属漆片 + 清漆高光带），非实时反射
- 双级联 CSM 阴影 + Blob 柔影（随太阳仰角联动，正午偏深、黄昏柔灰）
- 天空全景/渐变 + 太阳辉光 + 高度雾，场景档：时段（白天/清晨/黄昏/黑夜）× 天气（晴/阴/雾），菜单与 `--time day|dusk|night --weather clear|overcast|fog` 可调、settings.cfg 持久化（黑夜车头锥光待 shader，尾灯辉光已增强）
- ACES 色调映射、MSAA 4x、各向异性 8x、程序化路面细节、烘焙 AO
- 车窗浅黑半透明、尾灯自发光、材质分级（草地橄榄绿/护栏高光条/路肩提鲜）
- 近景尾追默认机位，分辨率/全屏 F11

### 开发体验（前端速度第一，后端扎实第一）
- 仪表盘（alpha 1.0.2）：CMRT 极简风，半透明黑面板，彩色转速段条（红线闪烁）、大档位/速度、油门刹车条、方向转角、圈速与 delta（最佳圈参考轨迹）、赛道/车辆/FPS；`graphics.cfg` 里 `dashboard/dashboard_scale/dashboard_alpha` 热调
- 热重载：game.dll 参数 + shader 热重载 + `graphics.cfg` 画面参数热读，改画面不重启
- 常驻验收进程：定格截图批量对照，反射三档 1 秒出图
- 一键验证 `tools/verify.sh`：55 测试 + 黄金 hash + 内容 sweep + backend-test
- Odin 版本锁定 dev-2026-12-nightly，API 严格对齐 core/vendor 源码

### 平台
- Linux / Windows（VS Build Tools + SDL3），目标硬件 i7-4702MQ / GTX 950M 2GB / 8GB
- 推荐：1080p + GL + shadows low + MSAA4 + aniso8
- 低配预设 `--preset low`（720p + render_scale 0.5 + MSAA/反射/bloom/AO 关，目标一体机核显 30 帧）；`--preset medium|high|ultra` 同菜单 QUALITY bundle
- 动态分辨率 `--dynamic-res on --dyn-target-ms 33`：帧时 EMA 自动步降 render_scale（下限 0.5），UI 原生分辨率；low 预设默认开
- 手机版理论可行（Android+Vulkan）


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
./build/torcs-odin --menu
./build/torcs-odin --res 1920x1080 --backend gl --shadows low --msaa 4 --aniso 8
./build/torcs-odin --track corkscrew --car 36gp-milano-12c36
./build/torcs-odin --time night --weather fog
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

驾驶：方向键/WASD、手柄；R 重置、P 暂停、M 菜单、B 切后端、F11 全屏、T 场景、L 光照。菜单：Tab 切列、↑↓ 选择、PgUp/PgDn 翻页、Enter 进入（alpha 主菜单已落地：GT蓝/静态背景/键盘手柄/英文/持久化）。

手柄（DualShock 4 / DualSense / Xbox 360 XInput，SDL3 标准映射，热插拔）：左摇杆/十字键转向，R2/RT 油门、L2/LT 刹车（模拟量，右摇杆上下为备用油门/刹车），R1/RB 升挡、L1/LB 降挡，叉/A 油门、圈/B 手刹、方/X 离合、三角/Y 切视角（近/远/俯视），Options/Start 暂停菜单，Share/Back 重置。菜单：十字键/左摇杆选择，叉/A 确认、圈/B 返回、三角/Y 切页、L1/R1 翻页。死区与转向/踏板灵敏度在 `input.cfg` 调（`pad_deadzone`/`pad_trigger_deadzone`/`pad_steer_sensitivity`/`pad_steer_curve`/`pad_pedal_sensitivity`）；设置页 GAMEPAD 行显示当前手柄类型。

开发准则见 `docs/开发准则.md`。

## 许可

GPLv2-or-later。Speed Dreams 代码 GPL、美术 Free Art License 等，内容包许可见 data/assets.json。不向 upstream 提交（NOAI.md 拒绝 genAI 贡献）。
