# 本轮计划：完整内容包 + 菜单真选择（2026-12-19）

背景：Phase 0–5 已可验收，但内容只有 base assets（Jarama + sc-cavallo-360），
菜单选择是占位。用户选定本轮：拉完整 Speed Dreams 数据包，菜单做成真选择。

## 数据来源（已核实）

Speed Dreams 2.4 起拆仓：`speed-dreams-data` 只是 base assets；其余赛道/车辆
各有独立仓库，由官方资产库 https://www.speed-dreams.net/assets.json 索引
（游戏内下载管理器同源）。2026-12-19 抓取该索引：**74 条赛道**
（circuit 21 / road 19 / speedway 17 / dirt 13 / karting 2 / gprix 1 /
development 1，约 2.14GB）+ **92 台车**（23MP1/TA50/Supercars/TRB1/SD-GTP/
Stock/36GP/67GP/SRW/LS-GT1/LS-GT2/RS 等 22 类，约 1.30GB），每项带
sha256、体积、作者与许可证（绝大多数 Free Art License，少数 CC-BY/GPL）。
zip 内根目录即内容目录（`<directory>/<directory>.xml` 等）。

落盘布局（`data/` 已 gitignore，不进 git）：
- `data/tracks/<category>/<directory>/...`
- `data/cars/models/<directory>/...`
- `data/assets.json` 索引副本 + `data/MANIFEST.txt` 盘点
base assets（Jarama/cavallo）继续从 reference/speed-dreams-data 读取，
内容目录扫描同时覆盖两个根，菜单里合并展示。

## 小迭代（逐项验收、逐项本地提交）

- 6.0 本计划落盘。
- 6.1 `tools/fetch_content.py`：下载 assets.json 全部赛道/车辆 zip，
  sha256 校验、解压到 data/（防 zip-slip）、断点跳过已完成项、生成盘点。
  验收：74+92 全部校验通过，目录结构正确。
- 6.2 `content/` 包：扫描 data/ + base 根，产出赛道/车辆目录
  （名、类别、xml/acc 路径），按类别+名字排序；单元测试（临时目录造假内容）。
- 6.3 `tools/sweep` 无头扫测：全部赛道几何展开（段数/总长/闭合误差）、
  全部车辆参数映射+转 sim Car_Params 并做合理性检查（质量/档位/扭矩峰值>0
  等）；输出成功/失败清单。修解析器兼容问题至绝大多数可加载；
  黄金 hash 不变、原 43 测试全绿。
- 6.4 `sim.from_vehicle`：vehicle.Vehicle_Params → sim.Car_Params 转换，
  与硬编码 cavallo 参数对账测试（关键字段一致）。
- 6.5 客户端真加载：`--track <名|路径>`、`--car <名|路径>`；所选车 ACC
  模型+纹理、引擎声 wav 按车目录找，缺失优雅降级（占位盒/纯色/静音）；
  赛道纹理按所选赛道目录找通用名，缺失用 base 纹理再缺失纯色。
  物理参数用所选车（不再硬编码 cavallo）；档位上限按车。
- 6.6 菜单真选择：双列（赛道/车辆）分类列表、↑↓ 选择、←→/Tab 切列、
  PgUp/PgDn 翻页、Enter 加载所选进入驾驶（重建场景/物理），Esc 退出。
  补齐 stroke 字体缺失字母。菜单截图验证。
- 6.7 验证：autopilot 在 ≥3 赛道（含 Corkscrew）+ ≥3 类别车辆各跑一段
  截图（PNG）；全量测试+黄金回归；README 更新；
  docs/CONTENT_REPORT.md 汇报（来源/体积/数量/通过率/失败清单/操作/截图/提交）。

约束：不 push、不 sudo、不动 reference/ 已有克隆、不向上游提交；
大体积数据只进 gitignore 的 data/。
