# Phase 9 计划：光照 / 天空盒 / 阴影

日期：2026-12-19。现状：75 赛道 ACC 场景 + 93 车，GL/Vulkan 双后端
主循环（B 键切换），52 测试全绿，黄金 hash 433eadd906ac353a。
画面为纯纹理色：无光照、无阴影，天空是清屏色。

## 素材与数据发现（动手前核实）

- 每条赛道 XML 的 `Graphic` 段自带环境参数：`background color`、
  `ambient color`、`diffuse color`、`specular color`、
  `light position x/y/z`（如 Jarama 4400/-9000/3000、Corkscrew
  1500/450/300 并注释约 15:00 十月中旬）。`Local Info` 段有
  `time of day`、`sun ascension`。直接用这些做默认太阳/环境光，
  与上游画面意图一致。
- 天空素材：32 条赛道目录有 `background-sky.png`（2048x512 全景），
  上游共享 `data/data/objects/background-sky.ac` 是半径 3500、
  高 ±885 的 16 边圆柱贴该全景；base 数据另有
  `data/data/sky/` 云层贴图（本轮不用，留作后续）。
  无全景的赛道用程序渐变天空兜底。
- 法线：ACC 场景/车模顶点自带 6-float（pos+normal），assets 解析
  已保留并变换到世界系；老 .ac 只有 3-float，法线为零，客户端
  建 chunk 时补面法线。ACC 材质行有 rgb/amb/emis/spec/shi/trans，
  现解析只取 rgb/trans，本轮补 amb/spec/shi。

## 架构决定

- 顶点格式加法线：pos(3) color(3) uv(2) normal(3)，stride 32->44，
  attr location 3。HUD/菜单法线为零且走 unlit 模式，不受光照影响。
- Shader 模式 uniform `u_lit`：0=unlit（HUD/菜单/--lighting off）、
  1=lit（方向光+环境光+雾+阴影采样）。世界坐标 varying 供雾与阴影。
- 帧级 uniform（light VP、太阳方向/颜色、环境光、雾、天空色、
  相机位置）走 uniform buffer：GL 用普通 uniform 按名设置；
  Vulkan 用 descriptor set 1 binding 0 的 UBO（每帧槽一份，
  host-visible，dirty 时在 draw 前 memcpy），push constants 只留
  per-draw 的 mvp + use_tex/alpha_test/lit。push 上限 128B，
  mvp+3 int = 80B 不超。
- SPIR-V 改真编译：本机已装官方 glslang 16.7.0
  （~/workspace/tools/glslang），`tools/spirv/gen_spirv.py` 改为调
  glslang 编译 rhi/shaders/*.vert/.frag 并 patch 数组；手写汇编
  退役。GL 版 shader 与 Vulkan 版同逻辑、不同声明头
  （client_gl.vert/.frag 等），源都在 rhi/shaders/。
- RHI 程序种类：create_program 增加 kind（Client/Sky/Shadow_Depth），
  Vulkan 按 kind 选内嵌 SPIR-V，GL 按 kind 编对应 GLSL；
  旧的传源码接口保留兼容 vkprobe（kind=Client）。
- 帧契约扩展：begin_frame（acquire/清状态）-> [begin_shadow_pass
  -> casters -> ] begin_main_pass(clear) -> draws -> end_frame。
  Vulkan 的 render pass 从 begin_frame 推迟到 begin_main_pass；
  阴影是独立 depth-only render pass（finalLayout SHADER_READ_ONLY）。
  GL 阴影走 FBO depth texture。capture/end_frame 语义不变。
- 阴影贴图是 RHI Texture 的一种（create_shadow_map），采样绑定：
  GL 纹理单元 1；Vulkan set 1 binding 1（clamp-to-border，
  border=1 即图外全亮）。手动 3x3 PCF（两后端同一算法），
  alpha-test caster 在 depth shader 里 discard（树木影子带洞）。
- Pipeline 扩展：depth_write_disable（天空）、no_color_write 与
  shadow_pass（阴影 caster）、depth_bias（polygon offset 防 acne）。

## 小迭代

- 9.0 本计划 + track 环境参数解析（Graphic 段 -> Track.env，
  缺省值合理）+ 单元测试。验收：track 测试绿，Jarama/Corkscrew
  环境值与 XML 对账。
- 9.1 顶点法线 + GL 光照 shader（方向光+环境光+距离雾）+
  --sun 方位,高度 / --time noon|dusk / --lighting on|off，
  材质 amb/spec 进顶点（amb 系数编码进 color 的第 4 分量？
  否：color 保持 vec3，amb/spec 以批次 uniform 传入——批次已有
  分组，chunk 增加 amb/spec 字段，draw 前 set_uniform）。
  验收：GL autopilot 截图有明暗层次，--lighting off 与旧画面一致，
  测试全绿。
- 9.2 天空：全景圆柱（background-sky.png，深度 far-plane 技巧、
  不随相机平移）+ 渐变兜底（地平线=雾色）+ 清屏色改地平线色。
  验收：Jarama/Corkscrew 截图天空为官方全景，无全景赛道渐变正常。
- 9.3 GL 阴影：shadow map（单级联正交、跟随车辆+前探、texel
  对齐防抖）、caster 剔除、PCF、--shadows on|off|low|high
  （1024/2048）。验收：截图车辆/建筑/树木影子可见且方向与太阳一致，
  关阴影帧时间对比记录。
- 9.4 Vulkan 等价：glslang 编 SPIR-V（client/sky/shadow 三对）、
  UBO 帧 uniform、阴影 render pass + 采样、vkprobe 增补光照/阴影
  像素断言。验收：vkprobe 全过，Vulkan Jarama 截图与 GL 同机位
  对比，backend-test 切换不崩。
- 9.5 D3D11 接口对齐：HLSL 补法线/光照/雾，新增 RHI 入口 stub
  （shadow map 返回空、pass 为 no-op，注明未实机），
  windows_amd64 rhi object codegen 通过。
- 9.6 收尾验证：GL Jarama/Corkscrew/Nordschleife + Vulkan Jarama +
  黄昏预设截图；75 赛道场景扫测不回归；全部测试 + 黄金 hash；
  性能数字（光照/阴影开/关 draw call 与帧时间，软件渲染注明）；
  README/PROGRESS 更新，docs/LIGHTING_REPORT.md。

## 风险与取舍

- 材质 rgb 对带纹理批次：上游多为白色，客户端现强制白色；
  改为 rgb 乘纹理前先抽查数据，若普遍非白则保留强制白色、
  只用 amb/spec，避免画面整体变暗与旧截图不可比。
- light position 坐标系：按世界系（x 东 y 北 z 上）方向向量用；
  截图验证影子方向合理性，不对再换轴。
- 软件渲染帧时间只作相对参考；真 GPU 表现未验证，如实标注。
- 不做：夜间车灯、动态天气/云层动画、环境映射（env.png）、
  多级联阴影、半透明物体投影。
