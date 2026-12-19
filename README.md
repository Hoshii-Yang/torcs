# TORCS-Odin

用 Odin 重写 TORCS / Speed Dreams：移植 SimuV2.1 物理、自研 RHI
（OpenGL 4.6 / Vulkan 双后端可运行时切换，D3D11 框架对齐待 Windows
实机）、SDL3 窗口输入、AI 全砍（单人计时）。GPLv2-or-later
（移植代码保留原作者署名）。

## 构建

依赖：Odin（dev-2026-12，默认 `~/workspace/tools/odin/odin`，可用
`ODIN=` 覆盖）、SDL3（默认 `~/workspace/tools/sdl3`）。

```sh
./build.sh release   # 发布版单二进制 build/torcs-odin
./build.sh client    # 开发版客户端 build/client
./build.sh test      # 全部单元测试（54 个）
./build.sh golden    # 无头黄金圈回归 build/golden
./build.sh           # 热重载 host + game.so + client
```

## Windows 从零构建与运行

目标硬件 i7-4702MQ / GTX 950M 2GB / 8GB RAM 已按此校准（见
docs/PERF_REPORT.md 估算）。仓库路径不要带空格（链接参数不带引号传路径）。

1. **MSVC + Windows SDK**：装 Visual Studio Build Tools，勾选
   「使用 C++ 的桌面开发」（Odin 在 Windows 上靠 MSVC 链接器）。
2. **Odin（版本锁定 dev-2026-12-nightly）**：到
   https://odin-lang.org/docs/nightly/ 下载 2026-12 的
   `odin-windows-amd64-nightly+2026-12-DD.zip`，解压到如 `C:\Odin`
   并加入 PATH（或设环境变量 `ODIN=C:\Odin\odin.exe`）。月度版
   `dev-2026-12`（github.com/odin-lang/Odin/releases）是最接近的
   稳定版；其他版本未验证，`vendor:sdl3` 绑定可能对不上，构建脚本
   会打印版本并对非 dev-2026-12 给警告。`odin version` 应显示
   `dev-2026-12-nightly:...`。
3. **SDL3 3.2.28（VC 开发包）**：约定放在 `third_party\sdl3`
   （即 `third_party\sdl3\lib\x64\SDL3.lib` 存在）。构建脚本
   检测不到时会询问是否自动下载
   https://github.com/libsdl-org/SDL/releases/download/release-3.2.28/SDL3-devel-3.2.28-VC.zip
   并解压改名到位；也可手动下载、把 `SDL3-3.2.28` 文件夹改名为
   `third_party\sdl3`，或设 `SDL3_DIR` 指向已有 SDL3 开发树。
4. **Python 3**（拉内容用）：python.org 安装，勾选 py launcher。
5. **拉内容**（约 3.4GB 下载、解压约 5.1GB，进 gitignore 的 `data/`）：
   `tools\fetch_content.bat`（内部是跨平台的 `tools/fetch_content.py`，
   纯标准库，sha256 逐项校验，重复跑跳过已拉的）。
   基础资产 Jarama/Cavallo 与共享纹理在 `reference\speed-dreams-data`
   （不在 git 里，约 400MB），从已有副本拷过来；没有它时只要 `data/`
   拉全也能跑，个别共享纹理缺失会退化为纯色。
6. **构建**：`build.bat release`（cmd）或 `.\build.ps1 release`
   （PowerShell），产物 `build\torcs-odin.exe`，脚本自动把
   `SDL3.dll` 拷到 exe 旁边。`build.bat test` 跑全部单元测试。
7. **运行**（在仓库根目录跑，内容路径 `data/`、`reference/` 按
   工作目录解析）：

```bat
build\torcs-odin.exe --menu
build\torcs-odin.exe --res 1920x1080 --backend gl --shadows low
```

推荐参数（GTX 950M 2GB）：`--res 1920x1080 --backend gl --shadows low`
（1024 阴影图）；帧率不够降 `--res 1280x720` 或 `--shadows off`，
2GB 显存下不要 `--shadows high`。GL 4.6 需较新驱动（Maxwell 支持
GL4.6）；`--backend vulkan` 运行时从驱动加载 `vulkan-1.dll`，
`--backend d3d11` 为框架对齐、待实机验证。F11 全屏切换（无边框、
桌面分辨率），B 切 GL/Vulkan。

打包分发：`package.ps1`（Windows）或 `package.sh` 产出
`dist/torcs-odin/`（exe + SDL3.dll + README + 依赖清单 +
fetch_content 工具；exe 未构建时放 EXE_MISSING.txt 说明）。
5GB 内容包不进包，目标机上跑 `tools\fetch_content.bat` 单独拉；
`package.ps1 -WithBase` / `package.sh --with-base` 额外带上
`reference\speed-dreams-data` 基础资产。

## 内容（75 条赛道 + 93 台车）

Speed Dreams 2.4 起内容拆仓：`speed-dreams-data` 只是 base assets
（Jarama + sc-cavallo-360，在 `reference/`），其余赛道/车辆由官方资产库
索引。拉完整内容（约 3.4GB 下载、解压约 5.1GB，进 gitignore 的 `data/`）：

```sh
python3 tools/fetch_content.py   # 74 赛道 + 92 车，sha256 逐项校验
```

内容许可证以 `data/assets.json` 每项标注为准（绝大多数 Free Art
License，少数 CC-BY/GPL），作者署名也在该文件里。盘点见
`data/MANIFEST.txt`，兼容性扫测：

```sh
./build.sh sweep && ./build/sweep            # 赛道几何 + 车辆参数扫测
./build/sweep --scenes                       # 75 条赛道场景解析/对齐/纹理扫测
```

## 运行

```sh
./build/torcs-odin --menu                          # 菜单真选择
./build/torcs-odin --track corkscrew --car 36gp-milano-12c36
./build/torcs-odin --list                          # 列出全部内容
./build/torcs-odin                                 # Jarama + Cavallo 360
./build/torcs-odin --autopilot --frames 900 --screenshot out.ppm
./build/torcs-odin --scene off               # 程序 ribbon 而非官方 ACC 场景
./build/torcs-odin --backend vulkan          # Vulkan 后端（默认 gl）
./build/torcs-odin --backend d3d11           # 仅 Windows 构建；Linux 回退 gl
./build/torcs-odin --time dusk               # 时段预设 noon|morning|dusk
./build/torcs-odin --sun 120,25              # 太阳方位/高度（度）
./build/torcs-odin --shadows high            # 阴影 off|low(1024)|high(2048)
./build/torcs-odin --lighting off            # 关光照（纯纹理色）
./build/torcs-odin --bench --track jarama    # 性能基准（autopilot 300 帧）
./build/torcs-odin --physics-thread off      # 物理回主线程（默认独立线程）
./build/torcs-odin --res 1920x1080           # 窗口分辨率（默认 960x540）
./build/torcs-odin --fullscreen              # 启动全屏（F11 运行时切换）
```

光照/天空/阴影：太阳方向与环境光默认取赛道 XML 的 Graphic 段
（light position / ambient / diffuse / background），天空优先用赛道
自带 `background-sky.png` 全景（32 条赛道有），其余程序渐变；
距离雾与地平线色衔接。阴影为跟随车辆的单级联 shadow map
（正交半径 95m、3x3 PCF、alpha-test 树木正确镂空投射），默认
1024。驾驶中 **L** 键开关光照。GL 与 Vulkan 等价实现，细节与
性能数字见 docs/LIGHTING_REPORT.md。

渲染后端：默认 `gl`（OpenGL 4.6，验证最全）；`--backend vulkan` 走
SDL surface + swapchain 双帧同步；驾驶/菜单中按 **B** 运行时
GL ↔ Vulkan 切换（保留所选赛道/车辆与比赛进度）。窗口可拖拽 resize，
两后端都处理。后端细节与验证见 docs/BACKEND_REPORT.md。

性能：500Hz 物理独立线程（快照双缓冲，`--physics-thread off` 可关）、
场景几何按材质组合并大缓冲 + 可见集排序/剔除、纹理解码并行化。
`--bench` 输出分阶段帧时间/draw/三角/加载耗时，方法与数字见
docs/PERF_REPORT.md（含 GTX 950M 2GB 目标硬件估算）。
```

赛道默认加载官方 ACC/AC 场景（建筑/看台/地形/树木，75/75 可解析，
见 docs/SCENE_REPORT.md）；驾驶中 T 键切换场景/ribbon。

菜单：Tab/←→ 切列（赛道/车辆），↑↓ 选择，PgUp/PgDn 翻页，
Enter 加载所选进入驾驶，M 回菜单，Esc 退出。
驾驶：WASD/方向键，Q/E 换挡，空格手刹，R 重置，P 暂停，B 切后端，L 开关光照，F11 全屏切换（菜单中同样有效）。全屏为 SDL3 无边框全屏（桌面分辨率，不切显示模式），退出恢复原窗口尺寸；`--res` 决定窗口模式尺寸。HUD/菜单按宽高比校正缩放，16:9 下与原布局一致。
手柄：左摇杆转向，RT 油门，LT 刹车。

赛道分类：circuit 22（含 Jarama）/ road 19 / speedway 17 / dirt 13 /
karting 2 / gprix 1 / development 1。
车辆分类：23MP1、36GP、67GP、Supercars、SRW、LS-GT1/GT2、SD-GTP、
TRB1、TA50、Stock、RS、MP5、MPA11/12 等 22 类。

## 结构

- `params/` Speed Dreams 参数 XML 解析（SI 单位转换）
- `track/` 赛道分段几何与空间查询
- `vehicle/` 车辆参数映射
- `content/` 内容目录扫描（data/ + base assets）
- `sim/` SimuV2.1 物理移植（500 Hz）+ vehicle XML 转物理参数
- `race/` 物理-赛道桥接、测试车手、圈速、回放
- `rhi/` 渲染硬件接口 + GL46/Vulkan/D3D11 后端（shader 源在 `rhi/shaders/`）
- `client/` SDL3 客户端（驾驶/HUD/菜单/声音）
- `assets/` ACC 车模 + 赛道场景解析、SGI 纹理解码、场景对齐配准
- `tools/fetch_content.py` 拉完整内容包；`tools/sweep` 兼容性扫测；
  `tools/vkprobe` Vulkan 像素/窗口探针；`tools/spirv` SPIR-V 生成脚本
- `host/` + `game/` 热重载模板
- `docs/` 设计、implement plan、进度、晨报、内容/场景/后端报告

## 遥测对账（与原版 SimuV2.1）

原版 C++ SimuV2.1 抽独立无头 harness 与 Odin 物理同输入对账，
见 docs/TELEMETRY_REPORT.md。复跑：

```sh
./tools/telemetry/build.sh
for s in accel brake turn; do
  ./build/telemetry/telemetry-orig $s > build/telemetry/orig-$s.csv
  ./build/telemetry/telemetry-odin $s > build/telemetry/odin-$s.csv
done
python3 tools/telemetry/analyze.py
```

## 开关全表（Phase 13 更新）

| 开关 | 说明 | 默认 |
|---|---|---|
| `--backend gl\|vulkan\|d3d11` | 渲染后端（B 键 GL↔Vulkan 运行时切换） | gl |
| `--res WxH` / `--fullscreen` | 窗口分辨率 / 全屏（F11 切换） | 960x540 |
| `--menu` / `--track <id>` / `--car <id>` / `--list` | 菜单 / 指定赛道车辆 / 列内容 | jarama + cavallo |
| `--lighting on\|off`（L 键） | 光照总开关 | on |
| `--shadows off\|low\|medium\|high` | 阴影关/1024/1536/2048 | low |
| `--time noon\|morning\|dusk` / `--sun 方位,高度` | 时段预设 / 太阳方向 | 赛道 XML |
| `--msaa off\|2\|4\|8` | MSAA 抗锯齿（GL 默认帧缓冲，驱动无多采样 visual 时自动回退；Vulkan 多采样附件+resolve，设备钳制） | 4 |
| `--aniso off\|4\|8\|16` | 各向异性过滤（三后端） | 8 |
| `--tonemap on\|off` | ACES 色调映射（HUD/菜单不参与） | on |
| `--exposure <f>` / `--temperature <-1..1>` | 曝光 / 色温（负冷正暖） | 0.95 / 0.15 |
| `--height-fog <f>` | 高度雾强度（0=纯距离雾） | 0.35 |
| `--cascades on\|off` | 双级联 CSM 阴影（近 36m + 远 170m） | on |
| `--bloom on\|off\|<强度>` | 太阳辉光（解析式 bloom 替代） | 0.55 |
| `--reflections on\|off\|<强度>` | GT 式烘焙环境反射（静态等距柱状环境图+Fresnel，非实时） | 0.7 |
| `--sky-saturation <值>` | 天空饱和度校准（1=原始全景/背景色，GT4 式通透蓝） | 2.0 |
| `--scene on\|off\|both`（T 键） | ACC 场景 / ribbon | on |
| `--autopilot --frames N --screenshot <png>` | 无头确定性驾驶+截图 | — |
| `--bench` | 性能基准（帧时间/draws/三角/CPU 分段） | — |
| `--backend-test` | 后端切换+resize+全屏脚本检查 | — |
| `--hot-reload [--game-lib <path>]` | game.so 热重载驾驶循环 | off |
| `--physics-thread on\|off` | 500Hz 物理独立线程 | on |

后端矩阵：GL 4.6（请求，自动回退 4.5/4.3）与 Vulkan 均完整
（场景/光照/阴影/MSAA/各向异性/色调映射）；D3D11 接口与 HLSL
对齐、windows_amd64 对象代码生成通过，未实机（swapchain 见
工程轮）。推荐档（GTX 950M 2GB）：`--res 1920x1080 --backend gl
--shadows low --msaa 4 --aniso 8`；帧数不足先降阴影再降 MSAA。

架构：`client`（SDL 窗口/输入/会话）→ `rhi`（Device vtable，
GL/Vulkan/D3D11 三实现，Frame_Uniforms 帧块 + push 常量）；
`race` 桥接 `sim`（500Hz 物理，独立线程快照）与 `track`；
`content`/`assets` 加载 data/ 内容；`game`+`host` 热重载。
文档索引见 [docs/INDEX.md](docs/INDEX.md)，许可证见
[NOTICE.md](NOTICE.md)，一键验证 `tools/verify.sh`。
