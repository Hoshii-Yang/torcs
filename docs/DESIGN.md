# TORCS Odin 重构 — 设计草案

日期：2026-12-18
状态：语言已拍板（Odin + raylib），未开始写代码（用户明确：先别开工）

工作纪律（用户编程真理两条）：
1. 事无巨细写好 implement plan，再动手；
2. 每个大任务分成 NaN 个小迭代（拆到足够多、足够小），逐个验证，保证代码质量。

本文是设计草案。正式开工前需另写事无巨细的 implement plan 并经用户确认。

## 总目的与动机

重构 TORCS（The Open Racing Car Simulator）：保留 TORCS 的功能、数据格式与
AI 车手（robot）玩法，而不是从零做一款山寨赛车游戏。

真实动机：TORCS 项目太大、构建老、迭代慢；换一种编译更快、支持热重载的
语言重写，缩短迭代周期。「Rust 重写万物」只是比喻，Rust 因编译慢、热重载
受限已被排除；C# + Godot、Zig、TypeScript 亦已比较过。

## 语言决策（2026-12-18 用户拍板）

**Odin + raylib。**

理由：
- 编译快，语言简单、接近 C，移植 simuv2 的公式型代码顺手；
- 热重载是成熟社区玩法：主程序（cradle）加载游戏动态库，改代码后只重编
  动态库，运行中的游戏换新代码、保留同一块 Game_Memory 状态；
- raylib 是 Odin 自带 vendor 绑定（vendor:raylib），窗口/输入/3D/声音一站式；
- 标准库有 core:encoding/xml（TORCS 配置全是 XML）、core:math/linalg。

风险与对策：
- Odin 无 1.0、按月发 dev-YYYY-MM 版，标准库会变 → 锁定具体版本
  （当前最新 dev-2026-12），升级单独走一个小迭代并跑全测试；
- 无中央包管理器，依赖靠 vendor/子模块 → 第三方代码直接进仓库并记录来源；
- 1214 的 Odin 语料少、易写错 → 每次派活附版本说明与可编译的接口骨架，
  Muse 必须本地编译+测试验收，不信口头完成；
- 手动内存管理 → 模拟状态用 plain data + arena/固定容量数组，
  热路径零分配；所有权规则写进 implement plan。

## 许可证注意

TORCS 代码为 GPLv2（个别文件允许更高版本），部分美术素材许可证不同。
移植原代码属于演绎作品，新工程应继续用 GPLv2 兼容许可证并保留原作者署名。
若想用宽松许可证，必须 clean-room 且不复制原代码与素材——是否接受 GPLv2
仍待用户确认（见「待拍板」）。

## 架构草案

Odin package = 目录。模拟核心不依赖 raylib，可无头运行与测试：

| package | 对应原模块 | 职责 |
|---|---|---|
| `params` | txml + GfParm | TORCS XML 参数解析，兼容车辆/赛道/比赛配置 |
| `track` | modules/track | 赛道分段几何、路面属性、空间查询 |
| `vehicle` | modules/simu/simuv2 | 车辆动力学：发动机、变速箱、差速器、悬挂、轮胎、气动、损伤 |
| `collision` | SOLID 2.0 | 车-赛道、车-车碰撞；自研分段/胶囊体方案 |
| `robot` | robottools + drivers | AI 车手接口：init(track) / drive(state) -> ctrl |
| `race` | raceengineclient / raceman | 比赛流程、圈速、判罚、成绩、回放与遥测 |
| `client` | ssggraph + client | raylib 渲染、输入、声音、菜单（唯一依赖 raylib 的层） |
| `host` | 新增 | 热重载 cradle：加载/重载游戏动态库，持有 Game_Memory |

关键原则：
- 固定步长模拟：原版物理 500 Hz（dt=0.002s），robot 决策 50 Hz（0.02s）；
- 确定性优先：同输入同结果，每 tick 状态可哈希，用于回放与黄金测试；
- 不用通用物理引擎的车辆控制器替代 simuv2，避免手感与数据兼容性漂移；
- 热重载边界：持久状态全部放进 host 持有的 Game_Memory（plain data），
  动态库内不留跨重载的全局状态与函数指针；改结构体布局需重启，要明说；
- release 版不带热重载 machinery，游戏代码静态链入。

## 里程碑草案（待 implement plan 细化为小迭代）

- M0 基准：原版 TORCS 本机编译跑通，无头跑一场比赛导出遥测黄金数据；
  同时装 Odin 锁定版，验证热重载模板在本机（Linux）跑通。
- M1 数据层：params + track，真实车辆/赛道 XML 解析测试。
- M2 物理核心：vehicle 移植 simuv2 子集，单车轨迹与原版黄金数据对账。
- M3 AI 与比赛：robot 接口 + 移植一个简单 robot，多车比赛计圈跑通（无头）。
- M4 客户端：raylib 渲染赛道网格、追逐视角、键盘驾驶，热重载调参。
- M5 内容兼容：更多车辆/赛道、.ac 模型加载或转 glTF、声音、菜单、锦标赛。
- M6 收尾：碰撞/损伤/进站补全，release 构建，发布。

## 分工与 1214 使用方式

- Muse：写 implement plan、拆小迭代、定接口与测试、本地编译验收、黄金对账。
- DeepSeek V4.1 Flash 1214（WorkBuddy 网页版，2026-12-31 前免费）：
  按小迭代逐个写实现，每次任务带规格、接口骨架与测试，不一次性交付大任务。
- 本机现状（2026-12-18 实测）：无 Odin 工具链；有 git、cmake 3.28、g++ 13.3。
  Linux 上 Odin 链接需要 clang，开工前需核查/安装。

## 兼容目标（讨论中，2026-12-18）

兼容分六层，成本与价值差别极大，不可笼统说「全兼容」：

- L0 物理行为兼容：同车同赛道同输入，轨迹/圈速与原版在容差内（黄金测试）。
  逐 bit 一致初期不承诺（浮点顺序、原版未定义行为都会造成漂移）。
- L1 数据读取兼容：原版赛道 XML（分段、路面、pit）、车辆 XML（发动机扭矩曲线、
  变速箱、悬挂、轮胎、气动）、categories、比赛配置。价值最高，建议必做。
- L2 素材兼容：.ac/.acc 模型、贴图、声音。初期可由赛道 XML 生成网格、
  车辆用占位模型，ACC 加载/转 glTF 后置。
- L3 robot 源码级 API 兼容：Odin 接口语义对齐 rbNewTrack/rbNewRace/rbDrive/
  rbPitCmd/rbEndRace，老 robot 靠翻译移植。建议必做（TORCS 的灵魂）。
- L4 SCR 网络协议兼容：UDP 传感器/执行器接口，服务 RL/AI 研究。可选后置。
- L5 旧 robot DLL 二进制兼容：需精确复刻 C ABI 结构体布局与 tgf/robottools
  符号，成本极高。建议初期明确不做，后期视需求加 C ABI shim。
- L6 配置/存档/菜单兼容：价值低，用自有格式；比赛配置可做导入。

建议的 MVP 兼容契约：L1 + L3 必做，L0 容差对账，L2 后置，
L4 可选，L5/L6 初期不做。待用户确认优先级（内容 / AI / 全兼容 / 只保手感）。

## 待拍板

1. 兼容目标：按上节分层取舍，用户确认优先级。
2. 许可证：接受 GPLv2，还是要宽松许可证（则须 clean-room）？
3. 目标平台：先 Linux（本机）还是 Windows 优先？用户本地机器系统待确认。
4. 是否现在就写事无巨细的 implement plan（仍不写代码）？

## 追加决策（2026-12-18 晚）

### 图形：原生三后端
用户要求原生支持 OpenGL 4.6、Vulkan、D3D11。
- raylib 只有 OpenGL 后端（最高 4.3），无 Vulkan/D3D → 不再做渲染层
  （至多借鉴其热重载模板结构；窗口/输入改 SDL3 或 GLFW，音频 miniaudio）。
- Odin 官方 vendor 绑定齐全：vendor:OpenGL（core profile 至 4.6）、
  vendor:vulkan、vendor:directx/d3d11，可自研薄 RHI 三后端；
- 备选 bgfx（C99 API）：D3D11/Vulkan/OpenGL 后端齐全，OpenGL 可配 4.6，
  shaderc 一份 GLSL 方言编译到各后端；代价是引入 C++ 依赖与离线 shader 管线；
- sokol_gfx：D3D11 有、Vulkan 实验性、GL 仅 4.1/4.3，不满足 4.6 硬要求；
- SDL_GPU：只有 Vulkan/D3D12/Metal，无 OpenGL 与 D3D11，不满足。
- 待确认：「原生」指自研三后端，还是接受 bgfx 这类抽象层下的原生后端；
  以及三后端是否都要在首版交付，还是先一个、其余按小迭代补齐。

### AI：用户倾向砍掉
用户原话「AI 我反而想要砍了」。砍的程度待确认：
- 方案甲：无 AI 对手，单人计时/练习为主；
- 方案乙：保留简单内置 AI 对手，但砍 robot API、SCR 协议与老 robot 兼容。
无论哪种，L3/L4/L5 兼容层均取消，robot package 改为内置 driver 或删除。

### 物理基线：Speed Dreams SimuV2.1（用户拍板）
- 先移植 SimuV2.1 核心：官方冻结、车辆参数按它调校、对账目标明确；
- SimuV4 的功能开关（单轮制动/ABS-TCL-ESP/轮胎温度磨损/空气刹车等）
  后续按小迭代逐个加，每项独立验证；
- SimuV2、SimuV3 不做；
- 数据格式按 Speed Dreams（TORCS 超集，顺带兼容 TORCS 内容）。

### AI 与渲染（用户拍板）
- AI 全砍：无 AI 对手，单人计时/练习为主；robot API、SCR、老 robot 兼容取消。
- 渲染自研 RHI；OpenGL 4.6 / Vulkan / D3D11 三后端不急，先留接口，
  后端按小迭代逐个实现（首个后端待 plan 定，建议 OpenGL 4.6 先行）。
- Speed Dreams 仓库克隆到 reference/speed-dreams 作为移植参照（不进本项目仓库）。
