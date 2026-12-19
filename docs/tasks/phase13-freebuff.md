你在 ~/workspace/projects/torcs-odin 项目干活。只做仓库卫生/文档/脚本类低风险项，不要碰任何 .odin 代码、不要碰物理、不要碰菜单/HUD。不要 push、不要 sudo、不要动 reference/ 和 data/。逐项做、逐项 git 本地提交（提交前 git status 确认只含你的文件；仓库里可能有协调者并行改 rhi/client 的未提交改动，不要 add 它们）。

项1 .editorconfig + .gitignore 复核：新建 .editorconfig（Odin 用 tab 缩进、LF、UTF-8、行尾空格清理；md/json/yaml 2 空格）。检查现有 .gitignore 是否覆盖 data/ reference/ build/ dist/ *.so *.exe；缺则补。git ls-files 检查大文件（>5MB）与误入的构建产物，报告结果到 docs/REPO_HYGIENE_NOTES.md（只报告不删已跟踪文件，除非是明显构建产物且在报告说明）。
项2 LICENSE/NOTICE 复核：确认 GPLv2-or-later 全文或 SPDX 说明存在、素材 Free Art License/CC-BY 署名说明存在（看 README 与 data/assets.json 的许可证字段说明）；缺则补 NOTICE.md 说明代码 GPL、素材归原作者、NOAI 上游政策不提交。不要编造作者名单。
项3 GitHub Actions workflow：.github/workflows/ci.yml，ubuntu-latest，步骤：checkout、下载锁定版 Odin（dev-2026-12，找不到确切 URL 就用占位并注释 TODO 不要编造 URL）、./build.sh test、golden hash 检查。只写文件不 push。
项4 docs 索引：docs/INDEX.md 列出 docs/ 下全部报告/计划一句话说明（读标题生成），README 加链接到 INDEX（只加一行链接，不改其他内容）。
项5 tools/verify.sh：一键全量验证脚本（build release、test、golden、sweep 若数据存在、backend-test 若 xvfb 可用），每步打印 PASS/FAIL/SKIP，汇总退出码。bash -n 语法检查通过。不要实际全量跑（协调者在并行用机器），只做语法检查和 --dry-run 模式（加参数打印将执行的命令不执行）。

最后回复：每项完成度、提交哈希、git diff --stat 行数。
