# Release Plan — alpha 1.0.0

目标：给 T-Odin-RCS alpha 1.0.0 编译 release 并发布到 GitHub（Hoshii-Yang/torcs）。
不改游戏代码逻辑。

## 产物
1. `t-odin-rcs-alpha-1.0.0-linux-x86_64.tar.gz`：Linux release 二进制 + README + NOTICE + graphics.cfg + tools/fetch_content.*（不含 data 大资产，附获取说明）
2. `t-odin-rcs-alpha-1.0.0-windows-x86_64.zip`：Windows exe + bat 脚本 + 说明；交叉编译 windows_amd64，链接失败则如实报告，退化为源码包+构建脚本说明
3. 源码包：GitHub tag 自动 source zip

## 步骤（小迭代）
1. 查工具链：odin 版本、SDL3 库、mingw 交叉链接器
2. Linux：`./build.sh release` → 验证 `--help`/`--list` → 打 tar.gz（注意 rpath 指向本机 SDL3 路径，包内说明依赖或附带 SDL3 .so）
3. Windows：`odin build client -target:windows_amd64` 试交叉编译；缺 SDL3.lib/MSVC 链接器则记录真实报错
4. 写 release notes：特性、构建/运行、数据包获取、已知问题（轮子对齐待修、D3D11 未真机验证、5 赛道场景未对齐等）
5. `gh release create alpha-1.0.0` 上传产物，验证 release 页面与资产清单
6. 报告：版本号、链接、产物大小、验证结果、遗留问题
