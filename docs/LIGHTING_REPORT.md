# Phase 9 报告：光照 / 天空 / 阴影

2026-12-19。计划见 `docs/PHASE9_PLAN.md`（9.0–9.6 小迭代）。
一句话：**天空（官方全景优先+渐变兜底）、方向光+环境光+材质系数、
单级联 shadow map 三件套在 GL 与 Vulkan 双后端等价落地**，
D3D11 接口对齐（windows 目标代码生成通过，未实机）。

## 方案

### 数据来源（全部用官方数据，不编造）

- **太阳/环境**：赛道 XML `Graphic` 段自带 `light position x/y/z`、
  `ambient color`、`diffuse color`、`specular color`、`background color`
  （如 Jarama 光位 4400/-9000/3000、Corkscrew 1500/450/300 并注明
  约 15:00 十月中旬）。`track.Environment` 解析之，缺字段走默认值。
  两处校准（代码内注明）：环境光下限 0.18、XML 太阳高度下限约 20°
  ——Corkscrew 原始值（环境光 0.05–0.10、太阳 z=0.19）按公式渲染
  接近黄昏，比上游固定管线输出暗得多；显式 `--sun/--time` 不受下限影响。
- **天空**：32 条赛道目录自带 `background-sky.png`（2048×512 全景），
  按上游 `background-sky.ac` 的圆柱天幕方式渲染（只随相机方向、
  不随位置，深度钉远平面）。个别全景顶部有黑边行（nordschleife），
  加载时扫描首个非黑行作 UV 起点。无全景的赛道用程序渐变
  （地平线色=赛道 background 色，天顶为其加深版）。
  时段预设（noon/morning/dusk）强制渐变，避免白天全景与黄昏太阳打架。
- **法线**：ACC 场景/车模顶点自带法线（6 float 位置+法线），解析器
  本来就保留并变换到世界系；旧 `.ac` 无 法线时客户端补面法线；
  ribbon/占位盒用朝上/面法线；双面材质背面自动翻法线。
- **材质**：ACC 材质行 `rgb/amb/emis/spec/shi/trans` 全解析，
  批次分组键加入材质，逐 draw 传入 shader。

### 光照模型

```
c = albedo * (emis + amb * ambient)
  + albedo * diffuse_rgb * sun_color * NdotL * shadow
  + spec_rgb * sun_color * Blinn(spec_pow) * shadow
```
之后距离雾（350m→2600m 线性）混向地平线色，天空与雾同色衔接。
HUD/菜单走 unlit 模式不受影响。`--lighting off` 回到纯纹理色。

逐 draw 参数打包进 128B push constants（mvp + 模型位置/yaw +
材质三组 vec4，flags 打包在 emis.w：1=use_tex 2=alpha_test 4=lit）；
逐帧光照状态走 `rhi.Frame_Uniforms`（192B：light_vp、太阳、环境、
雾、相机、天空色）。顶点格式加法线（stride 32→44，location 3）。

### 阴影

单级联 shadow map：正交投影半径 95m、中心在车前方 35m、光空间
texel 对齐防抖动；3×3 PCF 软边；法线偏移 0.05 + 深度 bias +
多边形偏移三重防 acne；alpha-test 材质（树木/围栏）在深度
pass 同样 discard，镂空投射正确；半透明批次不投射。
场景建筑/树木/车辆投射，路面/地形/车辆接收。
`--shadows off|low|high`（low/on=1024 默认，high=2048）。

### 双后端等价

- RHI 帧契约：`begin_frame → [begin_shadow_pass → casters →]
  begin_main_pass → draws → end_frame`；新增 program kind
  （Client/Sky/Shadow_Depth）、`create_shadow_map`、
  `set_frame_uniforms`、`set_shadow_texture`；pipeline 新增
  depth_write_disable/depth_lequal/no_color_write/shadow_pass/depth_bias。
- GL：三套 GLSL（`rhi/shaders/*_gl.*`），阴影 FBO 深度纹理
  clamp-to-border 白边（图外=受光），帧 uniform 位置缓存。
- Vulkan：同数学 GLSL（`rhi/shaders/*.vert/.frag`），SPIR-V 改由
  官方 **glslang 16.7.0** 编译（`tools/spirv/gen_spirv.py`，
  退役 Phase 8 的手工汇编）；帧 UBO 在 descriptor set1 binding0
  （每帧槽一份、持久映射），阴影采样 set1 binding1；阴影专用
  depth-only render pass（CLEAR/STORE、UNDEFINED→SHADER_READ_ONLY）。
- D3D11：HLSL 三件套镜像同公式，128B push cbuffer b0 + 192B 帧
  cbuffer b1，阴影图 R32_TYPELESS（DSV+SRV）+ border 白采样器，
  NORMAL 语义。`odin build rhi -target:windows_amd64
  -build-mode:object` 通过；**仍无 swapchain/present、从未在
  Windows 实机运行，HLSL 运行时编译未验证**，如实标注。

### 参数与开关

| 开关 | 说明 |
|---|---|
| `--lighting on\|off` | 光照总开关（驾驶中 L 键切换） |
| `--shadows off\|low\|high` | 阴影关 / 1024（默认）/ 2048 |
| `--time noon\|morning\|dusk` | 时段预设（太阳/环境/天空/雾整套） |
| `--sun 方位,高度` | 太阳方向（度，方位 0=+x 东、逆时针向北） |
| （默认） | 赛道 XML Graphic 段 |

## 验证

- **vkprobe** 新增像素断言：光照地面左半被遮挡（102）右半全亮
  （255）与预测值精确一致；天空渐变上下色断言；原有
  alpha-test/blend/窗口 present 断言全过。
- **双后端同机位**：Jarama autopilot 300 帧 GL vs Vulkan
  平均像素差 **0.98**，差 >16 的像素占 0.10%（llvmpipe vs
  SwiftShader 软件渲染）；scene/shadow draws 完全一致（44/45）。
- **backend-test**：GL→resize→Vulkan→resize→GL 切换不崩、状态保留。
- **扫测不回归**：75 赛道 / 93 车 / 75 场景（398.7 万面）全 ok，
  警告数与 Phase 7 一致（场景 9 警告）。
- **54 测试全绿**（新增 track 环境解析、assets 材质光照系数），
  **黄金 hash `433eadd906ac353a` 不变**。
- 截图（`docs/shots/`）：`lighting-jarama-gl.png`、
  `lighting-jarama-vulkan.png`（同机位）、
  `lighting-corkscrew-gl.png`（450 帧）、
  `lighting-nordschleife-gl.png`（600 帧，森林+全景背幕+车影）、
  `lighting-jarama-dusk.png`（黄昏预设，长影+橙色渐变）。

## 性能（软件渲染，仅供参考）

Jarama autopilot 300 帧，llvmpipe（GL）/ SwiftShader（Vulkan），
无 GPU，本机数字不代表真实显卡：

| 配置 | 帧时间 | scene draws | shadow draws |
|---|---|---|---|
| GL `--lighting off` | 20.5 ms | 44 | 0 |
| GL 光照、阴影关 | 30.9 ms | 44 | 0 |
| GL 阴影 low 1024（默认） | 80.5 ms | 44 | 45 |
| GL 阴影 high 2048 | 135.3 ms | 44 | 45 |
| Vulkan 阴影 low 1024 | 214.2 ms | 44 | 45 |

阴影 pass 在软件渲染下是大头（深度 pass 逐像素 + PCF 采样）；
真实 GPU 上 1024 单级联通常可忽略。Corkscrew 450 帧 GL 73ms
（scene 164 draws 量级）、Nordschleife 600 帧 63.6ms。

## 提交（本地，未 push）

- `6fc4249` 9.0 计划 + track.Environment 解析
- `44b846a` 9.1–9.3 GL 光照/天空/阴影 + RHI 帧 uniform
- `88e37b7` 9.4 Vulkan 等价 + glslang SPIR-V + vkprobe 断言
- `d78458f` 9.5 D3D11 接口对齐（windows check）
- 9.6 本报告 + README/PROGRESS + 截图 + 亮度校准/全景黑边修复

## 遗留问题

- 无夜间车灯、无动态天气/云层动画、无环境映射（`env.png` 未用）。
- 阴影单级联 95m 半径，远处无阴影（雾效掩盖）；无多级联 CSM。
- 半透明物体不投射阴影；blend 批次仍未排序（Phase 7 遗留）。
- D3D11 未实机：无 swapchain/present，HLSL 未在 Windows 编译运行；
  GL 4.6 / 真实 GPU / 手柄 / 音频仍无实机验证（本机 llvmpipe 上限
  GL 4.5、SwiftShader Vulkan）。
- 5 条赛道场景对齐未解（Phase 7 遗留），其阴影位置随场景偏移。
