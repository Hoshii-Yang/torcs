# Phase 0 验收报告

日期：2026-12-18
项目：`~/workspace/projects/torcs-odin`

## 0.1 安装锁定版 Odin + hello 程序 — 通过

- 版本：官方 GitHub release `dev-2026-12`（实际二进制自报 `dev-2026-12-nightly:709b1cf`）
- 下载文件：`odin-linux-amd64-dev-2026-12.tar.gz`（73.3 MB）
- 安装路径：`~/workspace/tools/odin/`
- 系统已有 `clang`（`/usr/local/bin/clang`），未安装额外依赖，未使用 sudo。

命令与输出：

```
$ ~/workspace/tools/odin/odin version
dev-2026-12-nightly:709b1cf

$ ~/workspace/tools/odin/odin build examples/hello -out:examples/hello/hello
$ ./examples/hello/hello
Hello, TORCS-Odin!
```

源码：`examples/hello/main.odin`。

备注：解压时 tar 报 `Cannot change ownership ... Operation not permitted`，不影响文件内容，
`odin version` 与编译运行均正常。验证后已删除编译出的二进制（被 `.gitignore` 排除）。

## 0.2 git 初始化与初始提交 — 通过

- `.gitignore` 排除：`reference/`、`build/`、`*.so`、`*.o`、`*.a`、`*.dll`、`*.exe`、`*.out`、`examples/hello/hello` 等。
- 仓库级配置：`user.name = torcs-odin dev`，`user.email = dev@torcs-odin.local`
- 初始提交 `3a7849a` 包含 `.gitignore`、`docs/`（3 个文件）、`examples/hello/main.odin`。

命令与输出：

```
$ git init -b main && git add .gitignore docs examples && git commit -m "Phase 0: initial docs and hello example"
[main (root-commit) 3a7849a] Phase 0: initial docs and hello example
 5 files changed, 297 insertions(+)
 create mode 100644 .gitignore
 create mode 100644 docs/DESIGN.md
 create mode 100644 docs/IMPLEMENT_PLAN.md
 create mode 100644 docs/tasks/phase0-freebuff.md
 create mode 100644 examples/hello/main.odin

$ git status
On branch main
nothing to commit, working tree clean
```

## 0.3 热重载最小模板 — 通过

结构：

- `host/main.odin`：持有 `Game_Memory`（含 `counter: i64`），用 `core:dynlib` 加载 `build/game.so`，
  轮询 `.so` 的修改时间，变化时重新加载并调用 `game_init`；每 200 ms 调一次 `game_update`。
- `game/game.odin`：导出 `game_init` / `game_update`，`game_update` 将 `counter += 1` 并打印。
- `build.sh`：`./build.sh` 构建全部，`./build.sh game` 只重建 `build/game.so`（先写 `.tmp` 再原子 `mv`，
  避免覆盖正在映射的共享库）。Odin 路径可用环境变量 `ODIN` 覆盖，默认 `~/workspace/tools/odin/odin`。

注：`@(export)` 过程使用 Odin 默认调用约定（`proc "c"` 下无隐式 `context`，无法直接调用 `fmt`），
host 里的函数指针类型保持一致。

验证过程：后台启动 host，2 秒后用 `sed` 把 game 打印文案从 `v1` 改为 `v2 HOTRELOADED`，
执行 `./build.sh game`，再等 2 秒结束 host，查看日志。

命令：

```
./build/host > /tmp/host.log 2>&1 &
sleep 2
sed -i 's/Hello from game v1/Hello from game v2 HOTRELOADED/' game/game.odin
./build.sh game
sleep 2
kill <host pid>
cat /tmp/host.log
```

输出摘录：

```
[build] build/game.so
[host] loaded build/game.so (2 symbols)
[game] init
[game] frame 1: Hello from game v1
...
[game] frame 22: Hello from game v1
[host] library changed, reloading...
[host] loaded build/game.so (2 symbols)
[game] init
[game] frame 23: Hello from game v2 HOTRELOADED
[game] frame 24: Hello from game v2 HOTRELOADED
...
[game] frame 32: Hello from game v2 HOTRELOADED
```

结论：文案从 v1 变为 v2，计数器从 22 继续到 23，未归零。

验证后已将 `game/game.odin` 文案改回 `v1`（重建 .so）。

## 0.4 测试骨架 — 通过

新增 `game/game_test.odin`，2 个测试：计数器自增、`game_init` 不重置计数器。

```
$ ~/workspace/tools/odin/odin test game
Finished 2 tests in 199.309µs. All tests were successful.
```

## 0.5 克隆 speed-dreams-data — 通过（注意：仓库为 base assets，内容很少）

克隆命令与结果：

```
$ git clone --depth 1 https://forge.a-lec.org/speed-dreams/speed-dreams-data.git reference/speed-dreams-data
```

- 成功，1 次完成。
- 总大小：`du -sh` ≈ 400 MB（工作树约 134 MB，其中 `data/data` 约 134 MB；`.git` 约 167 MB）。
- HEAD：`ca89759 Merge pull request 'mainmenu.xml: Add Spanish and Catalan translations' (#104) from tr into main`
- 未修改 `reference/speed-dreams`、`speed-dreams-2.3.0`、`speed-dreams-2.4.2`。

目录结构：

```
reference/speed-dreams-data/
├── CMakeLists.txt / LICENSE / README.md / cmake/ / doc/
└── data/
    ├── cars/
    │   ├── categories/        # 33 个车辆级别 XML（如 22MP1.xml、36GP.xml、LS-GT1.xml、Supercars.xml ...）
    │   └── models/
    │       └── sc-cavallo-360/   # 仅此 1 台车：sc-cavallo-360.xml、.acc/.ac 模型、贴图、360.wav 等
    ├── tracks/
    │   ├── categories/        # dirt.xml 等
    │   └── circuit/
    │       └── jarama/        # 仅此 1 条赛道：jarama.xml、jarama.prj.xml、贴图、.ac 模型等
    ├── config/                # 含 sound.xml、raceman 配置、drivers 列表等
    ├── drivers/               # 车手/车队配置
    ├── data/                  # 字体、gallery、icons、img、menu、music、objects、shaders、sky、sound、textures
    ├── user-files/
    └── credits.xml
```

示例赛道：`data/tracks/circuit/jarama/jarama.xml`。
示例车辆：`data/cars/models/sc-cavallo-360/sc-cavallo-360.xml`。

备注：README 写明该仓库只含 "base assets"，所以 main 分支目前只有 1 条赛道（jarama）和 1 台车
（sc-cavallo-360）；车辆级别 XML 有 33 个。未在仓库中找到 Corkscrew 赛道（Phase 1.3 需要另行确认数据来源，
例如上游 release 包或 `reference/speed-dreams*` 目录中的旧数据）。

## 总结

| 项 | 结果 |
|---|---|
| 0.1 Odin 安装 + hello | 通过（dev-2026-12-nightly:709b1cf） |
| 0.2 git 初始化 + .gitignore + 初始提交 | 通过 |
| 0.3 热重载模板 | 通过（文案 v1→v2，counter 22→23 不归零） |
| 0.4 odin test | 通过（2/2） |
| 0.5 克隆数据仓库 | 通过（约 400 MB，仅 base assets：1 赛道 + 1 车辆模型） |
