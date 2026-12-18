# Implement Plan — TORCS / Speed Dreams Odin 重写

> 依据编程真理：事无巨细先写 plan；大任务拆 NaN 个小迭代，每项可独立验证。
> 本 plan 经 Hoshii 确认后才开工写代码。

## 已拍板决策（2026-12-18）

- 语言：Odin（编译快 + DLL 热重载），锁定具体版本，升级单独走小迭代
- 物理：先移植 Speed Dreams **SimuV2.1**（参照 `reference/speed-dreams-2.3.0/src/modules/simu/simuv2.1/`，
  共约 4,579 行 C++；2.4.x 起上游已合并为 simuv5，故以 v2.3.0 标签为移植基准）
- 数据：Speed Dreams 格式（TORCS 超集），赛道/车辆 XML 兼容
- AI：全砍。无 AI 对手，单人计时/练习；robot API、SCR、老 robot 兼容取消
- 渲染：自研 RHI，先留接口；OpenGL 4.6 / Vulkan / D3D11 三后端不急，逐个小迭代补
  （首个后端 OpenGL 4.6，Linux 先行验证）
- 窗口/输入：SDL3（Odin vendor 绑定）；音频：miniaudio（后置）
- 许可证：移植原代码属演绎作品，项目按 GPLv2-or-later，保留原作者署名；
  不向上游 Speed Dreams 提交 AI 生成代码（其 NOAI.md 政策）
- 分工：1214（DeepSeek V4.1 Flash）干活时按小迭代派活，附接口骨架与验收测试；
  Muse 本机编译/测试验收，不轻信口头完成

## 架构

```
host/        热重载宿主：加载 game 动态库，持有 Game_Memory（纯数据）
game/        游戏逻辑动态库（可热重载）
  params/    XML 参数解析（Speed Dreams 格式）
  track/     赛道分段几何、路面、空间查询
  vehicle/   SimuV2.1 车辆动力学移植
  collision/ 车-赛道、车-车碰撞（单人版先车-赛道）
  race/      计时、圈速、重生、回放/遥测
  rhi/       渲染抽象接口（后端无关）
    gl46/    OpenGL 4.6 后端（首个）
    vulkan/  Vulkan 后端（后置，留接口）
    d3d11/   D3D11 后端（后置，留接口）
  client/    SDL3 窗口/输入、相机、HUD、菜单
tools/       数据转换、遥测对账、黄金测试生成
reference/   上游参照克隆（不进本项目仓库）
```

- 物理固定步长 500 Hz（dt=0.002s），与 SimuV2.1 一致
- 模拟核心不依赖 SDL/RHI，可无头跑测试
- 热重载边界：持久状态只放 host 持有的 Game_Memory 纯数据；
  动态库不保留跨重载全局量与函数指针；改持久结构体布局需重启并明示
- 发布构建静态链接，不带热重载 machinery

## 小迭代清单

每项格式：目标 → 验收（可独立验证才算完成）。

### Phase 0 — 地基
0.1 安装锁定版 Odin，hello 程序编译运行 → 输出版本号与 hello
0.2 项目 git 仓库初始化，.gitignore 排除 reference/ 与构建产物 → git status 干净
0.3 热重载模板最小版：host 加载 game 动态库，改 game 代码重编译后状态保留
    → 计数器不归零地继续涨
0.4 测试骨架：odin test 跑通一个示例测试 → 全绿
0.5 克隆 speed-dreams-data（赛道/车辆数据）到 reference/ → 能列出赛道与车辆目录

### Phase 1 — 数据层
1.1 params：XML 解析最小子集（section/attnum/attstr/attbool）→ 解析真实车辆 XML 并打印字段
1.2 params：默认值与缺省处理、未知字段容忍 → TORCS 老 XML 也能读
1.3 track：赛道 XML 分段解析（直道/弯道/宽度/路肩/护栏/路面）→ 解析 Corkscrew 并校验总长≈3.608km
1.4 track：分段几何展开（中心线、左右边界、高程、倾斜）→ 闭合误差 < 1e-3 m
1.5 track：空间查询（给定位置求最近分段、横向偏移、路面属性）→ 单元测试覆盖直道/弯道/pit 区
1.6 vehicle 参数：车辆 XML 全字段映射为 Odin 结构体 → 解析一台官方车并与原值逐项对账

### Phase 2 — SimuV2.1 移植（逐文件小迭代）
2.1 carstruct/sim 接口：车辆状态与控制输入结构体 → 编译通过，字段与原版一一对应
2.2 engine：扭矩曲线、转速、断油限转 → 台架测试：全油门转速曲线与原版公式对账
2.3 transmission：变速箱、离合、差速器（differential）→ 换挡转速跌落测试
2.4 wheel：Pacejka 轮胎力 → 给定滑移率/侧偏角，力值与原版公式对账（容差 1e-6 相对）
2.5 susp/axle/steer/brake：悬挂、防倾杆、转向、制动 → 静态压缩量测试
2.6 aero：下压力与阻力 → 速度-下压力曲线对账
2.7 car/simu 主循环：500Hz 积分、载荷转移 → 无头直道全油门 10 秒，速度/距离自洽
2.8 collide：车-护栏/路肩碰撞与损伤 → 撞墙测试不穿透、速度衰减合理
2.9 黄金对账：固定输入脚本跑 Corkscrew 一圈（开环），轨迹与圈速记录为黄金文件
    → 后续每次改动自动回归，漂移超容差即报警

### Phase 3 — 能开（OpenGL 4.6 首个后端）
3.1 RHI 接口定义：device/buffer/texture/pipeline/draw 的后端无关接口 → 接口评审通过（先留接口）
3.2 SDL3 窗口 + OpenGL 4.6 context → 清屏色可改、帧率显示
3.3 RHI gl46 后端：三角形 → 屏幕出三角
3.4 赛道网格由 track 几何生成并渲染 → Corkscrew 全景可见
3.5 占位车辆模型 + 追逐相机 → 车在赛道上、相机跟随
3.6 键盘驾驶（油门/刹车/转向/换挡）接物理 → 能完整开一圈
3.7 HUD：速度、转速、挡位、圈速/最佳圈 → 数据与物理状态一致
3.8 热重载接入驾驶循环：改物理参数/相机参数即时生效 → 不重启、状态保留
3.9 重生/回赛道、暂停、重置计时 → 按键可用

### Phase 4 — 内容与打磨
4.1 .acc 模型加载（或离线转 glTF 后加载）→ 官方车辆模型上车
4.2 赛道贴图与路肩/护栏材质 → 视觉接近原版
4.3 车辆/赛道选择菜单（读 data 目录）→ 能换车换赛道
4.4 声音：引擎声（转速映射）、胎噪、碰撞 → miniaudio 播放
4.5 手柄/方向盘输入（SDL3）→ 轴映射可配
4.6 遥测记录与回放 → 一圈数据可复现

### Phase 5 — 后置后端与 V4 功能（逐个小迭代）
5.1 RHI Vulkan 后端：清屏 → 三角 → 赛道 → 全场景（每步独立验收）
5.2 RHI D3D11 后端：同上（Windows 验证）
5.3 SimuV4 功能开关逐个加：单轮制动、ABS/TCL/ESP、轮胎温度磨损、空气刹车
    → 每项开关关时与 V2.1 黄金文件一致，开时单独测试
5.4 发布构建：静态链接、打包数据、版本号 → 干净机器可运行

## 风险与对策

- 1214 的 Odin 语料少：派活附接口骨架 + 测试，Muse 本机编译验收
- Odin 未到 1.0：锁定版本，升级单独迭代并全量跑黄金对账
- 物理手感漂移：Phase 2.9 黄金文件卡容差，不追逐 bit 一致
- 数据授权：Speed Dreams 素材 Free Art License，保留署名；不混入 TORCS 非自由内容
- 上游 NOAI 政策：本项目独立存在，不向上游提交 AI 生成贡献
