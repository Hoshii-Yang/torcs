# 现成 Shader 案例调研与落地报告（2026-12-19，Phase 14）

用户要求「去找现成的 shader 案例」。本轮调研了开源/公开教程中
许可证友好的赛车/3D 游戏 shader 做法（只借鉴算法原理与参数量级，
不整段复制代码），选性价比最高的 3 项落地：**双级联 CSM 阴影、
解析式太阳辉光（bloom 替代）、程序化路面细节**。GL/Vulkan 双后端
等价，D3D11 HLSL 同步接口（windows 目标检查，未实机）。

## 案例清单

| 方向 | 现成案例 | 许可证 | 算法要点 | 950M 成本 | 结论 |
|---|---|---|---|---|---|
| Bloom | Dual Kawase / dual-filter mip pyramid（ARM Mali 经典做法；KWin forceblur 等开源实现） | MIT 等 | 5-tap 降采样 + 8-tap 升采样金字塔，阈值提取亮部后叠加 | 半分辨率链约 5-10% 帧时间（DDR3 带宽） | 需 HDR 离屏目标+后处理管线，本引擎当前 LDR 直出+shader 内 tonemap，无现成 post 链；本轮用解析式太阳辉光替代，真 dual-Kawase 列遗留 |
| CSM 级联阴影 | GPU Gems 3 practical split（λ 混合 log/uniform）；LearnOpenGL CSM；opensky 等开源引擎文档 | 公开教程/文档 | 视锥切片、每级联独立 ortho+texel snap、split 处双采样 blend 隐藏接缝、PCF | 多一遍深度 pass（远级联半分辨率），深度-only 很便宜 | **落地**：追逐相机固定双级联（近 36m + 远 170m），split 30m blend 14m |
| SSAO/GTAO | Intel XeGTAO（Jimenez et al. 2016） | MIT | 切片地平线积分、深度 mip、去噪；1080p RTX2060 约 0.56ms | 950M 约为其 1/6 算力且 DDR3 带宽，半分辨率也要数 ms；且需深度预通道/法线缓冲 | 遗留：先做真 bloom 管线时一并引入深度目标再评估 |
| 大气/天空 | Bruneton 预计算大气散射 | BSD-3 | Rayleigh/Mie 预计算 LUT、天空+空中透视 | LUT 采样便宜，但接入成本高（预计算工具链） | 借鉴 Mie 前向散射形状做太阳辉光；全套 Bruneton 遗留 |
| 色调映射 | Narkowicz ACES fit；Hable filmic | 公开公式 | 有理多项式拟合 ACES RRT+ODT | 可忽略 | 已有（Phase 13），参数与公开案例一致（2.51/0.03/2.43/0.59/0.14） |
| FXAA/TAA | NVIDIA FXAA；现代 TAA（jitter+motion vector+history clamp） | 公开算法 | FXAA 单 pass 边缘模糊；TAA 时间累积需速度缓冲 | FXAA 1-3%；TAA 需整套历史缓冲 | 已有 MSAA4，前向渲染下优于 FXAA；TAA 遗留（赛车高速 ghosting 风险） |
| 路面细节 | 程序化 value noise / detail normal 贴图（通用做法） | — | 世界坐标双尺度噪声调制 albedo，距离淡出防闪烁 | 每像素 2 次噪声，近处像素才算 | **落地**：hash-based value noise，无新纹理资产 |

出处（调研时核对）：
- Dual Kawase：deepwiki.com/taj-ny/kwin-effects-forceblur（5-tap down / 8-tap up 核）
- CSM：algorithm.tamnd.com/cascaded-shadow-maps（Zhang et al. split scheme、λ=0.5 GPU Gems 3）；github.com/jjgroenendijk/opensky shadows 文档（texel snap、PCF、质量档）
- XeGTAO：github.com/GameTechDev/XeGTAO（MIT，性能数字）
- Bruneton：ebruneton.github.io/precomputed_atmospheric_scattering（BSD-3）
- ACES：Narkowicz 2015 fit（多处开源实现参数一致）

## 落地实现

### 1. 双级联 CSM（`--cascades on|off`，默认 on）
- 近级联不变：半径 36m、1024（low），接触阴影质量保持阴影修复轮成果。
- 远级联：半径 170m、半分辨率（low=512），焦点前置 70m，caster
  剔除 240m；补上此前 36m 外无阴影的中景（看台/树木/帐篷影子）。
- shader 按相机距离 smoothstep(30±14m) 双采样 blend；近图外直接用远图。
- RHI：`Frame_Uniforms` 扩到 288B（light_vp_far + cascade vec4），
  新增 `set_shadow_far_texture`（GL unit2 / Vulkan set1 binding2 /
  D3D11 t2+s2）。SPIR-V 已用 glslang 重新生成。

### 2. 解析式太阳辉光（`--bloom on|off|<强度>`，默认 0.55）
- 天空 shader 加太阳圆盘 pow(mu,600)*2.4 + 双层 halo
  pow(mu,10)*0.30 + pow(mu,90)*0.55（Mie 前向散射形状），
  乘 sun_color 与强度，tonemap 前叠加；全景天空同样生效。
- 这是真 bloom 的廉价替代：无离屏目标、无带宽成本；代价是只有
  太阳辉光，车漆高光/灯光不泛光。真 dual-Kawase 需先建 post 链。

### 3. 程序化路面细节（无开关，随光照）
- 上-facing lit 表面双尺度 value noise（2.7/m 与 11/m）调制
  albedo ±10%，90m 内淡出。治 256px 沥青纹理近处平铺感，
  无新资产、三后端同数学。

## 截图（Jarama autopilot 300 帧同机位，960×540 软件渲染）
- `docs/shots/shader-default.jpg`：默认档（双级联+辉光+路面细节）
- `docs/shots/shader-off.jpg`：`--bloom off --cascades off` 对比
  （平均像素差 0.61，>16 占 0.67%——主要是中景阴影与路面细节）
- `docs/shots/shader-dusk.jpg`：黄昏档
- `docs/shots/shader-sun.jpg`：`--sun 0,18` 正对太阳，辉光可见
- `docs/shots/shader-vulkan.jpg`：Vulkan 同机位（与 GL 平均差 0.31，
  >16 占 0.11%，双后端等价）

## 性能评估（950M 1080p）
- 双级联：多一遍 512² 深度 pass + 中景 caster 深度绘制，
  深度-only 无颜色写；预计 <3% 帧时间。显存 +1MB。
- 太阳辉光/路面细节：纯 ALU，预计可忽略。
- 推荐档不变：`--res 1920x1080 --backend gl --shadows low
  --msaa 4 --aniso 8`（bloom/cascades 默认开）。
- 本机软件渲染帧时间不可外推（远级联 alpha-test caster 在
  llvmpipe 上很贵，真机深度 pass 便宜得多）。

## 遗留
- 真 dual-Kawase bloom + GTAO：需 HDR 离屏目标与 post 管线
  （GL FBO / Vulkan 附件改造），建议单独一轮。
- Bruneton 全套大气、TAA、detail normal 贴图：按需再排。

代码来源：全部 Muse 自己写（Freebuff 程序驱动已被 strike 禁用；
1214 网页版未用）。本地提交，未 push。
