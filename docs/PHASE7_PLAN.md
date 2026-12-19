# Phase 7 计划 — 赛道 ACC 场景加载（2026-12-19）

目标：加载官方赛道场景（建筑/看台/地形/树木）替代程序 ribbon，
物理仍走 XML 几何不变。拆小迭代逐项验收、逐项本地提交。

## 7.0 数据结构摸底（已完成，结论如下）

- 每条赛道目录有主场景文件：`<id>.acc`（54 条）或 `<id>.ac`
  （21 条老 TORCS 格式，如全部 speedway、dirt-4/5/6、bueno、tuna；
  Derby1 是小写 `derby1.acc`）。同目录的 `*-src.ac`/`*-trk*.ac`/
  `*-msh.ac`/`*-shad*.ac` 是源文件/碰撞网格/阴影网格，不加载。
- ACC = AC3D 文本 + TORCS 扩展：顶点 6 浮点（pos+normal），
  每对象多行 `texture "x" base|tiled|skids|shad`（只取 base），
  refs 带多套 UV（只取第一套）。AC = 标准 AC3D：顶点 3 浮点，
  `texture "x"` 无后缀，refs 一套 UV。
- SURF 标志（据上游 grloadac.cpp）：低 4 位类型 0=triangle fan、
  4=triangle strip、1/2=线（跳过）；0x10=shaded；0x20=双面
  （关背面剔除）。现有 assets.load_acc 误把 0x10 当 strip——
  车模多为 0x14 恰好能跑，0x24/0x10 会错，本轮修正。
- 坐标：场景 (x, y 上, z) → 世界 (x, -z, y)，与车模同一变换。
- `loc x y z` 平移只出现在 bueno/atlanta（共 1150 行），需支持；
  `rot` 全库没有。`texrep/texoff` 抽查没有，解析时容忍。
- MATERIAL 行：rgb/amb/emis/spec/shi/trans；trans>0 视为半透明。
- 纹理引用：赛道目录优先，其次共享目录
  `reference/speed-dreams-data/data/data/textures/`（397 个），
  `.rgb`（SGI 格式）先找同名 `.png`，仍无则需 SGI 解码
  （44 个引用无 png 双胞胎，集中在 brno）。子目录引用
  （longjour `LowPolyCars/x.png`）实际文件平铺在赛道目录，
  取 basename 回退。`(null)`/绝对路径引用直接降级无纹理。
  全部 base 纹理引用 3991 个，经回退后仅 24 个真缺失。
- 抽查规模：jarama.acc 4.78MB/~48.9k 三角/67 纹理；
  corkscrew 3.85MB/~28.9k/158；nordschleife 29.19MB/~219.5k/37；
  dirt-2 1.07MB/~8.0k/32；a-speedway.ac 0.45MB/~4.3k/11。

## 小迭代

- 7.1 `assets/scene.odin`：完整 ACC/AC 场景解析器。输出按
  (纹理, 双面, 半透明) 分组的批次 + 世界坐标展开顶点
  (pos/normal/uv/材质色) + 包围盒 + 统计（对象/面/纹理数）。
  支持 loc、texrep/texoff、MATERIAL、fan/strip、线型跳过。
  修正 load_acc 的 SURF 类型判断。单元测试：合成 ACC/AC 文本
  覆盖 fan/strip/双面/loc/多纹理行/材质/降级。
  验收：odin test assets 全绿。
- 7.2 `content`：Track_Info 加 scene_path（<id>.acc 优先，
  其次 <id>.ac，大小写不敏感回退，再回退最大非源 .ac）。
  验收：content 测试全绿，75 条赛道 scene_path 非空。
- 7.3 客户端集成：进入赛道默认加载官方场景（`--scene on|off`，
  驾驶中 T 键切换场景/ribbon 对比）。批次按 500m 网格分块
  做视锥剔除（AABB vs 6 平面），静态 VBO；纹理缓存 +
  上述回退链 + SGI .rgb 解码；alpha-test 丢弃透明像素
  （树木/护栏网），半透明批次开 blend 后画；双面批次关剔除。
  加载失败/缺纹理降级 ribbon/纯色不崩溃。打印加载耗时/
  三角数/批次/每帧 draw call。
  验收：Jarama/Corkscrew autopilot 截图见建筑看台树木。
- 7.4 扫测扩展：tools/sweep 加 --scenes，遍历 75 赛道无头
  解析场景，统计面数/纹理/纹理缺失/包围盒与赛道几何包围盒
  重叠 sanity，报告通过率与失败清单，修兼容问题。
  验收：扫测报告 + 46 测试全绿 + 黄金 hash 不变。
- 7.5 截图验证：Jarama/Corkscrew/Nordschleife/dirt-2 autopilot
  各跑一段 PNG 存 docs/shots/，与旧 ribbon 截图对比；
  记录帧时间（llvmpipe 软件渲染，仅供参考并注明）。
- 7.6 收尾：README、PROGRESS 更新，写 docs/SCENE_REPORT.md
  （数据结构发现/加载器扩展/扫测通过率/性能数字/截图/
  提交列表/遗留问题如天空盒光照阴影未做）。
