# Phase 11 渲染性能优化报告（后端）

范围：只做后端（RHI/物理/数据层/工具链），未动菜单/HUD 视觉与布局。
计划：docs/PERF_PLAN.md。基准原文：docs/perf-baseline.txt。

## Benchmark 方法

`--bench`：隐含 autopilot（确定性测试车手、固定 1/30s 帧步长），默认
300 帧、跳过前 60 帧预热，高精度计时拆物理/阴影录制/主录制/HUD/
present，输出帧时间 mean/p95、draw call、提交三角、session 加载耗时。
Jarama（小场景）+ Nordschleife（大场景）× GL/Vulkan，光照+阴影 1024
（`--shadows low`），960x540。环境：llvmpipe(GL)/SwiftShader(Vulkan)
软件渲染、4 vCPU 配额约 1.5 核——数字只作同机前后对比，present 段
含软件光栅化等待，不代表真 GPU。

复跑（Vulkan 需 ICD 环境变量）：

```sh
./build.sh release
xvfb-run -a ./build/torcs-odin --bench --track jarama --backend gl --shadows low
VK_ICD_FILENAMES=/opt/meta-chromium/vk_swiftshader_icd.json \
  xvfb-run -a ./build/torcs-odin --bench --track nordschleife --backend vulkan --shadows low
```

## 优化前后对比（帧 mean ms / p95，draws，提交三角，加载 ms）

| 场景/后端 | 优化前 | 优化后 |
|---|---|---|
| Jarama GL | 74.94 / 97.30，52.1 draws，9916 tris，load 1886 | 72.09 / 99.10，74.5 draws，8193 tris，load ~1300-1450 |
| Jarama Vulkan | 200.39 / 274.46，52.1，9916，1307 | 210.68 / 279.34，74.5，8193，1374 |
| Nord GL | 36.99 / 53.24，195.2，66970，2231 | 31.59 / 55.17，180.9，66589，~1800-1930 |
| Nord Vulkan | 101.56 / 157.32，195.2，66970，1996 | 100.84 / 115.69，180.9，66589，1772 |

软件渲染下帧时间被光栅化主导（GL present+main、Vulkan present 占
95%+），CPU 侧收益被淹没；真正的大头在 CPU 阶段拆分里：

- **物理阶段 Nordschleife 8.99 -> 0.34-0.41 ms/帧（约 25x）**：
  test driver 每步全赛道空间查询（无 hint）+ point_at 线性扫描。
  修法：driver 带 query hint、query 窗口 120->32 piece（远距自动
  全扫兜底）、point_at 二分查找（边界语义与线性扫描严格一致）。
  黄金 hash 不变。
- Jarama 物理 1.52 -> 0.25 ms/帧。
- 提交三角 Jarama 9916 -> 8193（-17%，分块 500->200m 自适应）；
  Nord 66970 -> 66589（大场景保持 500m，避免 draw 爆炸：200m 时
  draws 488 且帧时间反而变差，实测后定自适应阈值 80k tris）。
- 场景加载 Jarama 1140 -> 771 ms（纹理解码并行化）；session 总加载
  约 1.9s -> 1.3s。

## 每项优化

1. **CPU 热路径（11.2a）**：见上，物理阶段约 25x。真机上这是
   500Hz 物理+driver 不再吃掉一核的关键。
2. **GL 状态缓存（11.2）**：uniform location 缓存（原每 chunk 4 次
   GetUniformLocation）、program/texture/深度/混合/剔除状态去重、
   VAO 按 buffer 对缓存（原每 draw 重设 4 个顶点属性）。坑：HUD 每帧
   建/删 buffer 时 BindBuffer(ELEMENT_ARRAY_BUFFER) 会污染当前绑定
   VAO 捕获的索引缓冲，已在 create_buffer 先解绑 VAO 并失效相关
   缓存。软件 GL 下帧时间收益小（光栅主导），真机驱动调用减少。
3. **批处理（11.3）**：场景几何按材质组（纹理/双面/blend/alpha/
   材质参数）合并为大 VBO/IBO，chunk 退化为 index range；RHI 新增
   `draw_range`（GL DrawElements offset / Vulkan CmdDrawIndexed
   firstIndex / D3D11 DrawIndexed startIndex，三后端齐）。可见集按
   材质组排序（状态切换最少）+ 组内前到后（early-z），blend 改
   后到前排序。draw call 数本身因分块变细在小场景上升（52->75），
   但每 draw 成本下降且提交三角减少；大场景 draws 195->181。
4. **剔除（11.4）**：分块粒度自适应（<80k tris 用 200m，否则
   500m，bench 实测定的）；chunk 预计算中心/半径；阴影 pass 距离
   剔除（阴影正交半径 95m 外的 caster 不投射，Jarama shadow draws
   64.5->64.0，光锥剔除原本已覆盖大半）；小物件距离剔除（半径
   <8m 且 >900m、<20m 且 >1700m 跳过，雾内基本不可见）。背面剔除
   沿用 double_side 标志复查无误。
5. **多线程加载（11.5）**：场景纹理 4 线程并行解码（stb/SGI+alpha
   扫描），GPU 上传留主线程。Jarama 67 张纹理解码+上传段使场景
   加载 1140->771 ms。打印纹理显存估算（含 mip）：Jarama ~80.7MB、
   Nordschleife ~93.6MB。
6. **物理线程（11.6）**：500Hz 物理独立线程，主线程按累加器投递
   精确步数+手动控制模板，物理线程执行（含 autopilot driver）并
   发布 Car_State 快照双缓冲，渲染只读快照；R/E/Q 走请求队列；
   后端切换/换赛道时停线程再重启。bench/autopilot 等待快照追平
   保证帧序列确定性——验证：物理线程与 `--physics-thread off`
   同帧截图**像素逐位一致**、位置/速度一致。实况驾驶读最新快照
   （<=1 帧延迟）。本机 1.5 核配额下帧时间无明显收益（光栅主导），
   收益在真机多核与帧 pacing 稳定性。Vulkan secondary command
   buffer 未做：录制段仅 0.05-0.2ms/帧，无收益，写明不做。

未做/遗留：纹理压缩（BC）与图集（显存占用已很低，见下节；图集会
破坏 wrap/alpha 语义，收益低）、shader 编译缓存（启动编译 3 个
program，非瓶颈）、HUD 每帧建/删动态 buffer（0.1ms/帧，属前端
相邻代码，未动视觉但可后续改持久 buffer）、LOD（距离剔除已覆盖
小物件）、阴影级联（单级联 95m 沿用）。

## 目标硬件估算：i7-4702MQ + GTX 950M 2GB DDR3 + 8GB DDR3

依据：每帧提交三角 8k（Jarama）-67k（Nord）、draws 75-181、阴影
1024 一遍 caster、960x540 基准下软件渲染 CPU 录制段 GL 主录制
~28ms 里绝大部分是 llvmpipe 光栅化而非命令提交（Vulkan 录制段
0.05ms 可作命令成本下限参考）；物理线程后 CPU 侧物理 ~0.3ms/帧
（本机 1.5 核配额，4702MQ 单核性能更高）。950M（Maxwell，640 核，
DDR3 版带宽约 16GB/s）光栅化 1080p 简单着色（纹理+方向光+PCF
阴影采样）远非瓶颈，瓶颈更可能是 DDR3 显存带宽与老驱动的
draw call 开销。

预期（估算，不确定性 ±50%，未实机验证；笔记本散热降频、DDR3 版
带宽、驱动版本都会影响）：

- **1080p、GL、光照+阴影 low(1024)**：典型赛道约 60-120 fps，
  Nordschleife 等大场景约 45-90 fps。
- 阴影 high(2048)：约打八折；阴影关：再涨约 20-40%。
- Vulkan：命令开销更低，帧数预期与 GL 相当或略高，但 Maxwell
  老驱动 Vulkan 稳定性未知，建议先 GL、Vulkan 作对照。
- 960x540：预期 120+ fps，CPU/present 成为上限。

推荐画质档：**1080p + `--backend gl` + `--shadows low`** 起步；
帧数不足先降阴影（off）再降分辨率。显存：单赛道纹理 81-94MB +
车模/天空/阴影图/帧缓冲，总量 <200MB，2GB 显存绰绰有余，无需
纹理压缩降级档；8GB 内存下加载峰值（解码像素暂存+场景顶点）
约百 MB 量级，安全。950M 支持 GL 4.6/Vulkan 1.3/D3D11（Maxwell），
但驱动较老，若 GL 4.6 context 创建失败客户端已自动回退 4.5/4.3。

## 回归验证

- 54 单元测试全绿（8 包）；黄金 hash `433eadd906ac353a` 不变，
  圈速 162.850s 不变。
- backend-test：GL->resize->Vulkan->resize->GL 不崩，状态保留
  （物理线程启停路径覆盖）。
- 75 赛道场景扫测：75 ok / 9 warn / 0 fail，与优化前一致。
- 双后端同机位像素对比：平均差 0.98、>16 占 0.08%（与 Phase 9
  同量级）；物理线程开/关同帧截图逐位一致。
- bench 多次跑结果稳定，无崩溃。

提交：11.0 计划 -> 11.1 bench 基准 -> 11.2a CPU 热路径 ->
11.2 GL 状态缓存 -> 11.3/11.4 合并批处理+剔除 -> 11.5 并行解码
-> 11.6 物理线程 -> 本报告。均本地提交，未 push。
