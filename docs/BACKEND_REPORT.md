# Phase 8 报告：Vulkan 接进主循环 + 三后端切换

日期：2026-12-19。计划：docs/PHASE8_PLAN.md（8.0–8.6 逐项提交）。
结论：**Vulkan 已真进客户端主循环**（SDL surface + swapchain + 双帧
同步 + 完整场景/HUD/菜单），与 GL 可运行时 B 键互切；D3D11 接口对齐
新框架但仍未实机（无 swapchain/present）。

## 架构改动

- RHI vtable 扩展帧契约：`set_viewport → begin_frame → draws →
  end_frame（submit+present）`，另加 `shutdown` 与 `capture`
  （RGBA8 回读，行 0 = 画面顶部；Vulkan capture 在 present 前拷贝
  swapchain image 并完成该帧，随后 end_frame 为 no-op）。
  client 截图改走 capture，不再直调 GL ReadPixels/SwapWindow。
- `client/renderer.odin`：Renderer = 窗口 + RHI device + program +
  4 条 pipeline（普通/剔除/blend/blend+剔除）。切换后端 =
  销毁 session GPU 资源 + Renderer，按目标后端重建窗口（OPENGL /
  VULKAN flag 不同），同赛道/车重载，恢复比赛状态（车状态、圈速、
  档位、launch、测试车手、赛道查询 hint）。目标后端初始化失败时
  自动恢复旧后端。
- 命令行 `--backend gl|vulkan|d3d11`（默认 gl）；d3d11 在 Linux
  明确报错并回退 gl。菜单底栏显示当前后端，B 键切换。
  窗口 RESIZABLE，帧尺寸取窗口像素尺寸，两后端 resize 都处理。

## Vulkan 后端（rhi/vulkan.odin）

- 窗口化：instance 扩展由 SDL 给，surface 经回调创建（RHI 不依赖
  SDL）；物理设备要求 graphics+present 同队列族 + VK_KHR_swapchain；
  格式优先 R8G8B8A8_UNORM、其次 B8G8R8A8_UNORM（避开 SRGB 以与 GL
  RGBA8 颜色一致），present mode MAILBOX 优先否则 FIFO；
  image count = min+1；每 swapchain image 一份深度图/framebuffer/
  render-finished semaphore；双帧 in-flight（per-slot cmd/fence/
  acquire semaphore）；resize、OUT_OF_DATE、SUBOPTIMAL 都触发
  swapchain 重建；capture 需 TRANSFER_SRC usage，不支持时明确报错。
- 离屏模式保留（无窗口信息时），tools/vkprobe 用。
- 资源销毁按帧槽延迟：destroy_* 打上当前 slot 标记，slot fence
  wait 后才真正释放（HUD 每帧建/销 buffer 安全）。
- 纹理补全 mip 链（blit 生成，与 GL GenerateMipmap 对齐）；
  alpha-test discard + 输出纹理 alpha（blend 与 GL 等价）；
  frontFace 实测 COUNTER_CLOCKWISE 才与 GL cull_back 一致
  （CLOCKWISE 会剔掉地面，截图对比发现）。

## Shader 方案

本机无 glslangValidator/glslc。GLSL 源保留在 `rhi/shaders/client.vert`
/ `client.frag`（Vulkan 版，push constants：u_mvp@0、u_use_tex@64、
u_alpha_test@68）；SPIR-V 由仓库内 `tools/spirv/gen_spirv.py`
手工汇编生成并 patch 进 `rhi/vulkan_spirv.odin`。将来有 glslc 时
可直接从 GLSL 源再生成并删脚本。create_program 仍忽略传入 GLSL
文本、使用内嵌等价 SPIR-V（客户端只有这一对 shader）。

## D3D11（rhi/d3d11.odin，仅 Windows 构建）

- 接口对齐：end_frame（离屏 no-op，注明无 present）、shutdown、
  capture（离屏 readback）都接进 vtable；HLSL 补 u_alpha_test
  discard + 纹理 alpha 输出，常量缓冲布局与 Vulkan push 一致。
- 验证：`odin build rhi -target:windows_amd64 -build-mode:object`
  通过（含 d3d11.odin codegen）。`odin check client
  -target:windows_amd64` 被 vendor stb/miniaudio 缺 Windows 预编译库
  挡住（既有问题，非本轮引入）。
- 未验证/未实现：swapchain/present（DXGI）、实机运行、mipmap。

## 验证结果（SwiftShader + llvmpipe，Xvfb，软件渲染）

- tools/vkprobe 离屏像素断言全过：alpha-test 挖洞、blend 混合、
  顶点色、目标 resize。窗口化探针全过：90 帧 present、中途
  resize 320x240→480x300、capture 像素正确。
- 客户端 autopilot 同机位截图对比（docs/shots/backend-*.png）：
  Jarama 300 帧 GL vs Vulkan 平均像素差 1.24/255、>16 差异占
  0.08%；Corkscrew 600 帧平均差 0.90、>16 占 0.04%（残差为
  mipmap/过滤实现差异）。两后端 scene draws/tris 完全一致
  （Jarama 44 draws / 8846 tris）。
- Vulkan 菜单截图正常（75 赛道/93 车双列、底栏显示 BACKEND
  (VULKAN)）。
- `--backend-test` 脚本：GL 启动 → resize 800x450 → 帧 60 切
  Vulkan（pos/time 原样保留）→ resize 960x540（swapchain 重建）
  → 帧 120 切回 GL（状态保留）→ 正常截图收尾，不崩。
- 帧时间（软件渲染，仅供参考）：Jarama 300 帧 GL 约 18ms/帧、
  Vulkan 约 42ms/帧；Corkscrew 600 帧 GL 约 17ms、Vulkan 约
  40ms。SwiftShader 无 GPU 加速且双帧同步在软件路径开销大，
  不代表真 GPU 表现。
- 52 个单元测试全绿；黄金 hash 433eadd906ac353a 不变；
  release 构建通过。

## 遗留问题

- Vulkan/D3D11 均未在真 GPU/Windows 实机验证；本机无 validation
  layer，同步正确性靠探针 + 截图 + 代码审查。
- D3D11 无 swapchain/present，Windows 上选 d3d11 只会离屏渲染
  （窗口无画面）；下一轮可补 DXGI swapchain。
- Vulkan 纹理上传走 one-time submit + QueueWaitIdle（仅加载期）；
  vertex/index buffer 为 host-visible 内存（离散 GPU 上非最优）。
- 切换后端会重载赛道场景（约 0.4–1.5s 卡顿），比赛状态保留但
  音频引擎声重启。
- 默认后端保持 gl（实机验证最全）；真机上可 `--backend vulkan`
  或 B 键切换对比。
