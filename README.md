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
./build.sh test      # 全部单元测试（52 个）
./build.sh golden    # 无头黄金圈回归 build/golden
./build.sh           # 热重载 host + game.so + client
```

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
```

渲染后端：默认 `gl`（OpenGL 4.6，验证最全）；`--backend vulkan` 走
SDL surface + swapchain 双帧同步；驾驶/菜单中按 **B** 运行时
GL ↔ Vulkan 切换（保留所选赛道/车辆与比赛进度）。窗口可拖拽 resize，
两后端都处理。后端细节与验证见 docs/BACKEND_REPORT.md。
```

赛道默认加载官方 ACC/AC 场景（建筑/看台/地形/树木，75/75 可解析，
见 docs/SCENE_REPORT.md）；驾驶中 T 键切换场景/ribbon。

菜单：Tab/←→ 切列（赛道/车辆），↑↓ 选择，PgUp/PgDn 翻页，
Enter 加载所选进入驾驶，M 回菜单，Esc 退出。
驾驶：WASD/方向键，Q/E 换挡，空格手刹，R 重置，P 暂停，B 切后端。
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
