# 多车验收与修复（pre-alpha 0.2.3_80，待提交）

条件：Jarama、1920x1080、近景尾追默认、晴空、常驻验收进程每台定格 60 帧。
方案：~/workspace/projects/torcs-odin-notes/MULTICAR_FIX_PLAN.md 四步全做，
另加星指出 Boxer 蓝漆误判玻璃。

## 修复
1. **玻璃判据**：真玻璃青绿 g>=b，蓝漆 b>>g。加 `g >= b-0.03`：
   Boxer 贴图玻璃占比 77.7%→8.8%，其余三台不变（8.19/0.73/0.42%）。
   玻璃 env 反射降档（glass_factor*0.55，不再吃车漆 0.9 reflectivity），
   LS2 后窗不再实蓝。
2. **尾灯门控**：36GP/67GP 类别关精灵，尺寸随车宽/车高
   （0.30×宽/0.30×高），强度 cfg `taillight_glow`；shader 红 texel
   启发式收紧（r>0.45,g<0.12,b<0.18，加光 1.35→0.9）。
3. **Blob 比例制**：quad 车长×1.35/车宽×1.55（cfg blob_margin_x/y），
   内椭圆双轴分母都按 car/quad 比（u_mat_spec.x 传宽比）。
4. **红漆实验定案**：三档对照 A 现状后甲板 (152,55,81) /
   B env_tint=3 (149,38,54) / C 压饱和 (149,60,85)。env 反射按
   albedo 染色有效，压饱和无效。默认 `env_tint=2.5` 进 cfg
   （tune3.w，三后端同数学）。

## 四车复验采样（区域均值）
| 车 | 截图 | 车顶 | 后甲板 | 结论 |
|---|---|---|---|---|
| sc-cavallo-360 品红 | shots/cars-sc-cavallo-360.jpg | (130,84,110) | (116,49,79) | 玻璃半透明 ✓ 柔影贴车底 ✓ 粉艳缓解 |
| sc-boxer-96 深蓝 | shots/cars-sc-boxer-96.jpg | (39,72,112) | (36,66,123) | **蓝漆不透明 ✓** 后窗透内饰 ✓ 尾灯光晕随车宽 |
| 36gp-silber-w25b 银 | shots/cars-36gp-silber-w25b.jpg | (82,91,103) | (79,85,98) | **红斑消失 ✓** 影子贴合窄车身 ✓ |
| ls2-cavallo-360r 红 | shots/cars-ls2-cavallo-360r.jpg | (147,90,110) | (150,42,61) | 红更纯 ✓ 后窗深蓝玻璃（后置发动机盖在后，无内饰可透）|

验证：verify.sh 全过（55 测试、黄金 hash 433eadd906ac353a 不变、
sweep、backend-test）；windows_amd64 rhi 对象生成通过；SPIR-V 重生成；
odin check client 零警告。未 commit/push，待星发话。

## 0.2.3_81 LS2 无影 / 36GP 无轮修复

- **36GP 无轮根因**：44 台车车身模型不含轮子，轮子是独立
  wheel0.acc/wheelr0.acc，我们从未加载。现加载前/后轮模型，
  按 sim 轮状态定位/转向/转动，单位模型缩放为直径×胎宽，
  右侧翻转轮毂朝外。36GP 四轮可见。
- **LS2 无影根因**：Blob 内椭圆缩放 1.25 把影子缩进车底，
  可见边缘 alpha 近零，宽车身全遮。改 0.72 + 外层 alpha
  0.38→0.44（三后端同步，SPIR-V 重生成），柔影边缘可见、
  仍贴车底不拉长。
- 四车 1920×1080 同机位复验截图已覆盖 cars-*.jpg；
  verify.sh VERIFY OK（55 测试、黄金 hash 不变）。
