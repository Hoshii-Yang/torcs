# Phase 13 报告：画面管线后端（shader 急救包）

2026-12-19。计划 docs/PHASE13_PLAN.md。只做后端，未碰物理模型、
未碰菜单/HUD 视觉。目标机 i7-4702MQ + GTX 950M 2GB + 8GB。

## 完成项

1. **各向异性过滤** `--aniso off|4|8|16`（默认 8）：RHI 新增
   `set_anisotropy`；GL 纹理参数（钳制设备上限）、Vulkan sampler
   重建（旧 sampler 保留至 shutdown，session 纹理加载前调用）、
   D3D11 ANISOTROPIC sampler 重建。
2. **色调映射+色彩分级** `--tonemap on|off`（默认 on）、
   `--exposure`（默认 0.95）、`--temperature -1..1`（默认 0.15）：
   ACES filmic 近似（Narkowicz）+ 曝光 + 色温 tint，GL/Vulkan/
   HLSL 三套同数学；天空（全景+渐变）同做分级保地平线衔接；
   HUD/菜单 unlit 不参与。Frame_Uniforms 扩 grade vec4（208B）。
   曝光校准：1.15 时 Jarama 均值 RGB 155 偏洗，0.95 落回
   legacy（131）略亮的氛围区。
3. **雾效细调** `--height-fog <f>`（默认 0.35）：距离雾叠加高度
   因子 exp(-max(world.z-cam.z,0)/40)，低处更浓、高处变薄；
   黄昏截图 docs/shots/gfx-jarama-dusk.jpg。
4. **MSAA** `--msaa off|2|4|8`（默认 4）：GL 默认帧缓冲多采样
   （SDL 属性；驱动无多采样 GLX visual 时自动回退无 MSAA 并
   打印，本机 llvmpipe Xvfb 即走回退）；Vulkan 多采样颜色+深度
   附件 + resolve 到 swapchain/offscreen，采样数按设备
   framebufferColor/DepthSampleCounts 钳制，阴影 pass 保持 1x，
   pipeline rasterizationSamples 同步。D3D11 未做 MSAA（遗留）。
5. **阴影档位** `--shadows off|low|medium|high` 新增 medium=1536，
   旧档兼容。
6. **SSAO/Bloom**：本轮未做（二选一列遗留）。950M 评估：半分辨率
   Bloom 在 1080p 约 3-4 个全屏 pass，DDR3 带宽下预计 5-10% 帧
   时间；SSAO 需深度预通道改造，成本更高，建议先 Bloom。

## 验证（软件渲染 llvmpipe/SwiftShader，仅相对参考）

- Jarama autopilot 300 帧同机位：默认档 vs legacy
  （--tonemap off --msaa off --aniso off）平均像素差 34.7（分级
  生效）；GL vs Vulkan 默认档平均差 1.09、>16 占 0.13%（与
  Phase 9 的 0.98 同量级，双后端等价）。
- Vulkan MSAA 4x 截图成功（425ms/帧软件渲染，legacy Vulkan
  295ms，MSAA 软件代价不可外推真机；950M 1080p MSAA4 预计
  5-15% 带宽代价）。
- 截图 docs/shots/gfx-jarama-{default,legacy,vulkan,
  vulkan-msaa,dusk}.jpg。
- 55 单元测试全绿；黄金 hash 433eadd906ac353a 不变（物理未动）；
  backend-test 切换+resize+全屏不崩；扫测 cars 93 ok / scenes
  75 ok，警告数与此前一致；windows_amd64 rhi 对象代码生成通过。

## neon 提交合并（2db754c）

远端 origin/main 新增 2db754c（用户父亲用 Gemini neon 改：
client 拆 cli/session/render_frame、vulkan/d3d11 拆文件、修
P0/P1 生命周期、清警告）。本地 Phase 13 提交后 merge
origin/main，6 个冲突文件：assets/acc、assets/scene、race/replay
（atoi 改法等价，取 neon 版）；client/main（取 neon 拆分版，
画面开关迁移到 client/cli.odin，aniso/msaa 参数接到 main/session
的 create_renderer 调用）；rhi/vulkan、rhi/d3d11（取 neon 拆分版，
MSAA/aniso/grade 迁移到 vulkan_init/resources/swapchain/frame/
draw 与 d3d11/d3d11_resources/d3d11_frame）。合并提交 9ec0267，
未 push（等仓库转移 Hoshii-Yang）。合并后全量验证：release
构建、55 测试全绿、黄金 hash 不变、backend-test 不崩、扫测
不回归、windows rhi 对象生成通过；合并后双后端同机位平均
像素差 1.43、>16 占 1.04%（高于合并前 1.09/0.13%，因 GL 本机
MSAA 回退无抗锯齿而 Vulkan MSAA4 生效，边缘差异为主）。

注：工程后端轮（Phase 12）等待 90 分钟 docs/ENGINEERING_REPORT.md
未落盘、工作区干净后按约定开工；其已提交部分（分辨率/全屏、
Windows 构建、热重载 f24f1b8）在本轮基线内，D3D11 swapchain
完成度以工程轮报告为准。

## 代码来源账

- 1214（WorkBuddy 网页版）：0 行。紧耦合管线改动+网页驱动成本，
  本轮未派。
- Freebuff 1017：0 行。派仓库卫生批次时服务端检测到程序驱动
  CLI，拒绝执行并在用户账号记 strike 1/5、扣 1 小时额度；
  立即停止未重试。**不要再用脚本/pty 驱动 Freebuff**，真人
  终端使用不受限，任务文件 docs/tasks/phase13-freebuff.md 可
  由用户本人粘贴执行。
- Muse 自己：本轮全部（画面管线 + 仓库优化 + 合并迁移）。

## 950M 推荐设置

`--res 1920x1080 --backend gl --shadows low --msaa 4 --aniso 8`
（色调映射默认开）。帧数不足顺序：阴影 off → MSAA 2/off →
分辨率。显存增量：MSAA4 1080p 颜色+深度约 66MB，总量仍
<300MB，2GB 无压力。

## 遗留

Bloom/SSAO、D3D11 MSAA 与 swapchain 实机、阴影级联 CSM、
夜间车灯/动态天气、真 GPU 验证（MSAA GL 路径本机回退未实测）。
