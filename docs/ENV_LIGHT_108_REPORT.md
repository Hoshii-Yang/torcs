# alpha 1.0.8 环境反射与光照报告

星诊断：周围环境没有反射、没有光。车漆有烘焙 env 反射，赛道环境缺乏环境光与反射。

## 实现（三后端同步，Frame_Uniforms 368->384B 新增 tune4）
- 场景 IBL 漫反射环境光：解析式半球（天顶/地平线/地面暖反弹，按法线 z 分区），所有 lit 材质，阴影区 amb_occ 遮挡保阴影深。初版 env 纹理采样软件渲染帧时 +10%，改解析式零采样后无回归。
- 路面天空反射：沥青 reflectivity 下限 0.22*road_reflection，fresnel mix 0.65，掠射天空 sheen。
- 护栏金属：reflectivity 下限 0.45 + fresnel 高光；场景 specular 全局 scale（建筑/看台受益）。
- 参数 graphics.cfg 热重载：env_ibl=0.55 / road_reflection=1.0 / scene_specular=1.0。

## 采样（1920x1080 Jarama/sc-cavallo-360 同机位 300 帧定格，9x9 均值）
| 点 | 前 | 后 |
|---|---|---|
| 天空 | (107,153,201) | (107,153,201) |
| 路面远 | (117,118,120) | (126,132,149) |
| 路面近 | (115,114,114) | (121,124,139) |
| 草地右 | (103,113,43) | (106,119,54) |
| 车顶 | (82,48,68) | (83,51,77) |
| 车底影 | (49,49,51) | (52,54,64) |

路面蓝调天空反射可见，环境整体提亮，阴影未被冲淡。

## 性能（软件渲染相对值，180 帧 x2 交替）
关（env_ibl/road_reflection/scene_specular=0）：205.4 / 200.4 ms；开：194.1 / 198.4 ms。噪声内无回归；950M 预估 <1%（解析式 IBL 零采样，路面反射复用已有 env 采样）。

## 截图
- 前后对比：shots/env-108-before.jpg / env-108-after.jpg
- README 首图：shots/hero-ls2-dusk.jpg（LS2 Cavallo 360-R，Jarama 黄昏，156 km/h）

## 验证
tools/verify.sh VERIFY OK，黄金 hash 433eadd906ac353a 不变。Vulkan SPIR-V 已重生成（glslang），本机 ICD 坏未同机位像素对比；D3D11 HLSL 同步未真机验证。
