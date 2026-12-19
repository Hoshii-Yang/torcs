# GT 式烘焙反射报告（2026-12-19，Phase 15）

用户要求：「接下来加反射吧，和 GT 赛车一个手法，不要实时反射」，
补充目标：画面只需要 **GT 赛车 4（Gran Turismo 4）水平**就够，
烘焙感、车漆环境反射、整体氛围优先，不追求现代 PBR。

## 与 GT4 手法的对应关系

GT4 在 PS2 上没有实时反射渲染，车漆的「活」来自预烘焙环境贴图
（每条赛道/时段一张静态 env map）+ 低分辨率模糊 + Fresnel 掠射
增强，动态物体（对手车、建筑近景）不进反射，靠氛围骗眼睛。
本轮逐项对应：

| GT4 手法 | 本实现 |
|---|---|
| 静态烘焙环境图，不逐帧渲染反射 | 会话加载时生成一次 256×128 等距柱状 env map，帧内零反射 pass |
| 低分辨率 env + 模糊 | 256×128 + 完整 mip 链，粗糙度选 mip（roughness→lod 0..5） |
| 车漆强反射、路面弱 | 车漆 reflectivity 0.9，场景按 ACC spec 系数推导 0.04..0.5，玻璃/水面下限 0.55，路面带 0.06 |
| Fresnel 掠射增强 | Schlick F0=0.04，`mix(fres, 1, refl*0.38)` 给清漆层留地板 |
| 环境色染色车漆 | `mix(白, albedo*1.6, refl*0.35)` 轻染色，清漆不全染 |
| 时段氛围 baked 进 env | 太阳圆盘+双层 halo 烘进 env 图；黄昏/清晨/正午预设用对应渐变天空重烘 |
| 动态物体不入反射（取舍） | 同样不入：对手车（暂无 AI）、近景建筑只以全景/地面色近似 |

选等距柱状 2D 而非 cubemap 的理由：现有纹理管线三后端都已有
2D mip 链（GL GenerateMipmap / Vulkan blit 链 / 本轮给 D3D11 补的
GenerateMips），cubemap 需 RHI 新增纹理类型与三后端采样改造；
等距柱状极点拉伸在 256×128 模糊采样下不可见，GT4 本身也是
低清 env。这是以 GT4 为标杆的成本取舍，不是现代 PBR 路线
（无 GGX、无预过滤重要性采样、无 BRDF LUT）。

## 环境图生成（client/envmap.odin）

- 每次会话加载（换赛道/换车/切后端）生成一次，时段预设随之
  重烘；帧内不更新。
- 有 `background-sky.png` 全景且无时段预设：按天空穹顶的
  方位/地平线 v≈0.42 映射采样全景烘焙，反射与可见天空一致；
  下半球向地面色（雾色压暗）混合，避免把眼平线景物当车底反射。
- 无全景或有时段预设：解析渐变天空（与 sky shader 同曲线）+
  地面半球兜底。
- 太阳圆盘 pow(mu,600)*2.2 + halo pow(mu,90)*0.55 +
  pow(mu,8)*0.16 烘入，LDR 纹理钳制为白热——这是掠射时在车漆
  上拉出高光 streak 的来源。
- 显存：256×128 RGBA + mip ≈ 170KB，可忽略。

## 材质与合成

- 反射率走闲置的 `u_mat_spec.w`（per-draw uniform，零新通道）；
  粗糙度由 ACC shininess 推导
  `rough = clamp(1 - log2(shi)/7, 0.05, 1)`（车漆 shi=60 →
  rough≈0.16，路面 shi=50 场景批次按各自 shi）。
- 合成顺序：漫反射 + Blinn 高光 + **环境反射** → 距离/高度雾
  → ACES 色调映射。反射受阴影轻调制（0.55+0.45*shadow，
  环境光不全黑，GT4 式烘焙感）。
- 开关 `--reflections on|off|<强度>`，默认 **0.7**（初版 0.85
  车顶过曝发粉，按 GT4 观感收敛后定 0.7，Fresnel 地板
  0.55→0.38）。
- 三后端同数学：GL unit3 / Vulkan set1 binding3 / D3D11 t3+s3；
  Frame_Uniforms 扩到 304B（env vec4）；SPIR-V 已用 glslang
  重生成；HLSL 同步（顺带修了 HLSL 高光被 `u_mat_spec.w>0`
  门控永不执行的既有 bug，w 现为反射率）。D3D11 纹理补全
  mip 链（GENERATE_MIPS），此前单 mip 使各向异性/粗糙度 lod
  在 D3D 路径无效。

## 截图（Jarama autopilot 300 帧同机位，960×540 软件渲染）

- `docs/shots/refl-jarama-default.jpg`：默认档，车顶/后窗天空
  反射、护栏帐篷轻反射
- `docs/shots/refl-jarama-off.jpg`：`--reflections off` 对比
  （与默认平均像素差 2.22，>16 占 0.79%，集中在车漆与玻璃）
- `docs/shots/refl-jarama-dusk.jpg`：黄昏档，暖色 env 反射
- Vulkan 同机位截图本轮未能取得：本机当前 SwiftShader ICD
  （Chromium 附带版）窗口路径在 swapchain 后 segfault，已用
  基线提交 207047a 对照验证为既有问题、非本轮引入；
  vkprobe 离屏像素断言全过（含新 binding3 描述符布局），
  SPIR-V 编译通过。双后端像素对比待 ICD 恢复后补。

## 性能评估（GTX 950M 1080p）

- 帧内成本：lit 像素多一次 env 纹理采样（256×128 全 mip，
  高速缓存命中）+ 约 20 条 ALU；无额外 pass、无离屏目标。
  预计 <1% 帧时间，接近零。显存 +170KB。
- 生成成本：会话加载时 CPU 烘焙 32K 像素，一次性 <10ms 量级。
- 推荐档不变：`--res 1920x1080 --backend gl --shadows low
  --msaa 4 --aniso 8`（reflections 默认开）。

## 验证

- 55 单元测试全绿；黄金 hash `433eadd906ac353a` 不变（物理未动）。
- GL 同机位默认/off/黄昏截图如上；vkprobe 离屏全过；
  windows_amd64 rhi 对象生成通过（D3D11 HLSL 未实机）。
- backend-test 本轮因上述 ICD 问题在切 Vulkan 时 segfault，
  基线同现，非本轮回归；GL 路径 300 帧 autopilot 正常。

## 遗留

- 动态物体不入反射（GT4 同款取舍）；近景建筑反射只有全景
  近似。
- env 图为全局一张（非逐位置探针），长赛道不同区段反射相同
  ——GT4 亦然，按需再排多探针。
- Vulkan 窗口路径 ICD segfault 待环境恢复后复验双后端像素。

代码来源：全部 Muse 自己写（Freebuff 禁止程序驱动；
1214 网页版未用）。本地提交，未 push。
