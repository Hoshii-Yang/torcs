# 阴影修复报告（2026-12-19）

用户看 `docs/shots/gfx-jarama-default.jpg` 指出「阴影不对」：车下几乎无
接触阴影、车像浮在路面，右侧围栏阴影条纹不自然。

## 根因

车辆确实参与 shadow pass（`client/render_frame.odin`），问题在参数量级：

1. **级联半径过大**：单级联 ortho 半径 95m、1024 图，texel ≈ 18.5cm，
   车宽仅约 10 texel，3×3 PCF 一糊接触阴影就散了；alpha-test 围栏
   细丝同理呈断续条纹。
2. **depth bias 过大（peter-panning）**：bias 0.0015 × 深度范围
   （near 20 / far 700，共 680m）≈ 沿光线 1.0m，接近车高，车影被
   推离车身并冲淡；再叠 polygon offset 2 和法线偏移 0.05m。
3. **强度偏低**：shadow_strength 0.75，环境光下限下接触面不够暗。

## 修复（后端，只动渲染/阴影）

- `SHADOW_RADIUS` 95 → 36m，焦点前置 35 → 18m（texel ≈ 7cm @1024，
  high 2048 ≈ 3.5cm）；光源眼距 320 → 170m，near/far 20/700 → 40/340。
- depth bias 0.0015 → 0.00025（≈ 沿光线 7.5cm）；polygon offset
  2 → 1；法线偏移 0.05 → 0.03m（GL/Vulkan shader 同改，SPIR-V 已
  用 `tools/spirv/gen_spirv.py` 重新生成）。
- shadow_strength 0.75 → 0.92。
- shadow caster 距离剔除 115 → 58m（随半径收紧，draws 略降）。
- `--shadows off|low|medium|high` 档位不变；代价：36m 外无阴影
  （此前 95m），近处质量优先，远景有雾效遮掩。

## 验证（Jarama autopilot 300 帧同机位，960×540 软件渲染）

- 截图：`docs/shots/shadow-fix-jarama-{default,dusk,vulkan}.jpg`
  （对比修复前 `gfx-jarama-default.jpg` / `gfx-jarama-dusk.jpg`）：
  车左下方接触阴影清晰、方向与太阳方位一致，围栏条纹明显减轻；
  黄昏长影方向正确。
- GL vs Vulkan 同机位平均像素差 1.48、>16 占 1.41%（含 GL 本机
  MSAA 回退 vs Vulkan MSAA4 的边缘差异，与 Phase 13 同量级）。
- 55 测试全绿；黄金 hash `433eadd906ac353a` 不变；backend-test
  （GL→Vulkan→GL + resize + 全屏）不崩；release 构建通过。

代码来源：本轮全部 Muse 自己写（Freebuff 程序驱动已被服务端
strike 不再使用；1214 网页版未用）。本地提交，未 push。
