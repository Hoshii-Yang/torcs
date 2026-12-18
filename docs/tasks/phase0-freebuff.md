你在 ~/workspace/projects/torcs-odin 项目里干活。先读 docs/IMPLEMENT_PLAN.md 的 Phase 0 部分，然后严格按小迭代顺序逐项完成 0.1 到 0.5，每项做完自己验证验收标准再做下一项，不要跳项，不要做 Phase 1 以后的事。

0.1 安装锁定版 Odin：从 Odin 官方 GitHub releases 下载 dev-2026-12 的 Linux x86_64 版（若该版本不存在，用最新 dev 版并在报告里写明实际版本），解压安装到 ~/workspace/tools/odin/，确保 ~/workspace/tools/odin/odin version 能运行。写一个最小 hello 程序验证编译运行，hello 源码放 examples/hello/main.odin。注意 Odin 在 Linux 上链接可能需要 clang，如缺失先检查系统已有工具，不要 sudo，不要改系统配置；实在缺依赖就在报告里写明卡在哪。
0.2 git init 本项目，写 .gitignore 排除 reference/、构建产物（*.so、*.o、build/、可执行文件），初始提交包含 docs/ 与 examples/。git 配置用本地仓库级 user.name/user.email 即可（任意合理值）。
0.3 热重载最小模板：host/ 宿主程序加载 game/ 动态库（.so），Game_Memory 纯数据结构体由 host 持有（先放一个 counter 字段），game 导出 init/update 两个过程，update 每帧 counter+1 并打印。host 检测 .so 文件变化时重新加载动态库且 counter 不归零。写 build 脚本 build.sh 一键构建 host 与 game。验证方式：启动 host 后台运行，修改 game 代码里打印的文案，重新构建 game 的 .so，观察 host 输出文案变化且 counter 继续涨不归零。把验证过程与输出摘录写进报告。
0.4 测试骨架：在 game/ 或 tests/ 放一个示例测试，用 odin test 跑通全绿，命令写进报告。
0.5 克隆数据仓库：git clone --depth 1 https://forge.a-lec.org/speed-dreams/speed-dreams-data.git 到 reference/speed-dreams-data（若已存在跳过）。完成后列出其中赛道与车辆的目录结构（各举几个例子），写进报告。若克隆体积异常大或失败，写明原因，不要重试超过两次。

约束：
- 不要修改 reference/ 下已有的 speed-dreams、speed-dreams-2.4.2、speed-dreams-2.3.0 三个目录。
- 不要 sudo，不要改系统级配置。
- 每项验收结果（命令与关键输出）写入 docs/PHASE0_REPORT.md，逐项标注通过/未通过及原因。
- 全部做完后在终端回复一份简短总结：每项是否通过、Odin 实际版本、热重载验证结果、数据仓库大小。
