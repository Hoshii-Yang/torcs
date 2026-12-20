# GT4 反射砍层轮报告（alpha2.1.1_121）

目标（星 2026-12-20 定）：画质只要 GT4 或 RR3，不需要 GT6；手法用 GT4
（预烘焙环境贴图气泡 + 一成高光），观感对 RR3 尾追参考图；不要实时反射。
性能基准：8s Gen3（Redmi Turbo 3）至少 60 帧（950M 目标作废），移动 GPU
口径看热降频持续性能与动态分辨率保 60。本轮代码由 Muse 子代理自己写。

## 做了什么（删层，不是调默认值）

车漆合成从四层洗色砍回三层：底色 + 烘焙 env 一层 + 主高光一层。
三后端同步（GL `client_gl.frag` / Vulkan `client.frag` + SPIR-V glslang
重生成 / D3D11 HLSL `d3d11_resources.odin`），uniform 布局不变，
deprecated 参数（coat_strength / env_neutral / clearcoat / paint_flake）
保留 cfg 解析不报错、槽位填 0、不再生效。

| Phase | 提交 | 内容 |
|---|---|---|
| 0 | — | 基线采样（Jarama/Cavallo 360 尾追 1280×720，149 km/h 同帧五点） |
| 1 | 383150d _115 | 删 coat 车衣壳层 + env_neutral 两处去饱和 |
| 2 | 137c20a _116 | 车身不吃 IBL 洗色；车漆底色只乘 0.92 明度，不预压饱和 |
| 3 | 7be5eb4 _117 | 高光只留主 lobe（删宽 lobe/clearcoat/flake） |
| 4 | bb854dd _118 | env 烘焙地面 fog*0.18+0.02、下半球过渡 *4.0（全景+渐变） |
| 5 | eaf8de9 _119 | 路面/护栏反射下限删、沥青 sheen 删、场景去 ×2；road_reflection 默认 0 哑光（滑杆可加回）、scene_reflection 0.25 |
| 6 | 260b627 _120 | 阴影采样校准 blob_alpha 0.72→0.55 |
| 7 | _121 | RR3 低机位尾追相机（back 5.8/height 1.7/ahead 9.5，cfg 可调）、滑杆映射复核、deprecated 清理、gt6_graphics skill 停用、shader_craft 写层数账 |

## 五点采样（同机位旧相机，5×5 均值）

| 点 | 基线 _114 | 终版 | 判定 |
|---|---|---|---|
| 车顶 (640,465) | (101,43,57) sat 0.57 B-G +14 | (142,25,53) sat 0.82 B-G +28 | 饱和达标；B-G 未达 ≤+14（见下） |
| 左后翼子板 (560,540) | (94,34,49) sat 0.64 | (138,17,44) sat 0.88 | 饱和回升 |
| 车尾 (640,600) | (196,27,28) sat 0.86 | (201,15,23) sat 0.93 | — |
| 车前路面 (640,440) | (95,96,101) B-R +6 | (95,96,101) B-R +6 | ≤10 达标，哑光 |
| 车底影 (640,640) | 灰 26（死黑） | 灰 41，比值 0.43 | 35–55 达标，RR3 式柔影 |

B-G 说明（如实）：终版车顶色相 346° 与基线 346° 完全一致，没有变蓝/
变紫；B-G 变大是因为这张红漆贴图本身是绯红（B>G）且饱和从 0.57
回到 0.82。实测 reflections=0 时 B-G 仍 +22，证明蓝差来自底色贴图
而非反射层。基线 B-G +14 是靠去饱和洗色压出来的（正是糊膜）。
要 B-G ≤+14 只能再抽饱和，与"饱和回升、不要糊膜"冲突，故不追这个
数字，观感终裁归星。截图里车漆是鲜红、无灰粉膜。

## RR3 构图对照

参考图（星提供 rr3_chase_reference.jpg）：相机低贴车后上方、车占宽约
两成、地平线中部、路面占下半幅、车影贴地柔和、路面哑光只有轮胎痕。
本轮相机 6.8/2.55/8.5 → 5.8/1.7/9.5 后：车占宽约 21%、地平线约 42%
高、路面占下半幅，接近参考构图（docs/shots/gt4-phase7-day.jpg）。
差距如实：RR3 的路面轮胎痕/排水沟、两侧树林密度、静态暗区是美术
管线差距（RR3 拆解 §5/§6），本轮没解决、不许用加 shader 层冒充，
列为后续美术轮。HUD 仍比 RR3 复杂，未在本轮动。

## 验证

- 每 Phase：同机位截图采样 + `tools/verify.sh` 全绿（build/单测/
  黄金 hash 433eadd906ac353a 不变/sweep 75 赛道 93 车/backend-test）。
- 帧时（本机软件渲染，只作回归对比不外推真机）：基线 avg 265 ms →
  终版白天 250 ms，无回归；draws 53、场景 tris 6438 不变。砍层是减法，
  移动 GPU 上只会更省；8s Gen3 60 帧须真机实测（见遗留）。
- Android：`android/build_game_apk.sh` 构建成功（62 MB，v3 签名验证
  通过，sha256 3993436f…），产物在 notes 目录，未动 Release 资产。
  待星用 Turbo 3 实测：能否打开、触控、持续帧率/发热、动态分辨率
  保 60、Vulkan 画面与 GL 是否一致。
- 巡览视频未录（本机无录制管线，定格验收只有截图），如实标注。
- 反射滑动：env 采样坐标随视角变化的机制未改（气泡骨架保留），
  无接缝靠纹理 repeat；未录变道短片验证，列遗留。

## Skill 实际调用

plan_craft、shader_craft（五铁律+层数账）、odin_craft、gamedev
game-visuals / shader-programming（fresnel）/ performance-optimization
（帧时预算口径）/ camera-systems（尾追构图）。gt6_graphics 已按星
指示停用（车衣壳层是糊膜来源），不再作目标校准。

## 遗留与提醒

- 本机 settings.cfg 残留 reflections=0、shadows=0、blob_alpha=0 等
  旧值，会覆盖新默认（采样时临时移开、已恢复原样未改）。星本地请删
  掉这些行或在设置页把滑杆拉回，否则看不到本轮效果。
- Vulkan/D3D11 真机未验（SPIR-V 编译通过、backend-test 过；HLSL
  本机无法编译）。本机 SwiftShader ICD 既有异常未在本轮复现新问题。
- Release 下载包仍是旧版，未重打（不在本轮范围）。
- 后续收益排序（RR3 拆解 §6）：赛道美术（路面细节/树木密度/静态
  暗区）> 天空雾远景层次 > 分档预设真机帧时验收。
