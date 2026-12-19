# Phase 13 报告：仓库全面优化

2026-12-19。物理模型、菜单/HUD 视觉未动。

## 完成项

1. **构建计时** docs/BUILD_TIMING.md：release 全量 24.2s、改一
   文件后 23.6s（Odin 无增量缓存）、game.so 热重载库 2.1s、
   全部测试 26.4s（本机约 1.5 核配额）。结论：迭代靠热重载，
   构建脚本无并行/缓存优化空间，保持现状。
2. **代码结构**：清 7 处 deprecated strconv.atoi（合并时与 neon
   同改动取其版）；odin check client 无 unused 警告（仅剩已清的
   atoi 类）。模块拆分已由 neon 提交 2db754c 完成并合并
   （见 GRAPHICS_BACKEND_REPORT 合并节），未做大爆炸重构。
3. **测试与 CI**：55 单元测试全绿（game/params/track/vehicle/
   sim/race/assets/content）；tools/verify.sh 一键验证
   （build+test+golden hash+扫测+backend-test，--dry-run 可用，
   PASS/FAIL/SKIP 汇总）；.github/workflows/ci.yml 草稿（Odin
   下载 URL 待核实标 TODO，未编造；只写文件未 push）。
4. **文档**：README 开关全表+后端矩阵+推荐设置+架构说明；
   docs/INDEX.md 索引；PROGRESS 更新 Phase 13。
5. **仓库卫生**：.editorconfig；.gitignore 复核（data/reference/
   build/dist/third_party/*.so/*.exe 均覆盖）；大文件检查
   （144 跟踪文件，最大为截图；Phase 13 截图改 JPG 1.5MB→约
   95KB）；NOTICE.md（GPLv2-or-later、素材 Free Art/CC-BY 署名
   在 data/assets.json、NOAI 不提交上游、依赖许可证）。
6. **性能回归基线**：tools/bench_compare.py 对比 --bench 输出与
   Phase 11 基线（docs/perf-baseline.txt + PERF_REPORT 数字）。

## 代码来源账

同 GRAPHICS_BACKEND_REPORT：1214 0 行、Freebuff 0 行（程序驱动
被服务端拒绝并记 strike 1/5，未重试；任务文件保留供真人终端
执行）、Muse 自己全部。

## 遗留

CI 的 Odin 锁定版下载 URL 核实后启用；仓库转移 Hoshii-Yang 后
再 push（本轮全部本地提交）；测试覆盖缺口（RHI 接口层无单元
测试，靠 vkprobe/backend-test/像素对账覆盖）。
