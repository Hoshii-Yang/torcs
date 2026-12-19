你在 ~/workspace/projects/torcs-odin 项目干活（Odin dev-2026-12，~/workspace/tools/odin/odin）。先读 docs/PROGRESS.md、client/main.odin、client/renderer.odin、rhi/rhi.odin、rhi/d3d11.odin、host/main.odin、game/game.odin。前端菜单/HUD 视觉不要动。不 push、不 sudo、不动 reference/、data/ 不进 git。两项逐项做、逐项验证、逐项 git 本地提交。

项1 热重载进驾驶循环：
- 现状：host/game 只有 counter 示例；client 是静态单体。目标：client 加 --hot-reload 模式（默认关，release 静态构建不受影响）：动态加载 build/game.so（core:dynlib），game 包导出可观测的驾驶逻辑参数/函数（如 autopilot 目标速度系数、油门映射、转向增益等至少一类），client 每帧（或每物理步）调用 game 导出函数获取参数；检测 .so mtime 变化自动重载（先拷到临时文件再加载，避免加载半成品；重载失败保留旧版不崩并打印日志）。
- 比赛状态（位置/速度/圈速/所选赛道车辆）保存在 client 侧，重载不丢。
- game/game.odin 导出接口要带版本号，版本不匹配拒绝重载保留旧版。
- 无头验证脚本 tools/hotreload_test.sh：构建 game.so+client，xvfb-run autopilot 跑，运行中改 game 参数（如目标速度系数 1.0->0.5）重建 .so，确认日志出现重载成功且行为可观测变化（速度/参数打印变化）、状态连续（位置/时间不归零）；再故意构建坏 .so（或截断文件）确认保留旧版不崩。脚本输出 PASS/FAIL。
- 注意物理线程（client/physthread.odin）：参数传递要线程安全（原子/快照），不要数据竞态。
- 提交。

项2 D3D11 swapchain/present 补全：
- 现状 rhi/d3d11.odin 已有接口对齐+HLSL，但无 swapchain/present。补全：DXGI swapchain 创建（从 SDL 窗口 HWND，SDL_GetPointerProperty 取 hwnd）、render target view、深度缓冲 DSV、resize 重建、present（vsync 可选）、capture 回读（staging texture copy+map），完整场景/HUD 渲染路径与 GL/Vulkan 接口对齐（begin_frame/end_frame/begin_shadow_pass/begin_main_pass/set_frame_uniforms/draw/draw_range 等 rhi.Device 函数指针全部实现，无空 stub 假装成功——做不到的明确返回失败并注释）。
- --backend d3d11：Windows 构建走真路径；Linux 明确报错回退 gl（已有逻辑确认）。
- 验证：odin check rhi -target:windows_amd64 通过；尽量交叉链接出 .exe（odin build client -target:windows_amd64），缺 Windows SDK/SDL3/stb/miniaudio Windows 库时如实记录卡点与所需文件，不要伪造成功。把验证命令与结果写进 docs/D3D11_NOTES.md（未实机验证项逐条标注）。
- 提交。

回归：./build.sh test 全绿、黄金 hash 433eadd906ac353a 不变、./build.sh release 成功、xvfb autopilot 60 帧截图正常。
最后终端回复简短总结：两项完成度、验证结果、提交哈希、卡点。代码行数统计（git diff --stat）一并报。
