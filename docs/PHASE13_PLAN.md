# Phase 13 计划：画面管线后端 + 仓库全面优化

2026-12-19。范围：后端画面管线（shader 急救包）+ 仓库优化。
不碰：物理模型、菜单/HUD 前端视觉设计。目标机 i7-4702MQ +
GTX 950M 2GB + 8GB，推荐档 1080p GL 阴影 low。

注：工程后端轮（Phase 12）等待 90 分钟后 docs/ENGINEERING_REPORT.md
仍未落盘，工作区干净、无相关进程、最后提交 f24f1b8（热重载）。
按超时约定开工；每项提交前复查 git 状态，若工程轮恢复活动则停下避让。

## 小迭代（逐项验收、逐项本地提交）

- 13.0 本计划。
- 13.1 各向异性过滤：RHI set_anisotropy(level)，GL sampler 参数 /
  Vulkan sampler anisotropy；--aniso off|4|8|16（默认 8）；截图对比。
- 13.2 色调映射+色彩分级：ACES 近似 + 曝光/色温进 Frame_Uniforms
  扩展字段（sky_zenith.w 等空位或扩块双后端同步）；--tonemap on|off、
  --exposure、--temperature；HUD/菜单 unlit 不参与；双后端像素对账。
- 13.3 雾效细调：高度雾近似（雾因子随世界高度衰减）+ 地平线匹配；
  黄昏截图。
- 13.4 MSAA：GL 默认帧缓冲多采样（SDL 属性，窗口创建时）/
  Vulkan 多采样附件+resolve；--msaa off|2|4|8；截图边缘对比+bench 代价。
  若 Vulkan 改动风险过高，先 GL 落地、Vulkan 列遗留并说明。
- 13.5 Bloom 或 SSAO（二选一）：优先 Bloom（亮部提取+模糊+合成，
  后处理 pass）；时间不够列遗留。950M 评估写明。
- 13.6 阴影档位细化：--shadows 增加 medium(1536) 或半径档，保持兼容。
- 13.7 仓库：构建计时（全量/增量/热重载库）落盘 docs/BUILD_TIMING.md；
  死代码/重复扫描清理（小步）；一键验证脚本 tools/verify.sh；
  GitHub Actions workflow（只写文件）；README 开关全表+后端矩阵+
  docs 索引；.gitignore/大文件/许可证复核；.editorconfig；
  bench 基线对比脚本。
- 13.8 回归：测试全绿、黄金 hash 不变、backend-test、75/93 扫测、
  双后端像素差；两份报告 GRAPHICS_BACKEND_REPORT.md +
  REPO_OPTIMIZATION_REPORT.md（含代码来源账）。

## 代码分工

尽量派 Freebuff 1017（批量、低风险项：仓库卫生/文档/脚本/CI），
附接口骨架与验收标准，协调者本地编译测试验收；1214 网页版驱动
成本高且本轮为紧耦合管线改动，未派（报告说明）。核心管线
（MSAA/tonemap）由协调者写并在报告如实记账。
