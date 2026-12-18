# 晨报 — TORCS-Odin 通宵推进（2026-12-18 夜）

## 结论

**Phase 0–5 全部阶段均已推进到可验收状态**（个别项有如实标注的验证限制，
见下）。今晚共 14 个本地提交、9777 行 Odin 代码、**43 个单元测试全绿**
（game 2 / params 6 / track 4 / vehicle 2 / sim 27 / race 1 / assets 1）。
没有 push 任何远程仓库，没有 sudo，没有动 reference/ 上游克隆。

## 怎么玩

```sh
cd ~/workspace/projects/torcs-odin
./build.sh release
./build/torcs-odin --menu     # 菜单，Enter 开始
```

WASD/方向键驾驶，Q/E 换挡，空格手刹，R 重置，P 暂停，Esc 退出；
手柄左摇杆+RT/LT。赛道 Jarama，车 sc-cavallo-360（官方 ACC 模型+纹理）。

## 各 Phase 验收数字

- **Phase 0**（Freebuff 执行，Muse 复验）：Odin dev-2026-12-nightly:709b1cf；
  热重载 v1→v2 且 counter 20→21 不归零；speed-dreams-data 已克隆
  （注意：只是 base assets——Jarama 一条赛道 + cavallo 一台车，没有 Corkscrew，
  计划里 Corkscrew 3.608km 的验收改用 Jarama）。
- **Phase 1 数据层**：params 容忍解析+SI 单位转换；Jarama **64 段、
  总长 3857.303m、闭合误差 0.824mm**（复刻上游分步积分，常半径积分差 24m）；
  cavallo 参数全映射（1360kg、9000rpm、峰值扭矩 373N·m、6 档+RWD+LSD）。
- **Phase 2 物理**：SimuV2.1 逐文件移植（GPL 头+原作者署名），500Hz；
  直道全油门 10s 末速 **166km/h**、30m/s 刹停 **35.0m**、撞墙不穿透；
  确定性测试车手 Jarama 一圈 **162.850s**、极速 220km/h，
  黄金 hash `433eadd906ac353a`（tools/golden/golden.txt）。
- **Phase 3 可玩核心**：自研 RHI + OpenGL 后端（代码请求 4.6 上下文；
  本机 Mesa llvmpipe 上限 4.5，自动回退，截图验证）、SDL3 3.2.28 自编、
  赛道 ribbon 网格、键盘驾驶+500Hz 累加器、追逐相机、HUD
  （速度/档位/转速/圈速）、R 重置/P 暂停。截图 docs/screenshot-drive.ppm。
- **Phase 4 内容**：ACC 模型加载（23733 顶点）+官方 PNG 纹理上车；
  赛道沥青/路肩/草地分材质纹理；菜单；miniaudio 引擎声（官方 360.wav
  循环、pitch 随转速）；SDL3 手柄轴映射；遥测录制+**逐位确定性回放**
  （30s 回放 hash 一致）。
- **Phase 5**：Vulkan 后端（1166 行，SwiftShader 软件驱动做了真实运行
  验证）；D3D11 后端（`odin check -target:windows_amd64` 通过）；
  SimuV4 六开关（ABS/TCL/ESP/单轮制动/胎温胎损/空气刹车，默认全关时
  黄金 hash 不变，27 测试）；发布构建 `./build.sh release` + README。

## 如实标注的限制/未完成

1. **GL 4.6 未实机验证**：本机软件渲染上限 GL 4.5，代码请求 4.6 并回退；
   在有独显的机器上应直接拿到 4.6。
2. **D3D11 未实机验证**：仅 Windows 目标代码检查通过，需在 Windows 上跑。
3. **Vulkan 仅 SwiftShader 验证**，未接进客户端主循环（客户端默认 GL）；
   三后端切换入口待做。
4. **热重载未进驾驶循环**：host/game.so 模板已验证，客户端仍是静态链接。
5. **手柄/声音无实机验证**：本机无手柄、无声卡（miniaudio 走 null 设备
   启动成功）。方向盘力反馈未做。
6. **内容只有 base assets**：一条赛道一台车；菜单的赛道/车选择是占位
   （数据仓库里就这些）。要更多内容需克隆 speed-dreams 的完整数据包。
7. 测试车手圈速 162.9s 偏慢（纯追踪+曲率限速的粗糙驾驶员，非 AI 对手），
   max 横向偏移 9.4m 有出界；只作回归基线，不代表物理上限。
8. 碰撞是简化护栏平面版（响应公式用原版），车-车碰撞未移植（单人）。
9. `&default-surfaces;` 实体未内联，未定义路面走上游默认值。

## 提交列表

```
40d09fc Phase 5.1-5.3: Vulkan + D3D11 RHI backends, SimuV4 feature switches
df2e240 Phase 5.4: release build + README
bf0cadf Phase 4.3-4.4: menu, engine sound (miniaudio), gamepad axes
a23f324 Phase 4.5: telemetry record + bit-exact deterministic replay
d1e61ca Phase 4.2: textured track materials (asphalt/curb/grass)
bce17f2 Phase 3.6-3.9: keyboard driving, chase cam, HUD, reset/pause
f330e8a Phase 2.9: race binding + deterministic golden lap 162.850s
32a24c1 Phase 2.1-2.8: SimuV2.1 port (16 tests)
3a72888 Phase 4.1: ACC model loader + textured official car
35bb384 Phase 3.4-3.5: track ribbon mesh, placeholder car, camera
23f1780 Phase 3.1-3.3: RHI interface, OpenGL 4.6 backend, SDL3 triangle
347f2e5 Phase 1.1-1.6: params XML, track geometry/query, vehicle params
193c180 Phase 0.3-0.5: hot-reload template, test skeleton, phase0 report
3a7849a Phase 0: initial docs and hello example
```

## 下一步建议

1. 在你的机器（有独显/Windows）上验证 GL 4.6 与 D3D11，顺手试手柄。
2. 拉完整 Speed Dreams 数据包，菜单做成真选择，赛道 ACC 场景加载。
3. 热重载接进驾驶循环（host 持有 Car 状态，game.so 换逻辑）。
4. 三后端切换入口（--backend vulkan/d3d11）+ Vulkan 接客户端。
5. 物理对账：与原版 Speed Dreams 同输入遥测对比，校准差异。
