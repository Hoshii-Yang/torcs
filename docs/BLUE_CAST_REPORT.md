# 车身反光太蓝修复报告（alpha2.0.0_113）

星反馈：最近几版车身反光太蓝。Skill：shader_craft / gt6_graphics / gamedev game-visuals，先采样再调参。

## 根因
烘焙 env 天空蓝几乎未染色就叠到车漆（tint 系数仅 0.20），车衣 coat 壳层完全无染色，IBL 环境光又带天顶蓝——红漆 + 蓝 env = 紫蓝 sheen。

## 改动（三后端同步，SPIR-V 重生成）
- 新参数 `env_neutral`（graphics.cfg 热重载，默认 0.75，tune5.z）：车漆/车衣 env 采样向亮度去饱和中性化，玻璃保留自然天空色；车身 IBL 环境光同乘 0.7 中性化。
- 车漆 env 染色系数 0.20 → 0.50（反射带车漆色，GT4 式）。
- 天空反射权重 refl_car_weight 0.75 → 0.62，车衣 coat_strength 0.45 → 0.35。

## 同机位采样（Jarama / Cavallo 360 尾追，1280x720）
| 点 | 改前 RGB (B-G) | 改后 RGB (B-G) |
|---|---|---|
| 车顶 | (118,53,73) +20 | (118,49,58) +9 |
| 左翼子板 | (160,55,76) +21 | (161,52,63) +11 |
| 右翼子板 | (150,55,76) +21 | (151,51,63) +12 |
| 车尾 | (108,28,31) +3 | (108,25,29) +4 |
| 天空/路面 | 不变 | 不变 |

截图 docs/shots/blue-cast-before.jpg / blue-cast-after.jpg（after 为 env_neutral=0.8 档，默认 0.75 接近）。
注：本机 settings.cfg 残留 reflections=0 会关掉反射，采样时临时移开；干净安装不受影响。
