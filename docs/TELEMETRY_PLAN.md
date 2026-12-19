# Phase 10 计划：与原版 Speed Dreams 遥测对账

目标：验证 Odin SimuV2.1 移植与原版 C++ SimuV2.1（reference/speed-dreams-2.3.0）
行为一致程度，量化误差，定位并修复差异。

## 路线选择（预判，10.1 验证后定稿）

优先：抽取原版 simuv2.1 源码编译独立无头 harness。
- 依赖面：接口头 tgf.h/track.h/car.h/raceman.h/robottools.h/portability.h
  + GfParm 参数读取 + collide 的 SOLID/plib。
- collide.cpp 跳过（SOLID/plib 依赖重），harness 内 stub 碰撞函数；
  平面/赛道表面通过构造 tTrackSeg 链或 stub 赛道查询供给。
- GfParm 用 harness 内的参数表 stub 实现：喂 cavallo XML 的原始值
  + 单位，复刻原版单位转换（或直接喂 SI 值并注明）。
- 原版源码不复制进仓库：构建脚本引用 reference/ 路径编译，
  harness 自有代码放 tools/telemetry/，构建产物不进 git。
备选：完整构建 v2.3.0 simu 模块 / text 模式；再备选子系统函数级对账。

## 小迭代

- 10.0 本计划 + PROGRESS 记录。
- 10.1 原版 harness 骨架：编译 simuv2.1 核心文件（除 simuv21.cpp/collide.cpp）
  + stub 头/函数，链接通过，空跑一帧不崩。
  验收：harness 二进制产出，SimConfig+SimUpdate 单步可跑。
- 10.2 参数供给：cavallo 参数进原版 config（GfParm stub 表），
  与 Odin cavallo_360_params 逐项核对（打印双方 resolved config 对比）。
  验收：resolved 参数表 diff 为零或差异有解释。
- 10.3 双边遥测工具：统一 CSV 格式（t,x,y,z,yaw,vx,vy,speed,gear,rpm,
  steer,throttle,brake,四轮 spin/slip），原版 harness 与 Odin 工具
  （tools/telemetry/odin 侧）同输入脚本三组：
  (a) 直道全油门 10s；(b) 30m/s 全刹车到停；(c) 固定方向盘角稳态转弯
  （+ 可选确定性车手 Jarama 一圈，若原版赛道供给可行）。
  初始状态、步长 500Hz、换挡策略两边一致并写明。
  验收：六份 CSV 产出，格式一致。
- 10.4 对账分析：python 脚本算末速/刹停距离时间/轨迹偏差 RMS 与最大/
  换挡时刻差/转速差，生成对比曲线 PNG 存 docs/shots/。
  验收：数字表 + 图产出。
- 10.5 差异定位与修复：误差超容差（子系统 1e-6 相对、10s 轨迹小偏差、
  圈速 <1%）的逐项定位（参数映射/积分顺序/初始状态/赛道几何），
  能修的修；黄金 hash 若变必须有对账依据并说明。
  验收：修复后复跑对账，误差收敛或遗留有解释；全测试绿。
- 10.6 报告 docs/TELEMETRY_REPORT.md + README 复跑命令 + PROGRESS。

约束：不 push、不 sudo、不改 reference/ 内容、不向上游提交；
原版构建产物与 CSV 大文件不进 git（小结表/图进 docs）。
