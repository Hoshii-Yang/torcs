# 场景报告 — 赛道 ACC 场景加载（2026-12-19，Phase 7）

## 结论

官方赛道场景（路面/地形/建筑/看台/树木/护栏）已加载渲染，替代程序
ribbon（`--scene off` 或驾驶中 T 键可切回对比，`--scene both` 叠加）。
**75/75 条赛道场景解析成功**，合计 3,987,286 三角；菜单选任意赛道都走
同一路径。52 个单元测试全绿，黄金 hash `433eadd906ac353a` 不变。
未 push、未 sudo、未动 reference/ 上游克隆，data/ 不进 git。

## 数据结构发现

- 主场景文件：`<id>.acc` 54 条、`<id>.ac` 21 条（老 TORCS 格式，
  含全部 speedway 与部分 dirt；Derby1 小写 `derby1.acc`）。
  `*-src/-trk/-msh/-shad/-relief.ac` 是源/碰撞/阴影辅助文件，不加载。
- ACC = AC3D + TORCS 扩展：6 浮点顶点（pos+normal）、多行纹理
  （base/tiled/skids/shad，只取 base）、refs 多套 UV（只取第一套）。
  AC = 标准 AC3D：3 浮点顶点、单 UV。
- SURF 标志（上游 grloadac.cpp）：低 4 位 0=fan、4=strip、1/2=线；
  0x10=shaded，0x20=双面。顺手修正了旧车模加载器把 0x10 当 strip
  的误判（车模多为 0x14 恰好能跑）。
- 坐标：场景 (x, y 上, z) → 世界 (x, -z, y)。但场景坐标系原点与
  物理几何不一致：上游 trackv1 把顶点平移到 min 角为原点，trackgen
  在该框架写场景；且多条赛道的场景与 XML 不是同一版数据生成，
  解析偏移可差几十米（Jarama 差约 37 m、Corkscrew 约 56 m）。
  解法：解析偏移（复刻上游 xmin/ymin/zmin 计算）+ 配准搜索——
  中心线边缘采样点对沥青/路面/混凝土纹理顶点做占用网格内点评分，
  粗到细网格搜索平移量，再用中位残差修 z。配准后截图四条赛道
  全部车在路上（内点率 Jarama 770/770、Corkscrew 726/728、
  Nordschleife 4490/4490、dirt-2 200/200）；内点率 <30% 时拒绝
  配准、保留解析偏移（dirt-4 场景坐标系异常，见遗留问题）。
- 纹理回退链：赛道目录 → 共享目录
  `reference/speed-dreams-data/data/data/textures/`（397 个）→
  basename（子目录引用实际平铺）→ 扩展名互换（.rgb↔.png/.jpg）。
  `.rgb` 是 SGI 格式，stb 不支持，新增 SGI 解码器（verbatim+RLE，
  brno 等 44 个引用无 png 双胞胎靠它）。全库仅 18 个纹理引用真缺失
  （longjour 14、Summer-Olsen 2、trackfest 1、atlanta 1），降级纯色。
- `loc` 平移只出现在 bueno/atlanta，已支持；`rot` 全库没有。

## 加载器与渲染

- `assets/scene.odin`：完整 ACC/AC 解析，按 (纹理, 双面, 半透明)
  分组批次，世界坐标展开顶点（pos/normal/uv/材质色），包围盒与统计。
- 客户端：批次按 500 m 网格分块、静态 VBO、视锥剔除（AABB vs
  6 平面）；纹理缓存；alpha-test 丢弃透明像素（树木/护栏网/人群）；
  半透明材质（trans>0）blend 后画；双面批次关背面剔除、单面开剔除；
  加载失败降级 ribbon 不崩溃。物理仍走 XML 几何，不受影响。

## 扫测（tools/sweep --scenes，全文 docs/sweep-scenes.txt）

- **75 ok / 9 warn / 0 fail**，总面数 3,987,286；单赛道面数
  min 4,334（a-speedway）、中位 34,436、max 472,782。
- 警告：4 条缺纹理（上列 18 个引用）；5 条对齐未解
  （garage、dirt-1、dirt-4、dirt-5、garguree：无沥青/路面/混凝土
  纹理或场景坐标系异常，保留解析偏移，画面可能错位）。
- 解析+配准耗时：典型 60–500 ms，最慢 longjour 1.9 s、
  Nordschleife 1.4 s（29 MB 场景、219,540 面）。

## 性能（llvmpipe 软件渲染，仅供参考）

autopilot 实测（含 500 Hz 物理，960×540）：

| 赛道 | 场景面数 | chunks | 绘制 draws | 绘制面数 | 场景加载 | 帧时间约 |
|---|---|---|---|---|---|---|
| Jarama | 48,892 | 216 | 44 | 8,846 | 1.13 s | ~16 ms |
| Corkscrew | 28,918 | 429 | 45 | 6,911 | 1.22 s | — |
| Nordschleife | 219,540 | 545 | 17 | 6,614 | 1.54 s | ~29 ms |
| dirt-2 | 7,973 | 75 | 44 | 6,942 | 0.38 s | ~15 ms |

视锥剔除效果明显：Nordschleife 22 万面只画 6.6 千面、17 个 draw call。

## 截图（docs/shots/，autopilot）

- `scene-jarama.png` 起点直道 149 km/h：广告牌/帐篷/人群/护栏网/树木
- `scene-corkscrew.png` 弯道：路肩/沙地/山丘/树林（z 配准修 -4.29 m）
- `scene-nordschleife.png` 36GP Milano：石墙/黄白护栏/山地地形
- `scene-dirt-2.png` 泥土赛道：护栏/树林/农舍
- 对比旧 ribbon 截图 `corkscrew.png`/`nordschleife-36gp.png`/`dirt2-rally.png`：
  旧版只有沥青带+草地带，新版是完整官方场景。

## 提交（本地，未 push）

```
c68900e Phase 7.0 plan + data survey
aef3373 Phase 7.1 ACC/AC scene parser (+ SURF strip fix)
5fac9d5 Phase 7.2 content scene_path
81fc223 Phase 7.3 client scene rendering + SGI decode + alignment
d220366 Phase 7.4 sweep --scenes (75/75)
911901b Phase 7.5 screenshots + z alignment
（本报告与 README/PROGRESS 为收尾提交）
```

## 遗留问题

1. 5 条赛道对齐未解（garage/dirt-1/dirt-4/dirt-5/garguree），
   场景可能与物理路面错位；dirt-4 场景坐标系明显异常。
2. 无光照/阴影：顶点法线已解析但未用，材质色仅无纹理时使用；
   无天空盒（纯色清屏），场景自带 sky 对象若有则按普通批次画。
3. 半透明排序只分 opaque/blend 两趟，blend 内部未按距离排序。
4. longjour 14 个纹理缺失（LowPolyCars 子目录引用与平铺文件对不上
   的部分），相关车辆道具纯色显示。
5. GL 4.6/D3D11/手柄/声音仍无实机验证（同晨报）；Vulkan/D3D11
   后端未接客户端主循环，场景只走 GL 后端。
