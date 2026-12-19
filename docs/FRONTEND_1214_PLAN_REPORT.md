# Phase 17 前端画面报告：吸收 1214 方案（GT4 标杆）

日期：2026-12-19。方案来源：DeepSeek V4.1 Flash 1214（WorkBuddy 网页版）给出的阶段方案，用户原话「1214大人给的方案（拿不到电脑你也来搞前端）」。代码由 Muse 编写（Freebuff 禁程序驱动，未用）。验收流程按 `~/workspace/custom-skills/shader_craft/SKILL.md` 五铁律：阴影深、方向形状对、天空不灰、尾追验收、先采样再调参。参考图：GT4 纽北/车库实机、原版 Speed Dreams 2.2.3 实机（用户提供）。

## 方案逐项采纳/不采纳

| 1214 方案项 | 处置 | 理由 |
|---|---|---|
| 假阴影（纯 blob）替代 shadow map | **不采纳为替代，采纳为补充** | 已有真双级联 CSM（近 28m/远 170m、3×3 加权 PCF、alpha-test 投影），比纯假影强；blob 双层接触影叠加治漂浮感 |
| 无后处理 | **不采纳** | 已有 ACES+曝光/色温、MSAA4、各向异性 8、解析式太阳辉光，均已校准，不倒退 |
| 双层 Blob 接触阴影 | ✅ 采纳 | 中心深椭圆（alpha 0.92）+外层柔影（0.45），贴地四边形半透明黑，随太阳方向偏移，`--blob-shadow on\|off` 默认开 |
| 静态烘焙 AO | ✅ 采纳 | 加载时程序生成：竖直面（护栏/看台/广告牌等）底部 1.2m 内顶点色压暗至 0.62，不改原始数据 |
| 草地压橄榄/森林绿、沥青压暗+污渍、护栏纵向渐变 | ✅ 采纳 | 材质分类 flag（grass/asphalt/guardrail/curb）程序化调制，`--material-grade on\|off\|<强度>` |
| 车漆提亮提饱和、双 lobe 清漆、玻璃深色+高光带、尾灯自发光+光晕 | ✅ 采纳 | 半球环境光+双 lobe 高光、玻璃 env 反射下限 0.95、尾灯 emissive+径向光晕 sprite（不用 Bloom pass） |
| `--render-scale 0.75\|1.0` | ❌ 本轮不做 | 真内部分辨率缩放需三后端 offscreen RT+upscale blit，成本与风险不低；仅缩 viewport 会让画面缩在角落，不是真功能。已有 `--res` 可降分辨率救低端，render-scale 留待后续小迭代 |
| 雾=地平线天空色、阴天预设 | ✅ 采纳 | 指数雾、雾色=地平线色；`--weather overcast` 亮灰白天空+冷灰绿雾（GT4 纽北式），默认仍晴空蓝（用户要求天空别灰） |
| GT4 式尾追相机 | ✅ 采纳 | 默认追逐改后 8.5m/高 3.2m/目标前 11m（原 13/5.5/18）；`--camera close` 后 6.2m/高 2.3m |

既有更强系统全部保留：双级联 CSM、静态烘焙 env 反射（`--reflections` 默认 0.7）、ACES、MSAA4、各向异性 8、高度雾、天空饱和校准（`--sky-saturation` 默认 2.0）。

## 阴影改进（本轮第一优先级，用户三次反馈「不行→太淡→而且也不对」）

根因与修复：
1. **太淡**：shadow strength 0.92→**0.97**（新增 `--shadow-strength <float>`）；ambient floor 0.18→0.12；阴影区 ambient 同步压暗（`mix(1-0.62*strength,1,vis)`），env 反射阴影内 ×0.32——环境光不再把影冲淡。
2. **方向/形状不对**：Jarama XML 太阳仰角仅约 17°，影子拖数米且发散；env 推导太阳仰角下限抬到约 33°（预设/显式 `--sun` 不受限），影子变短紧贴车身，与 GT4/原版参考一致。近级联半径 36→28m、混合带 14→8m、bias 0.00025→0.00012（peter-panning 减小）、PCF 中心加权、normal offset 0.03→0.015m。
3. **接触感**：blob 内椭圆放大到超出车身轮廓（初版藏在车底、CSM 关掉后几乎不可见，隔离截图验证后修正），外层 alpha 0.28→0.45。
4. **方向核对**：截图机位车头向东、太阳在右前方（东南），车影落在左后方（西北）——与太阳方位一致，左右未反。见标注图 `docs/shots/frontend-shadow-direction.jpg`。

像素采样（960×540，Jarama/cavallo autopilot 300 帧同机位，区域均值；before 为 Phase 17 前、相机较远，采样框为近似同区域）：

| 采样点 | before | after | 说明 |
|---|---|---|---|
| 天空 | (133,167,201) | (107,152,201) | 蓝更深、饱和更高，不灰 |
| 车影（车左） | (82,82,81) | **(48,48,48)** | 明显深黑 |
| 受光沥青（车右） | (103,101,101) | (86,86,86) | 沥青压暗 |
| 影/受光比 | 0.80 | **0.56** | 对比大幅拉开，接近 GT4/原版深影 |
| 草地（右） | (111,107,83) | (61,69,17) | 黄绿→橄榄绿 |
| 阴天天空 | — | (170,178,179) | 亮灰白，非脏灰 |
| 阴天车影/受光 | — | 71 / 85 | 阴天 blob 仍成立（强度 0.55） |

## 截图（docs/shots/，Jarama/cavallo，autopilot 300 帧，GT4 式尾追）

- `frontend-before.jpg` 改前
- `frontend-after.jpg` 默认晴空尾追
- `frontend-close.jpg` `--camera close` 近景特写（车顶/尾翼/车底影/尾灯光晕）
- `frontend-shadow-direction.jpg` 太阳方向与车影方向标注对照
- `frontend-blob-only.jpg` `--shadows off` 仅 blob（隔离验证接触影）
- `frontend-overcast.jpg` `--weather overcast` 阴天氛围（对照 GT4 纽北）
- `frontend-dusk.jpg` 黄昏

## 开关汇总（新增）

`--blob-shadow on|off`（默认 on）、`--shadow-strength <float>`（默认 0.97）、`--material-grade on|off|<float>`（默认 1）、`--weather clear|overcast`（默认 clear）、`--camera chase|close`（默认 chase 新构图）。

## 三后端同步

GL GLSL / Vulkan SPIR-V（`tools/spirv/gen_spirv.py` 重新生成）/ D3D11 HLSL 同数学；Frame_Uniforms 304→320B（新增 frontend vec4：材质分级/车漆增强/阴天因子/blob 强度），三后端同步；新增材质 flag 位（blob/car/grass/asphalt/guardrail/glow/curb）。顺带修 D3D11 纹理绘制 diffuse 顶点色与 GL/Vulkan 不一致的旧 bug。

## 性能评估（GTX 950M 2GB 目标机，估算非实测）

新增成本：blob+尾灯光晕共 3 个小四边形 draw、材质分级为 fragment 内分支调制、烘焙 AO 加载时一次性——帧时间增量 <1%，显存增量可忽略（无新纹理/RT）。软件渲染（llvmpipe）截图帧时约 170ms 仅作正确性验证，不外推性能。

## 验证

- 55 单元测试全绿（3+6+6+2+28+1+8+1）。
- 黄金 hash `433eadd906ac353a` 不变（物理未动）。
- release 构建通过；backend-test 通过（本机 Vulkan ICD 既有异常，backend-test 实际在 GL 上完成切换/全屏/180 帧，Vulkan 同机位像素对比待 ICD 恢复或真机补——既有问题，非本轮引入）。
- windows_amd64 rhi 对象代码生成通过（HLSL 未在真 Windows 运行，D3D11 swapchain/present 仍未完成，为既有遗留）。
- 本地提交，不 push（按本轮指令）。

## 遗留

- `--render-scale` 未做（理由见上）。
- 左侧山坡草地贴图未被分类为 grass（纹理名不含 grass），仍偏黄绿，与右侧橄榄草地有色差；后续可扩分类或按区域处理。
- 真机（GTX 950M）GL 4.6/D3D11/手柄/声音仍待用户下载验收；影深/蓝度默认档待用户观感确认后再定。
