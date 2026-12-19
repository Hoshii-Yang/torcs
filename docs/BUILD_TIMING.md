# 构建速度实测（Phase 13）

环境：Muse 机器，4 vCPU 可见、约 1.5 核共享配额，Odin
dev-2026-12-nightly。2026-12-19 实测：

| 操作 | 耗时 |
|---|---|
| `./build.sh release` 全量 | 24.2s |
| 改一个文件后 release（Odin 无增量缓存，全量重编） | 23.6s |
| `./build.sh game` 热重载动态库 game.so | 2.1s |
| `./build.sh test` 全部单元测试（55 个） | 26.4s |

结论：Odin 编译器本身不做增量缓存，迭代靠热重载路径
（game.so 2.1s）而非增量构建；release 全量 24s 在本机配额下，
用户 i7-4702MQ 四核预期明显更快。构建脚本无并行空间
（单次 odin build 调用），缓存优化不适用；保持现状。
