# Progress

- 2026-12-18 23:05 Phase 0.1-0.5 Freebuff 完成，Muse 复验全过：Odin dev-2026-12-nightly:709b1cf、hello 输出、odin test 2/2、热重载 v1->v2 counter 20->21 不归零、speed-dreams-data 已克隆（base assets：jarama 赛道 + sc-cavallo-360 一台车）
- 2026-12-18 23:10 Phase 1 数据层（1.1-1.6）完成：params/（容忍解析+SI 单位转换+路径查询，6 测试）、track/（Jarama 64 段/3857.303m/闭合误差 0.824mm/空间查询，4 测试）、vehicle/（sc-cavallo-360 全字段映射，2 测试），odin test 三包全绿
- 2026-12-18 23:12 Phase 2 SimuV2.1 物理移植（2.1-2.8）完成：sim/ 逐文件移植（engine/transmission/differential/wheel Pacejka/susp/axle/steer/brake/aero/car 积分/collide 简化护栏，GPL 头+原作者署名），Car_Params/Car_State/Control/Track_Surface 接口 + step() 500Hz，cavallo_360_params 硬编码真实 XML 参数（SI 换算）；odin test sim 16/16 全绿，直道全油门 10s 末速 46.14m/s(166km/h)/距离 263.6m，30m/s 刹停 35.0m；2.9 黄金文件待协调者
- 2026-12-18 15:17 Phase 3.1-3.3 RHI 接口+GL46 后端+SDL3 窗口三角形：Xvfb/Mesa llvmpipe 实测 GL 4.5 core（本机软件渲染上限，代码请求 4.6 并回退），截图验证三角形渐变渲染；SDL3 3.2.28 自编于 ~/workspace/tools/sdl3
- 2026-12-18 15:17 Phase 3.4-3.5 赛道 ribbon 网格（沥青/路肩/草地）+占位车+追逐/俯视相机，Xvfb 截图验证像素构成
- 2026-12-18 15:18 Phase 4.1 ACC 模型加载（23733 顶点）+PNG 纹理上车，截图颜色数 6->1489 验证
- 2026-12-18 15:26 Phase 2.9 race 包（路面/护栏桥接+确定性测试车手+圈速计时），Jarama 无头一圈 162.850s/极速220km/h/hash 433eadd906ac353a，黄金文件 tools/golden/golden.txt；track.query 加 hint 窗口搜索提速3x
- 2026-12-18 15:28 Phase 3.6-3.9 键盘驾驶(WASD/QE换挡/空格手刹/R重置/P暂停)+500Hz累加器+追逐相机+HUD(速度/档位/转速/圈速)，--autopilot 900帧截图验证；热重载进驾驶循环待做
- 2026-12-18 15:29 Phase 4.2 赛道纹理（沥青/路肩/草地分材质 mesh+官方 PNG），截图颜色数 20877
- 2026-12-18 15:30 Phase 4.5 遥测录制+确定性回放（控制量逐位序列化，30s 回放 hash 一致，race 测试通过）
- 2026-12-18 15:30 Phase 4.3-4.4 菜单(--menu 选赛道/车+操作说明，截图验证)+miniaudio 引擎声(官方360.wav 循环 pitch 随转速，本机无声卡走 null 设备)+SDL3 手柄轴映射(无实机验证)
- 2026-12-18 15:31 Phase 5.4 发布构建 build.sh release（-o:speed 单二进制）+README，Xvfb 运行验证
- 2026-12-18 15:39 Phase 5.1-5.2 Vulkan 后端(1166行,SwiftShader 软件验证)+D3D11 后端(windows_amd64 check 通过,未实机);5.3 SimuV4 六开关(ABS/TCL/ESP/单轮制动/胎温胎损/空气刹车)27测试全绿,黄金 hash 不变
- 2026-12-19 Phase 6 内容包+真菜单：官方 assets.json 拉完整内容 74 赛道+92 车（3.44GB 下载/sha256 全过/解压 5.1GB 进 gitignore data/），加 base 共 75 赛道+93 车；content/ 目录扫描、sim.from_vehicle 车辆 XML 转物理参数（与硬编码 cavallo 对账）、tools/sweep 全量扫测 75/75 赛道+93/93 车可加载（2 赛道闭合误差 3m 警告、4 车无 ACC 模型走占位盒）；菜单双列分类真选择（Tab/方向键/PgUp/PgDn/Enter 加载）、--track/--car/--list；autopilot 截图验证 Corkscrew/Nordschleife/dirt-2/Jarama × LS-GT2/36GP/Supercars/Stock；46 测试全绿、黄金 hash 433eadd9 不变。报告 docs/CONTENT_REPORT.md
- 2026-12-19 Phase 7 赛道 ACC 场景加载：assets/scene.odin 完整 ACC/AC 解析（批次按纹理/双面/半透明分组、loc、材质，修正 SURF strip 标志误判）+ SGI .rgb 纹理解码 + 纹理回退链（赛道目录→共享目录→basename→扩展名互换）；content 加 scene_path；客户端场景渲染（500m 分块视锥剔除、alpha-test、blend、--scene on/off/both、T 切换，失败降级 ribbon）；场景坐标与物理几何对齐用解析偏移+内点评分网格搜索配准（Jarama 差 37m、Corkscrew 56m 被修回，z 中位修正）；sweep --scenes 全量 75/75 解析成功、398.7 万面、9 警告（4 缺纹理共 18 引用、5 对齐未解）；截图验证 Jarama/Corkscrew/Nordschleife/dirt-2 建筑看台地形树木齐全，Nord 22 万面剔除后只画 6.6 千面/17 draws；52 测试全绿、黄金 hash 不变。报告 docs/SCENE_REPORT.md
- 2026-12-19 Phase 8 Vulkan 接主循环+三后端切换：RHI 帧契约扩展（end_frame/shutdown/capture，client 截图走 capture）；Vulkan shader 补 alpha-test/blend（tools/spirv/gen_spirv.py 手工汇编，GLSL 源 rhi/shaders/，vkprobe 像素断言）；Vulkan 窗口化（SDL surface+swapchain、双帧 in-flight、resize/OUT_OF_DATE 重建、present 前 capture、纹理 mip 链、销毁按帧槽延迟）；client --backend gl|vulkan|d3d11（默认 gl，d3d11 Linux 回退 gl）+ B 键运行时 GL↔Vulkan 切换保留比赛状态 + 窗口 resize；D3D11 接口对齐+alpha-test，windows_amd64 rhi object codegen 通过（client check 被 stb/miniaudio 缺 Windows 库挡住，既有问题）；验证：Jarama/Corkscrew 双后端同机位截图平均像素差 1.24/0.90、backend-test 切换+resize 不崩状态保留、Vulkan 菜单截图、52 测试全绿、黄金 hash 不变。报告 docs/BACKEND_REPORT.md
