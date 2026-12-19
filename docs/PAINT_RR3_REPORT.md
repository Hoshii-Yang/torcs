# RR3 阶段 B 车漆金属感 + Blob 柔影报告 — pre-alpha 0.2.1_78

> 2026-12-19，星定：天空盒后期，先搞车漆；后补 RR3 参考对照阴影，
> Blob 调向 RR3 式柔和扩散灰影，强度随太阳仰角/时段联动。
> 未 commit/push，待星说提交。准则：前端速度第一，后端扎实第一。

## 落地

### 车漆金属感（RR3 阶段 B）
- **金属漆片 flake**：车体局部坐标 3D hash 细胞（~1.1cm），
  高光方向 glint 闪烁 + 轻微明度颗粒，贴漆面不随世界漂移。
- **清漆高光带收紧**：宽 lobe 0.38→0.26，新增紧 lobe
  `clearcoat × 0.55 × pow(ndh, shi×2.2)`，高光带沿曲面流动。
- **env 反射 mip 更锐一档**：车漆采样 lod 减 `env_sharpness`
  （默认 0.7），反射更 crisp；**强度保持 0.1.2_76 定档**
  （refl_car_weight 1.10 / fresnel 0.44 不动），饱和公式不动，
  与赛道一致不艳。
- 参数全进 graphics.cfg 热调：`paint_flake=0.35`、
  `clearcoat=1.0`、`env_sharpness=0.7`。Frame_Uniforms 扩至
  368B（tune3），三后端同数学（GL GLSL / Vulkan SPIR-V 重生成 /
  D3D11 HLSL），D3D cbuffer ByteWidth 同步 368。

### Blob RR3 柔影
- 中心 alpha 0.92→0.68（灰影非深黑硬块）、外层 0.22→0.38
  且边缘大范围渐隐（smoothstep 起点前移、终点外扩），
  quad 扩散余量 +0.4→+1.6m，太阳偏移系数 0.04→0.10
  （略侧偏、不拉长）。
- **强度随太阳仰角联动**：正午偏深偏实（strength×~1.15、
  softness 有效值~0.65），黄昏柔灰（×~0.76、softness 1），
  阴天固定柔灰（×0.55、softness 1）。不一刀切。
- cfg 参数 `blob_softness=1.0`（0 = 旧硬影）热调，
  经 tune2.w 下发三后端。

## 验收（1920×1080 高清，60 帧定格近景尾追）
- 截图：`docs/shots/paint021-hd-default.jpg`（默认）、
  `docs/shots/paint021-hd-dusk.jpg`（黄昏），均为 1920×1080。
- 采样（区域均值）：默认车顶 (161,82,113)、后甲板
  (213,87,122)；黄昏车顶 (173,60,60)、后甲板 (212,59,65)。
  车侧影区与远沥青比约 0.90（默认，柔灰扩散可见、不硬黑）。
- cfg 热改实测：运行中改 paint_flake 0.35→1.20 /
  clearcoat 1→2 / blob_softness 1→0.2，日志
  `[graphics] reload #1/#2`，进程不重启、截图正常。
- 950M 成本：flake 一次 hash + 两次 pow，仅车漆像素，
  预计 <1% 帧时间；显存零增量（uniform +16B）。

## 验证
- tools/verify.sh 全过 VERIFY OK（55 测试、黄金 hash
  `433eadd906ac353a` 不变、sweep、backend-test）。
- odin check client 零警告；windows_amd64 rhi 对象生成通过；
  SPIR-V 已重生成（gen_spirv.py）。

## 遗留
- 天空云层（阶段 A）按星定后期；路面车辙（C）、分级（D）未做。
- Vulkan/D3D11 本机 ICD/无真机未实测，同既有状态。
- flake 在远机位可能闪烁，cfg paint_flake 可调低。
