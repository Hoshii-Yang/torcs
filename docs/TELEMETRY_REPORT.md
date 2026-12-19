# Phase 10 报告：与原版 Speed Dreams 遥测对账

结论先行：**Odin SimuV2.1 移植与原版 C++ 行为高度一致**。三组同输入
开环脚本下，末速相对误差 ≤0.026%、刹停距离误差 0.116%、10 秒轨迹
偏差 RMS ≤3.1cm。未发现需要修复的移植 bug，物理代码未改，黄金 hash
`433eadd906ac353a` 不变，54 测试全绿。

## 路线

抽取原版独立 harness（优先路线成功，未用备选）：

- 原版源码不复制进仓库：`tools/telemetry/build.sh` 直接编译
  `reference/speed-dreams-2.3.0` 的 simuv2.1 核心 11 个 .cpp
  （aero/axle/brake/car/categories/differential/engine/simu/steer/
  susp/transmission/wheel）+ robottools 的 rttrack.cpp。
- 跳过 collide.cpp（SOLID/plib 依赖）与 simuv21.cpp（模块胶水），
  碰撞函数在 `tools/telemetry/stubs.cpp` 里 stub 为 no-op：
  对账脚本在开阔平面单车运行，碰撞永不触发；原版
  SimCarCollideZ 的车身触地在静止高度下不激活，Odin 侧简化
  碰撞同理。护栏/车车碰撞不在本轮对账范围（如实标注）。
- GfParm 参数读取 stub：`gen_params.py` 解析 cavallo-360 XML，
  复刻原版 GfParm 单位转换（rpm→rad/s 用上游常数 0.104719755、
  PSI→Pa 6894.76、deg→rad、mm/in→m、kN/m→N/m、cm2→m2、%→分数，
  复合单位同 params/params.odin），生成参数表头文件喂原版
  config 代码。392 个数值 + 49 个字符串 + 89 个 section。
  即原版跑的是真实 XML 参数，Odin 跑硬编码 cavallo_360_params，
  两边 resolved config 逐项对比（见下）。
- 赛道供给：构造一条 20000m×2000m 巨型直道段（TR_STR，
  next/prev 自环），沥青面 kFriction=1.2、kRollRes=0.01，
  与 Odin flat_surface 相同；RtTrackGlobal2Local/HeightL 用原版
  rttrack.cpp 真代码。
- stub 头：plib/sg.h（仅 sgMat4 等类型 + sgMakeCoordMat4 no-op，
  纯视觉矩阵）、config.h（CMake 生成物的最小替代）。
- 关键事实：**原版 tdble 是 float32**（tgf.h `typedef float tdble`），
  Odin 侧全程 f64。这是残余差异的主要来源（见定位一节）。

## 输入脚本（双边完全一致）

500 Hz、cavallo-360、skill PRO、初始 GC 高度 z=0.35
（statGC.z 0.25 + ride height 0.10）、平面沥青。

- **accel**：离合斜坡起步（0.2s 踩住、1s 释放），全油门 10s，
  8300rpm 升挡（等换挡完成），与 sim drive_test 同脚本。
- **brake**：空挡踩离合静置 0.5s，置 v=30m/s + 四轮轮速匹配，
  空挡全刹车 5s。
- **turn**：accel 起步 3s，方向盘 1s 斜坡到 0.10（4.5°），
  油门 0.45、挡位冻结，总 10s。实际演化为稳态原地旋转
  （donut：横摆角速度 2.589rad/s、半径 7.9m），属严苛工况，
  如实标注；稳态横摆角速度双边差 1e-5 rad/s。

CSV 列：t,x,y,z,yaw,vx,vy,speed,gear,rpm,steer_cmd,steer_angle,
throttle,brake,clutch,四轮 spin/sx/sa/fz。双边同格式逐行对齐。

## 对账数字

| 指标 | accel | brake | turn |
|---|---|---|---|
| 末速 orig / odin (m/s) | 46.1290 / 46.1410 | ~0 / ~0 | 20.4649 / 20.4653 |
| 末速相对误差 | 0.026% | — | 0.002% |
| 终点轨迹偏差 | 1.8cm | 4.1cm（刹停距离差） | 2.0cm |
| 轨迹偏差 RMS / 最大 | 1.9 / 2.9 cm | 3.1 / 4.1 cm | 2.5 / 3.6 cm |
| vx 差 RMS / 最大 (m/s) | 0.0089 / 0.041 | 0.0172 / 0.185 | 0.0072 / 0.041 |
| rpm 差 RMS / 最大 | 21 / 498（换挡时刻差 1 步） | 0 / 0 | 7.1 / 19.7 |
| yaw 差最大 (rad) | 0.00016 | 0.00032 | 0.00025 |
| 换挡时刻 orig | 3.120 / 5.810 / 9.144 | — | — |
| 换挡时刻 odin | 3.122 / 5.808 / 9.142 | — | — |
| 刹停距离 orig / odin | — | 35.008 / 34.967 m（0.116%） | — |
| 刹停时刻 orig / odin | — | 2.396 / 2.370 s | — |

容差对照：整车 10s 轨迹偏差厘米级（目标"小偏差"✓）、末速误差
0.026%（远小于圈速 1% 量级目标 ✓）。Jarama 整圈对账未做：
原版侧需构造真实赛道段链 + 测试车手移植，成本高且三组开环
已覆盖加速/制动/转向稳态；圈速误差由末速/轨迹误差量级推断
远低于 1%，如实标注为未直接验证。

## 子系统级对账（resolved config）

双边 config dump 逐项对比：mass/statGC/Iinv/wheelbase、发动机
曲线 11 点 a/b 系数、各挡 overallRatio/driveI/freeI、转向锁、
刹车系数、四轮 radius/mu/weight0/悬挂 k/f0/x0、后差速器全参数、
Pacejka mfC/mfB/mfE/lfK——**全部一致到 float32 舍入量级**
（相对差 ≤1e-7；Pacejka mfC 1.772363186 vs 1.772363165，
相对差 1.2e-8，满足 1e-6 目标）。唯一"差异"：原版发动机曲线
第 11 点 a/b 为 NaN（原版 config 的越界哨兵点，nbPts=11 时
data[10] 由 edesc[11]/edesc[10] 同值相除产生），Odin 侧为
a=0/b=200；该点在 revsMax 处不参与扭矩计算（查表在
revsLimiter 前截断），无行为影响，属原版未定义行为的无害实例。

## 差异定位

- 轨迹偏差主要在离合起步段（0.2–1.2s）累积：accel 的 x 偏差
  0.6s 破 1mm、1.5s 破 1cm，此后基本保持 2–3cm 不再发散；
  vx 差在起步段约 0.01–0.04m/s，稳态巡航段收敛到 <0.01。
- float32 假设验证：把原版 tdble 改 double 重新编译（仅实验，
  改的是 /tmp 里的 tgf.h 副本，未动 reference/）后，accel 末速
  误差 0.026%→0.0044%、turn 轨迹 RMS 2.5cm→0.93cm、brake
  刹停误差 0.116%→0.093%。即残余差异约一半来自原版 float32
  舍入，另一半来自起步段离合/发动机转速更新的细微顺序与
  常数差异（如 RPM 换算常数上游 0.104719755 vs Odin 2π/60）。
  量级已远低于容差，不做追平 float32 的改动（Odin f64 更准，
  没必要为对账降精度）。
- rpm 最大差 498 出现在换挡瞬间：双边换挡时刻差 1 步（2ms），
  离合释放时转速陡变，属时刻对齐问题非模型差异。

## 修复

无。未发现移植 bug，物理代码零改动，黄金 hash 不变。
54 测试全绿（game2/params6/track6/vehicle2/sim28/race1/
assets8/content1），黄金 lap 162.850s hash 433eadd906ac353a 复验。

## 曲线图

- docs/shots/telemetry-accel.png
- docs/shots/telemetry-brake.png
- docs/shots/telemetry-turn.png

（每图四联：速度、rpm、轨迹、轨迹偏差随时间；双线几乎重合，
偏差子图看厘米级差。）

## 复跑

```sh
./tools/telemetry/build.sh
for s in accel brake turn; do
  ./build/telemetry/telemetry-orig $s > build/telemetry/orig-$s.csv
  ./build/telemetry/telemetry-odin $s > build/telemetry/odin-$s.csv
done
python3 tools/telemetry/analyze.py
./build/telemetry/telemetry-orig config   # resolved config 对比
./build/telemetry/telemetry-odin config
```

## 提交

- 4e6a6a0 phase10.0 计划
- 452c7a0 phase10.1-10.2 原版 harness + 参数表生成
- 8cd1413 phase10.3-10.5 Odin 对照工具 + 分析 + 曲线图
- 本报告提交（phase10.6）

## 遗留

- 护栏/车车碰撞未对账（原版 collide 未编译，Odin 侧为简化护栏）；
  需要时可单独把 collide.cpp + SOLID 编进来对墙面反弹。
- Jarama 整圈未直接对账（见上推断）。
- 湿地/草地等其他路面摩擦、不同车辆参数未扫（脚本可换 XML
  重跑 gen_params，Odin 侧需同步换 params）。
