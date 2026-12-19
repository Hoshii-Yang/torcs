# 天空云层报告（RR2 攻坚 C 线）

程序化云层：晴空积云 + 黄昏云层，GT4 水平验收（天空不灰、云层自然，不过度调艳）。

## 实现

- 三后端同数学：GL `rhi/shaders/sky_gl.frag`、Vulkan `rhi/shaders/sky.frag`
  （SPIR-V 已用 `tools/spirv/gen_spirv.py` 同步到 `rhi/vulkan_spirv.odin`）、
  D3D11 内嵌 HLSL `ps_sky`（`rhi/d3d11_resources.odin`）。
- 轻量解析式（核显友好）：天空平面投影 `dir.xy/(h+0.16)` + value-noise fbm。
  无纹理采样、无 raymarch；每像素 7 次 noise 求值（主 fbm 4 倍频 + 朝阳侧
  fbm3 做明暗梯度），hash 为 fract 型无 sin。地平线以下 / `cloud_opacity=0`
  提前返回。
- 晴空：白色云顶 + 蓝色（非灰色）阴影面，保持 `sky_saturation` 的蓝天不灰；
  朝阳前向散射提亮薄云边缘。
- 黄昏档：太阳高度角驱动混合（`--time dusk` / 低 `--sun` 自动生效，无新预设
  管线）——云层横向拉伸成层云、受光面暖橙、阴影面紫蓝、覆盖率略升。
- 阴天（overcast）：覆盖率拉到 0.88、明暗压平，灰白云盖（带一点蓝绿，不死灰）。
- 雾色融合：近地平线云色熔入 fog/horizon 混合色且 alpha 渐隐，云层与距离雾
  无硬切。相机位置给云平面极小视差，行驶时云层缓慢相对移动。
- 全景图（background-sky.png）与渐变天空两条路径都叠加云层，太阳辉光在其后。

## 参数（graphics.cfg 热重载）

| 键 | 默认 | 含义 |
|---|---|---|
| `cloud_cover` | 0.40 | 覆盖率 0..1 |
| `cloud_opacity` | 0.92 | 云 alpha（0 = 关） |
| `cloud_scale` | 1.0 | 云团频率 |
| `cloud_softness` | 0.34 | 边缘柔和度 |

管线：`Lighting.cloud_*` → `Graphics_Params`（cfg 解析/钳制/热重载）→
`Frame_Uniforms.sky_cloud`（追加在结构体末尾，旧偏移不变；400B）→
GL uniform / Vulkan UBO / D3D11 cbuffer（ByteWidth 384→400）。

## 验收

- 截图 1920×1080（Jarama，GL，render-scale 1）：
  `docs/shots/sky-clouds-clear.jpg`（晴空积云）、
  `docs/shots/sky-clouds-dusk.jpg`（`--time dusk` 黄昏层云）。
- 帧时对比（本机 llvmpipe 软件渲染 + 多线并行抢 CPU，绝对值无意义，
  只看同条件相对）：`--bench --res 1920x1080 --frames 180`，
  无云 main 247.7ms / 有云 main 230.1ms——云层开销淹没在噪声里；
  真机核显上 7 次解析 noise/像素预计 <0.2ms@1080p，待用户真机确认。
- 黄金 hash 不变：`433eadd906ac353a`。
- verify 结果见提交信息 / 当次运行记录。
