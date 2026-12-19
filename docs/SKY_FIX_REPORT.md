# 天空盒偏灰修复报告（Phase 16）

用户反馈反射截图「天空盒有点灰了」，目标 GT4 水平：天空更蓝、更通透。

## 根因（实测采样）

1. **全景图本身淡**：Jarama `background-sky.png` 天顶行均值约
   (0.52,0.66,0.85)、地平线行约 (0.79,0.83,0.79)；驾驶视角看到的
   多是近地平线的云雾近白区域，饱和度单靠拉伸救不回来。
2. **雾色是 XML 灰色**：Jarama background color (0.5,0.5,0.55)，
   远景距离雾往灰里融，与天空衔接发灰；无全景赛道的渐变天空
   天顶/地平线也由此灰色推导（Brno 背景甚至偏绿 (0.48,0.72,0.52)）。
3. **ACES + 曝光 0.95 + 色温 0.15** 再去饱和并把淡色抬回近白。

## 修复

- 新增 `--sky-saturation <值>`，默认 **2.0**（1 = 原始色）。
  经 `Frame_Uniforms.env.z` 传三后端（原 unused 槽位）。
- **全景天空**（sky shader 三后端同数学）：绕 luma 饱和 +
  蓝推（R×0.68/G×0.88/B×1.28，k=clamp(sat-1,0,1)）+ 亮度压
  0.78，抵消 ACES 抬白。初版只饱和 1.45 几乎无变化，实测后
  加强到此参数。
- **渐变天空/雾色**（CPU `lighting_apply_track`）：无预设时背景色
  向晴空蓝 (0.62,0.74,0.88) 混 0.65 后饱和（封顶 1.45 防过青），
  雾色 = 地平线色衔接；时段预设（黄昏/清晨）只饱和不蓝推，
  保暖色。渐变色 CPU 预校准，shader 不重复处理。
- **环境反射图同步**：env 烘焙全景采样走同一 `sky_pano_calibrate`
  （CPU 镜像 shader 公式），车漆映色与可见天空一致；渐变源已是
  校准色。
- SPIR-V 已用 glslang 重新生成；D3D11 HLSL 同步。

## 截图（Jarama autopilot 300 帧同机位，GL）

- `docs/shots/sky-jarama-default.jpg`：天空像素 (480,40) 由修复前
  约 (188,194,200) 灰蓝 → (135,168,201) 通透蓝。
- `docs/shots/sky-jarama-dusk.jpg`：黄昏暖橙更浓，地平线
  (178,136,116)。
- `docs/shots/sky-dijon-gradient.jpg`：无全景渐变天空赛道，
  (108,162,200) 清蓝。
- `docs/shots/sky-jarama-nograde.jpg`：`--tonemap off
  --sky-saturation 1` 原始对比，近白 (206,221,238)。

## 验证

- 55 单元测试全绿；黄金 hash `433eadd906ac353a` 不变（物理未动）。
- release 构建通过；windows_amd64 rhi 对象生成通过。
- Vulkan：本机无 SwiftShader ICD（vkprobe 报
  ERROR_INCOMPATIBLE_DRIVER，既有环境问题），窗口/离屏截图本轮
  无法完成；SPIR-V 已重新生成且 shader 与 GL 同公式，待 ICD
  恢复或真机补双后端像素对比。
- 代码全部自己写。
