# GT4 写实暗淡反光/阴影报告（alpha2.0.0_112，2026-12-20）

Skill：gamedev game-visuals/shader-programming + gt6_graphics + shader_craft，先读后改；先采样再调参。

## 改动
- 全部反光降：reflections 0.7→0.45、refl_car_weight 1.10→0.75、fresnel_mix 0.44→0.30、coat 1→0.45、clearcoat 1→0.55、env_tint 2.5→1.0、paint_flake 0.35→0.18、glass 0.55→0.40。
- 路面哑光：road_reflection 1→0.35，掠射 sheen 0.22+0.78f→0.05+0.55f，沥青高光 0.22→0.08；雾天湿反光 1.6→0.9。
- 场景物品统一低反光：材质 reflectivity 上限 0.5→0.25、护栏地板 0.45→0.18（scene_reflection 新参数 0.5 缩放）、scene_specular 1→0.45、env_ibl 0.55→0.35。
- 光写实暗淡：exposure 0.95→0.88、sun_strength 1.35→1.12、temperature 0.15→0.05、bloom 0.55→0.30、grade 饱和 1.12 增益→saturation 参数 0.92、sky_saturation 2.0→1.7。
- 阴影贴地：blob_alpha 0.55→0.72、ao_strength 1→1.15（0.85 曾太黑、0.55 飘，取中间）。
- 尾追视角：6.2/2.3/7 → camera_back/height/ahead = 6.8/2.55/8.5（cfg 可调），车下中部、路面纵深更多。
- 可改动数值：全部进 graphics.cfg 热重载（新增 scene_reflection/saturation/camera_*）；设置页新增 5 行滑杆 REFLECTION/ROAD REFL/SHADOW/EXPOSURE/SATURATION（左右 5% 步进、条+百分比、settings.cfg 持久化且 beat graphics.cfg）。
- 三后端同步：Frame_Uniforms 追加 tune5（416B），GL/VK/HLSL 同数学，SPIR-V 已重生成。

## 采样验收（Jarama Cavallo 360 同机位 240 帧）
| 点 | 改前 | 改后 |
|---|---|---|
| 路面远 B-R | 22 (129,135,151) | 7 (106,107,114) |
| 车顶 | 粉 (113,64,97) | 深红 (93,47,57) |
| 草地 | (107,118,47) | (94,103,44) |
| 天空蓝 B-R | 83 | 58 |
| 全图均值 | (106,115,121) | (100,106,107) |

截图：docs/shots/gt4-muted-before.jpg / gt4-muted-after.jpg / gt4-settings-sliders.jpg。
verify VERIFY OK（build/tests/golden 433eadd906ac353a/sweep/backend-test 全 PASS）。
遗留：Vulkan/D3D11 真机未验（SPIR-V 编译过、HLSL 未编译验证）；设置页 REFLECTION 滑杆在本机旧 settings.cfg 下显示 0%（旧值持久化，干净安装默认 45%）。
