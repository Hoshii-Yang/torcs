# Alpha2 Phase3+5 场景档与性能报告（main/cli 线）

范围：只改 `client/main.odin`、`client/cli.odin`、`README.md`、`docs/`。
不碰 shader/menu/lighting；接口需求见文末协调清单。

## 1. 场景档（Phase3）

值域（菜单 `_87` 已同值域，settings.cfg 持久化）：

| 轴 | 值 | 入口 |
|---|---|---|
| TIME | `track`（赛道 XML）/ `day`(=noon) / `morning` / `noon` / `dusk` / `night` | `--time`、settings.cfg `time=`、菜单 TIME 行 |
| WEATHER | `clear` / `overcast` / `fog` | `--weather`、settings.cfg `weather=`、菜单 WEATHER 行 |

优先级：代码默认 < settings.cfg < CLI。非法值保留旧值并打日志，
不再像旧 `--time` 那样照单全收。

参数表归属：

- 白天（noon）/清晨/黄昏/阴天：`lighting_apply_track`
  （lighting.odin 既有表，太阳方位/颜色、天空渐变、雾色）。
- 黑夜/雾：lighting.odin 尚无分支，由 main/cli 的
  `scene_apply_overlay`（cli.odin）在每次
  `lighting_apply_track`/`session_load` 后叠加到既有
  `Lighting` 字段并重烘 env map；acceptance `time/weather`
  变更由主循环检测后同样重应用。显式 CLI 图形参数
  （`--exposure` 等）不被 overlay 覆盖；graphics.cfg 不覆盖
  overlay 字段（启动时并入 skip 集）。

黑夜档：月光方向光（sun_color 0.06/0.08/0.14）、ambient
0.030/0.035/0.060、暗蓝天空（天顶 0.008/0.016/0.050）、
雾 240–1700m、exposure 0.90、temperature −0.35（冷）、
cloud_opacity 0.25、env_ibl 0.08、material_grade 0.35、
shadow_strength 0.35、taillight_glow 1.8。

雾档（任意时段）：雾 40–520m、height_fog 0.9、灰天
（0.62/0.66/0.68）、ambient 0.36/0.38/0.38、cloud_cover 0.85、
road_reflection 1.6（湿路面反射↑）、shadow_strength 0.45、
bloom 0.10；黑夜+雾用暗色版雾色。

**车灯：shader 不支持。** `client.frag`/`client_gl.frag` 无
headlight uniform/pass，只有尾灯辉光 sprite + 红色自发光
启发式。黑夜档已把 taillight_glow 提到 1.8；车头锥光需要
shader 线加 uniform（车位/朝向 + 路面 cone 衰减，解析式、
无新 pass，见 plan 附录J）。赛道灯/星月同理待 shader 线。

截图（同机位 jarama + cavallo、1920x1080、preset high、
autopilot 75 帧）：

- `docs/shots/alpha2-scene-day.jpg`
- `docs/shots/alpha2-scene-dusk.jpg`
- `docs/shots/alpha2-scene-night.jpg`
- `docs/shots/alpha2-scene-fog.jpg`

复现：`./build/client --track jarama --car sc-cavallo-360
--preset high --res 1920x1080 --autopilot --frames 75
--time day|dusk|night --weather clear|fog --screenshot out.ppm`

## 2. 低配预设（Phase5.1）

`--preset low|medium|high|ultra` 复用菜单
`QUALITY_PRESETS` 同一份 bundle（menu/cli 不漂移）：

| 预设 | 窗口 | render_scale | 阴影 | MSAA | aniso | 反射/bloom/AO |
|---|---|---|---|---|---|---|
| low (LOW SPEC) | 1280x720 | 0.5 | 1024 | 关 | 关 | 全关 |
| medium | 不变 | 0.85 | 1024 | 2x | 4x | 开 |
| high | 不变 | 1.0 | 1024 | 4x | 8x | 开 |
| ultra | 不变 | 1.0 | 2048 | 8x | 16x | 开 |

settings.cfg：组件字段（shadows/msaa/aniso/render_scale/
reflections/bloom/contact_ao/res）由菜单持久化，预设在下次
启动时由 `quality_preset_index` 反推；另支持手写
`preset=` / `dynamic_res=` / `dyn_target_ms=` 键（cli 读取，
菜单保存暂不保留未知键，见协调清单）。`--preset low`
默认同时开动态分辨率（`--dynamic-res off` 可关，
顺序无关：显式开关优先）。

## 3. 动态分辨率（Phase5.2）

`--dynamic-res on|off`（默认关，low 预设默认开）、
`--dyn-target-ms 8..100`（默认 auto：LOW SPEC 33.3ms，
其余 16.7ms）。

帧时 EMA（α=0.08，45 帧预热）超目标×1.15 时
render_scale 步降 0.05（下限 0.5，冷却 45 帧）；低于
目标×0.65 时步升 0.05（上限为启动 base，冷却 90 帧）。
3D 分辨率随 render_scale 缩放，UI 原生分辨率（既有
render_frame 路径）。步降/步升打日志
`[client] dynamic-res scale X (ema Y ms, target Z)`。

实测（软件 GL、medium、target 33ms）：scale
0.85→0.80→0.75→0.70 阶梯步降，冷却间隔正确。
注：low 预设 base 已是下限 0.5，动态分辨率在 low 下
只在用户手动调高 scale 后才有步降空间；一体机保底靠
720p 窗口×0.5 本身。

## 4. 帧时预算表（Phase5.3）

红线（plan §0）：一体机 12450H 单通道 30 帧 /
8s Gen3·A13 60 帧 / 950M 90+ 帧。**本机只有软件渲染
（llvmpipe），下表软件数字只作同机相对对比，不冒充
真机实测；真机列为估算，待星真机回填。**

同机相对值（llvmpipe 软件 GL、debug client、jarama、
960x540 窗口、`--bench --frames 180` 预热 60；并行子代理
同时在跑，绝对值比 Phase11 基线 inflated，只看比值）：

| 预设 | frame mean/p95 ms | phys | shadow | main | present | draws |
|---|---|---|---|---|---|---|
| high (scale 1.0, MSAA4) | 508.29 / 706.07 | 2.88 | 31.81 | 183.83 | 289.22 | 81.4 |
| low (scale 0.5, MSAA 关) | 150.96 / 281.09 | 4.18 | 17.58 | 67.54 | 3.69 | 81.4 |

low 约为 high 的 0.30x 帧时（3.4x 快），draws/tris 不变
（纯填充率+后处理收益），与 0.5 scale 的像素量 1/4
量级一致。物理段两档同量级（2.9–4.2ms，含并行负载噪声），
真机物理预算见 PERF_REPORT 的 0.25–0.41ms。

真机预算（估算，非实测）：

| 硬件 | 档 | 预算 | 依据 |
|---|---|---|---|
| GTX 950M 2GB | 1080p high | 90+ 帧（≤11.1ms） | README 既有推荐档；draws≈81、tris≈8.3k（jarama）CPU 提交轻 |
| 一体机 12450H 单通道 | 720p low + dyn | 30 帧（33.3ms） | 3D 640x360、填充 1/9 于 1080p high；dyn 目标 33.3ms 保底 |
| A13 / 8s Gen3 | 720p medium + dyn | 60 帧（16.7ms） | dyn 目标 16.7ms、scale 下限 0.5；Android 未真机验证 |

估算口径：950M 1080p high 既有推荐档（README 平台节）；
一体机核显（UHD 730 级、单通道）720p low：3D 实际
640x360、MSAA/反射/bloom/AO 关、阴影 1024——填充率约为
1080p high 的 1/9，目标 30 帧（33.3ms 预算：物理 500Hz
约 0.3–0.5ms/帧见 PERF_REPORT、CPU 提交 draws≈50–200、
其余留 GPU）。手机（A13/8s Gen3）720p medium +
动态分辨率目标 16.7ms，scale 下限 0.5 保底 60 帧；
Android 路径尚未真机验证（见 ANDROID_REPORT）。

## 5. 协调清单（给其他线）

1. lighting 线：把 `scene_apply_overlay` 的 night/fog 表
   折进 `lighting_apply_track` 后，可删 main 侧重应用 +
   多余 env 重烘（session reload 时多烘一次）。
2. shader 线：黑夜车头锥光 uniform（车位/朝向/cone
   衰减）、星月天空、赛道灯点光近似；fog 档
   `u_frontend.z` 目前只有 overcast 标志，fog 需要独立
   标志位才能做湿路面/柔影区分。
3. menu 线：settings_save 保留 `preset=`/`dynamic_res=`/
   `dyn_target_ms=` 键；设置页加 DYNAMIC RES 行（可选）。
4. acceptance：`time night` / `weather fog` 无白名单限制，
   已可通过主循环变更检测生效（overlay+重烘在下一帧
   渲染前完成，shot 同帧正确）。
