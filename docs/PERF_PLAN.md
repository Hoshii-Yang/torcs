# Phase 11 渲染性能优化计划（后端）

分工约束：前端画面/菜单/HUD 视觉归用户，本轮不动菜单/HUD 视觉与布局，
后端接口保持稳定（RHI 只做向后兼容扩展）。

环境：960x540、llvmpipe(GL)/SwiftShader(Vulkan) 软件渲染、4 vCPU 配额约
1.5 核。数字只作同机前后对比，不代表真 GPU。

## 小迭代

- 11.0 本计划。
- 11.1 Benchmark 仪表：`--bench`（隐含 autopilot、默认 300 帧、跳过前 60
  帧预热），高精度计时拆物理/阴影录制/主录制/HUD/present，输出帧时间
  mean/p95、draw call、提交三角、session 加载耗时。Jarama + Nordschleife
  × GL/Vulkan，光照+阴影 1024 默认档，基准落盘 docs/perf-baseline.txt。
- 11.2 GL 状态缓存：uniform location 缓存（现每 chunk 4 次
  GetUniformLocation）、program/texture/状态去重、VAO 按 (pipeline,buffer)
  缓存避免每 draw 重设顶点属性。
- 11.3 批处理：场景几何按材质组（纹理/双面/blend/alpha/材质参数）合并
  成大 VBO/IBO，chunk 退化为 index range；RHI 新增 draw_range（GL/Vulkan/
  D3D11 三后端）；可见 chunk 按纹理/材质排序、组内前到后（early-z）。
- 11.4 剔除：分块粒度 500m -> 更细（以 benchmark 定），chunk 预计算
  中心/半径；阴影 pass 距离剔除（阴影半径外不投射）；小物件距离剔除；
  背面剔除复查。报告提交三角变化。
- 11.5 多线程加载：场景纹理解码并行（线程池解码、主线程上传）、场景
  chunk 构建并行化评估；加载时间对比。
- 11.6 物理线程：500Hz 物理独立线程 + 状态双缓冲快照，渲染读快照；
  autopilot/bench 同步模式保证确定性（步进序列不变，黄金 hash 不变）；
  多次跑稳定无崩溃。Vulkan secondary command buffer 评估后决定。
- 11.7 低垂果实：帧内分配审查、present/pacing、纹理 mip 已有则注明。
- 11.8 回归+报告：54 测试、黄金 hash、双后端同机位像素对比、
  backend-test、75 赛道扫测；docs/PERF_REPORT.md + README benchmark 命令。

每项独立验收、独立提交。画面像素对比无回归（平均像素差与 Phase 8/9
后端对比同量级）。
