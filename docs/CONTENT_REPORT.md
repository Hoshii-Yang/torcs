# 内容报告 — 完整数据包 + 菜单真选择（2026-12-19）

## 结论

完整 Speed Dreams 内容已拉齐并真可选：**75 条赛道 + 93 台车**
（官方资产库 74+92，加 base assets 的 Jarama 与 sc-cavallo-360）。
全量扫测 **赛道 75/75、车辆 93/93 可加载**；菜单双列分类列表，
Enter 真加载所选赛道+车辆（物理参数、ACC 模型、纹理、引擎声都按所选）；
`--track/--car` 命令行直达。46 个单元测试全绿，黄金 hash
`433eadd906ac353a` 不变。未 push、未 sudo、未动 reference/ 已有克隆。

## 数据来源与体积

- Speed Dreams 2.4 起拆仓：`speed-dreams-data` 只是 base assets；
  其余赛道/车辆各有独立仓库，由官方资产库
  https://www.speed-dreams.net/assets.json 索引（游戏内下载管理器同源）。
- `tools/fetch_content.py` 下载全部 166 项 zip，**逐项 sha256 校验全过**，
  解压到 gitignore 的 `data/`（下载 3.44GB，解压后约 5.1GB，不进 git）。
  断点续跑跳过已完成项。布局：`data/tracks/<类别>/<目录>/`、
  `data/cars/models/<目录>/`，索引副本 `data/assets.json`，
  盘点 `data/MANIFEST.txt`（`--list` 输出）。
- 许可证（assets.json 每项标注，作者署名同在该文件）：赛道
  Free Art License 72 + CC-BY 4.0 两条；车辆 Free Art License 72、
  GPL 族 11、CC-BY 混合 9。内容不随本仓库分发，使用者自行拉取。

## 内容盘点

赛道 75：circuit 22（含 Jarama、Corkscrew、Brondehach、Karwada、
Kurpfalzring 等真实布局）、road 19（含 Nordschleife 22.46km、
Longjour 13.7km）、speedway 17、dirt 13、karting 2、gprix 1、
development 1。
车辆 93，22 类：23MP1 10、TA50 9、Supercars 10（含 base Cavallo）、
TRB1 8、SD-GTP 7、Stock 6、36GP 6、67GP 6、SRW 4、LS-GT2 4、
LS-GT1 4、RS 3、MP5 3、MPA12 3、Preview 2、MPA11 2，其余单台。

## 扫测结果（tools/sweep，全文 docs/sweep-full.txt）

- 赛道 75/75 几何展开成功。例：Corkscrew 66 段 3649.9m 闭合误差
  1.3cm；Nordschleife 212 段 22457.7m 误差 1.2cm；Jarama 误差 0.8mm。
  警告 2 条：Imula 闭合误差 3.05m、sandpit 3.64m（可开，疑似数据
  本身或 profil 积分差异，待查）。
- 车辆 93/93 参数映射+转物理参数成功（质量/档位/扭矩峰值合理）。
  警告 4 台无 ACC 模型（mp5-fmc-drift、mp5-fmc-speedy、
  preview-murasama-coffee、ref-boxer-gt3-rs-2010），客户端走占位盒降级。
- 扫测中修的兼容问题：老 TORCS dirt 赛道段列表叫 `segments` 而非
  `Track Segments`（dirt-2/4/6、mixed-1 等），已加回退+单元测试。
- 车辆 XML→物理参数（sim.from_vehicle）与硬编码 cavallo 关键字段
  对账一致（质量/转速/扭矩曲线/齿比/弹簧/刹车等），有测试锁定。

## 菜单与运行

```sh
python3 tools/fetch_content.py        # 首次拉内容（约 3.4GB）
./build.sh release
./build/torcs-odin --menu             # 真选择菜单
./build/torcs-odin --track corkscrew --car 36gp-milano-12c36
./build/torcs-odin --list
```

菜单：Tab/←→ 切列（赛道|车辆，按类别分组滚动），↑↓ 选择，
PgUp/PgDn 翻页，Home/End 首尾，Enter 加载所选进入驾驶，
驾驶中 M 回菜单重选，Esc 退出。所选车 ACC 模型+纹理、引擎声 wav
按车目录加载，缺失降级占位盒/静音；赛道纹理先找赛道目录、
再回退 base 纹理、再纯色。物理用所选车参数，档位上限按车。

## 截图验证（docs/shots/，autopilot 900 帧=30s）

- `menu.png` 菜单（75 赛道/93 车双列，选中 Corkscrew+Milano 12c/36）
- `corkscrew.png` Corkscrew + Cavallo 360-R（LS-GT2）79km/h
- `nordschleife-36gp.png` Nordschleife + Milano 12c/36（36GP）
- `dirt2-rally.png` dirt-2（老式 segments）+ Cavallo 360
- `jarama-stock.png` Jarama + 1971 Mercurial Coldfront（Stock）131km/h

## 提交（本地，未 push）

```
e0f8c4e Phase 6.0-6.1: content plan + fetch script
af4ef88 Phase 6.2/6.4: content catalog + vehicle->sim conversion
0ad0df4 Phase 6.3/6.5/6.6: sweep tool, real menu, --track/--car
24dbdb6 Phase 6.3: legacy dirt 'segments' section
（本报告与 README/PROGRESS/截图为收尾提交）
```

## 遗留问题

1. Imula/sandpit 闭合误差约 3m，待查 profil 积分或数据本身。
2. 赛道场景仍是 ribbon 网格+通用纹理，未加载赛道 ACC 场景/建筑；
   路面纹理未按赛道 XML 的 Surfaces 表逐段取。
3. autopilot 测试车手对高扭矩车（23MP1、拉力车在 dirt）起步易
   打滑/卡住，是测试车手问题非内容问题；真人驾驶不受影响。
4. 4 台无 ACC 模型车用占位盒；部分车纹理/声音缺失时静默降级。
5. GL 4.6/D3D11/手柄/声音仍无实机验证（同晨报）。
