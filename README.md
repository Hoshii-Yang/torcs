# TORCS-Odin

用 Odin 重写 TORCS / Speed Dreams：移植 SimuV2.1 物理、自研 RHI
（OpenGL 4.6 首个后端，Vulkan/D3D11 后置）、SDL3 窗口输入、AI 全砍
（单人计时）。GPLv2-or-later（移植代码保留原作者署名）。

## 构建

依赖：Odin（dev-2026-12，默认 `~/workspace/tools/odin/odin`，可用
`ODIN=` 覆盖）、SDL3（默认 `~/workspace/tools/sdl3`）。

```sh
./build.sh release   # 发布版单二进制 build/torcs-odin
./build.sh client    # 开发版客户端 build/client
./build.sh test      # 全部单元测试
./build.sh golden    # 无头黄金圈回归 build/golden
./build.sh           # 热重载 host + game.so + client
```

数据：`reference/speed-dreams-data/`（speed-dreams-data 仓库克隆，
base assets：Jarama 赛道 + sc-cavallo-360）。

## 运行

```sh
./build/torcs-odin --menu        # 菜单
./build/torcs-odin               # 直接开跑
./build/torcs-odin --autopilot --frames 900 --screenshot out.ppm
```

操作：WASD/方向键驾驶，Q/E 换挡，空格手刹，R 重置，P 暂停，Esc 退出。
手柄：左摇杆转向，RT 油门，LT 刹车。

## 结构

- `params/` Speed Dreams 参数 XML 解析（SI 单位转换）
- `track/` 赛道分段几何与空间查询
- `vehicle/` 车辆参数映射
- `sim/` SimuV2.1 物理移植（500 Hz）
- `race/` 物理-赛道桥接、测试车手、圈速、回放
- `rhi/` 渲染硬件接口 + GL46/Vulkan/D3D11 后端
- `client/` SDL3 客户端（驾驶/HUD/菜单/声音）
- `assets/` ACC 模型加载
- `host/` + `game/` 热重载模板
- `docs/` 设计、implement plan、进度、晨报
