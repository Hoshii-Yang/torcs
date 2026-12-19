# Phase 8 计划：Vulkan 接进主循环 + 三后端切换

现状（Phase 7 末）：GL 后端在 client 主循环可开（75 赛道场景 + 93 车菜单）；
Vulkan 后端 1166 行仅离屏渲染验证（无 surface/swapchain、begin_frame 懒提交、
u_alpha_test 未接、FS alpha 恒 1）；D3D11 707 行仅 windows_amd64 check。
52 测试全绿，黄金 hash 433eadd906ac353a。

## 小迭代

- 8.0 本计划 + 基线复验（构建/测试/黄金 hash）。验收：计划落盘提交。
- 8.1 RHI 接口扩展：Device vtable 加 end_frame（present）、shutdown、
  capture（RGBA8 回读，行 0 = 画面顶部）；GL 实现三者（end_frame 走注入的
  swap 回调）；Vulkan/D3D11 先接等价语义（flush/readback/释放）。
  client 改用 end_frame + capture 截图，不再直调 GL_SwapWindow/ReadPixels。
  验收：GL 路径行为不变，autopilot 截图与旧图一致（像素级），测试全绿。
- 8.2 Vulkan shader 补全：push constants 加 u_alpha_test（offset 68）；
  FS 实现 alpha-test discard + 输出纹理 alpha（blend 等价 GL）；
  SPIR-V 由仓库内 tools/spirv/gen_spirv.py 手工汇编生成（本机无
  glslangValidator），GLSL 源保留在 client 并在 rhi/shaders/ 存 Vulkan 版
  GLSL 源供将来 glslc 再生成。验收：离屏探针程序验证 alpha-test 挖洞、
  blend 半透明、纹理色（SwiftShader 像素断言）。
- 8.3 Vulkan 窗口化：init_vulkan 增加可选窗口信息（SDL 给的 instance
  扩展 + surface 创建回调）；物理设备选 graphics+present 队列；device
  启用 VK_KHR_swapchain；swapchain（格式/present mode 选择、resize 与
  OUT_OF_DATE 重建）、深度附件、每 swapchain image 一个 framebuffer；
  双帧 in-flight（2 cmd buffer + 2 fence + acquire/render-finished
  semaphore）；begin_frame acquire、end_frame submit+present；
  capture 从当前 swapchain image 回读（present 前拷贝，TRANSFER_SRC）。
  离屏模式保留（无窗口信息时旧行为，供探针/测试）。
  验收：探针窗口化跑 N 帧 present 成功、resize 后继续、capture 像素正确。
- 8.4 client 后端切换：--backend gl|vulkan|d3d11（默认 gl）；
  d3d11 在 Linux 明确报错并回退 gl 提示；窗口按后端创建
  （OPENGL/VULKAN flag + RESIZABLE）；运行时 B 键 GL↔Vulkan 切换
  （销毁 session GPU 资源 + 渲染子系统 + 窗口，重建后按原选择重载，
  保留比赛状态：车状态/圈速/档位/launch/driver）；帧尺寸取窗口像素尺寸，
  resize 两后端都不崩。验收：无头脚本 GL→Vulkan→GL 切换不崩、状态保留
  日志断言；resize 脚本不崩。
- 8.5 D3D11 对齐新接口：end_frame/shutdown/capture 语义对齐（离屏
  present 为 no-op 并注明）、u_alpha_test 接入 HLSL + 常量缓冲；
  windows_amd64 check + object codegen 通过。验收：交叉检查命令输出。
- 8.6 验证与报告：SwiftShader/llvmpipe 下 Vulkan autopilot Jarama +
  Corkscrew 截图、GL 同机位对比（像素差异统计）、Vulkan 菜单截图、
  帧时间/draw call 两后端对比；README 后端用法；PROGRESS 更新；
  docs/BACKEND_REPORT.md。验收：截图落 docs/shots/、52 测试全绿、
  黄金 hash 不变。

## 约束

- 不 push、不 sudo、不动 reference/、data/ 不进 git；逐迭代本地提交。
- 默认后端 gl（实机验证最全）；vulkan 可选；d3d11 仅 Windows 构建。
- 软件渲染数字仅供参考，报告注明；D3D11 未实机如实标注。
