# 触控输入层 + render-scale（alpha 1.0.3 候选）

桌面可验收、手机共用同一套代码。未 commit/push，父代理统一提交。

## 做了什么

### 1. 触控状态机 `client/touch.odin`（新）
- 纯状态机（无 SDL 类型，可单测）：最多 10 指，按 fingerID 跟踪；
  `touch_down/motion/up` + `touch_control() -> sim.Control`。
- 布局归一化坐标（x 右、y 下 = SDL finger 坐标），`touch_scale`
  以屏幕边缘为锚缩放按钮：
  - 左下：转向 **左右大按钮**（选按钮不选滑杆：双拇指同时按油门时
    可预测、无需校准/死区；二值目标经斜坡平滑，attack 3.5/s、
    回正 5/s，不像键盘点按。滑杆可后加、输出接口不变）
  - 右下：BRAKE（左）/ GAS（右、更高）大按钮
  - 右中：GEAR − / GEAR +（按下边沿触发，滑上去不重触发）
  - 右上：暂停/菜单 `II`（在仪表盘计时面板左侧，避免遮挡；
    第一次点=暂停，暂停中再点=开菜单）
- 手指滑动跟随保持按钮（GAS↔BRAKE、左↔右不用抬指）；滑出释放。
- 合并规则 `merge_touch_control`：油门/刹车/手刹取键盘/手柄与触控
  的最大值；转向取绝对值大的一方（触控斜坡 vs 摇杆/键盘），
  松开一方干净交接。
- 桌面鼠标模拟触控：左键 = finger id −1，走同一状态机
  （`MOUSE_BUTTON_DOWN/UP/MOTION`，点坐标除以窗口点尺寸归一化）；
  手机走 SDL `FINGER_DOWN/UP/MOTION/CANCELED`（归一化坐标直用）。
  换挡/暂停动作与键盘 E/Q/P/ESC 同路径（物理线程 request 或
  `sess.gear` clamp）。

### 2. 菜单触摸（同文件 `menu_touch_tap/hover`）
命中区与 `menu.odin` 的 `menu_build` NDC 布局逐项对齐，复用
`menu_handle_key` 执行动作，键盘/手柄/触摸不漂移：
- 主页：点 START/TRACK/CAR/SETTINGS/QUIT 直接激活；鼠标悬停高亮。
- 列表（赛道/车）：点行选中，再点已选行确认回主页；点分类标签
  `< CAT >` 循环分类（左 1/3 为 −1）；点右侧信息卡上/下半翻页。
- 设置：点行选中，再点右半 +1 / 左半 −1。
- 子页底部栏 = 返回。菜单点按/悬停不依赖 `touch_ui` 开关
  （桌面鼠标点菜单是常规预期）；驾驶按钮才受开关控制。

### 3. 触控 UI 绘制 + 参数外置
半透明面板（复用 dashboard 的 `FLAG_UI`）+ 笔画字标签 + 按下高亮
（GAS 绿 / BRAKE 红 / 转向蓝）+ 边框。`graphics.cfg` 新键
（仿 dashboard 接入 `graphics_params`，热重载）：
`touch_ui=0/1`（桌面默认 0，手机置 1）、`touch_scale=1.0`、
`touch_alpha=0.35`、`render_scale=1.0`。
CLI：`--touch-ui on|off --touch-scale --touch-alpha --render-scale`，
优先级仍为 代码默认 < graphics.cfg < CLI。
附带改动：graphics.cfg 现在启动时总是加载一次（否则
touch_ui/render_scale 不带 `--dev` 不生效），mtime 实时轮询仍只在
`--hot-reload/--dev` 下。
验收注入 CLI：`--touch-hold gas,left`（虚拟手指按住）、
`--touch-tap x,y`、`--touch-hover x,y`（归一化坐标，第 5 帧注入）。

### 4. render-scale（3D 低分辨率、UI 原生）
- `graphics.cfg render_scale`（0.5–1.0，clamp）+ CLI
  `--render-scale 0.5..1`。
- RHI 新可选接口 `set_render_scale` + `begin_ui_pass`
  （`rhi/rhi.odin`，nil = 不支持、客户端警告一次）。
- **GL 已实现**（`rhi/gl46.odin`）：`begin_main_pass` 把 3D 渲染进
  缩放的离屏 RT（RGBA8 + DEPTH24，尺寸变化时重建、FBO 不完整自动
  回退直渲）；`begin_ui_pass` 用全屏四边形线性放大合成到原生
  framebuffer（不用 raw blit，兼容 MSAA 默认帧缓冲）；其后
  dashboard/触控 UI/菜单全部原生分辨率。阴影 pass 不受影响。
- **Vulkan/D3D11 未实现**（接口留空、运行时警告并原生渲染）：
  Vulkan 需要 LOAD 型第二 render pass + blit + MSAA resolve 交互，
  且本机 Vulkan ICD 损坏无法验证（backend-test 实际是 GL→GL 回退），
  不写未经验证的后端代码。手机若走 Vulkan 需补这一迭代；
  若手机走 GL（GLES 适配另议）则直接可用。

### 5. 测试
`client/touch_test.odin` 新增 6 个测试（布局命中/多指/滑动/边沿
按钮/合并规则/参数解析/菜单命中），`build.sh test` 新增 client
包（带 SDL3 linker flags，同 build_client）。

## 验证
- `./build.sh test` 全过（含 client 7 测试）。
- 黄金 hash `433eadd906ac353a` 不变（verify 内 PASS）。
- `tools/verify.sh` **VERIFY OK**（release 构建/单测/黄金/sweep/
  sweep-scenes/backend-test 全 PASS；backend-test 中 Vulkan 不可用
  回退 GL，实际只验 GL 路径——与改动前一致）。
- 截图 1920×1080（xvfb，autopilot 同机位 150 帧）：
  - `docs/shots/touch-drive.jpg`：触控 UI 行驶中，GAS+左转按住高亮
  - `docs/shots/touch-menu.jpg`：菜单悬停高亮 TRACK SELECT
  - `docs/shots/touch-render-scale-05.jpg` / `-10.jpg`：0.5 vs 1.0
    对比。像素证据：画面中心 3D 区水平梯度均值 2.99→1.31
    （变糊约一半），仪表盘 UI 区梯度 2.61→2.61（原生不变）；
    日志 `[rhi/gl] render-scale RT 960x540 (scale 0.50 of 1920x1080)`；
    llvmpipe 平均帧时 250→121 ms（软件渲染，仅作方向参考）。

## 内容精选包方案（手机子集，未实现）
全量 data 约 5.1 GB（赛道 3.0 + 车 2.1），手机首包目标 ≤150 MB
下载、≤300 MB 落盘：
- **首包赛道（8 条）**：jarama（默认）、corkscrew（招牌）、
  spring、e-track-4、e-track-5（椭圆）、mixed-1（泥地）、
  brno、pinabashi。原始合计约 153 MB，其中 jarama 44.8 +
  corkscrew 57.3 占大头且以 PNG 纹理为主（27.5/24.8 MB）。
- **首包车辆（8 台）**：sc-cavallo-360（默认）、trb1-cavallo-360rb、
  trb1-boxer-trbrs、ls2-vortex-gt、36gp-silber-w25b、fun-racer、
  mp10-tuxkart、srw-kanagawa-gtr。原始合计约 52 MB。
- **瘦身规则**（打包脚本做，不改源数据）：删 `*.xcf`、`*-src.ac`、
  `*-preview.jpg`、`.bz2` 源包（corkscrew 有 17.8 MB）；纹理降采样
  到 ≤1024（赛道）/≤512（车）并转 WebP/ASTC 待定。估算：首包
  原始约 205 MB → 删源文件约 178 MB → 纹理降采样后约
  **70–100 MB**（纹理约占 60%，降一档约省 3/4）。
- **按需下载设计**：沿用官方 `assets.json` 索引格式（已有
  `data/assets.json` + sha256/体积/许可证字段）；菜单列表显示
  全部目录、未下载项标体积，点选触发下载（zip → sha256 校验 →
  解压到内容根，防 zip-slip，复用 `tools/fetch_content.py` 逻辑
  移植）；下载中可取消、断点续传靠 HTTP Range；已下载内容与
  首包同布局，`content.scan` 无需改。许可证随包保留 NOTICE。

## 遗留
- Vulkan/D3D11 render-scale 未做（原因见上）。
- 触控按钮与 dashboard 底部面板重叠（半透明叠加可读但拥挤）；
  手机建议 `dashboard_scale` 调小或关 dashboard，前端定。
- 暂停后经菜单 START 恢复会重载赛程（既有菜单语义，非本轮引入）。
- 转向滑杆/陀螺仪、按钮布局自定义（拖拽编辑）未做，接口已留。
- 真机触控未验（桌面鼠标 + 脚本注入 + 单测覆盖状态机；
  SDL finger 事件路径与鼠标共用同一入口）。

## 改动文件
新：`client/touch.odin`、`client/touch_test.odin`、
`docs/TOUCH_REPORT.md`、`docs/shots/touch-*.jpg`（4 张）。
改：`client/main.odin`（事件循环/注入/合并）、`client/cli.odin`、
`client/render_frame.odin`、`client/graphics_params.odin`、
`client/lighting.odin`、`rhi/rhi.odin`、`rhi/gl46.odin`、
`graphics.cfg`、`build.sh`（test 加 client）。
未动 `android/`（并行线）。未 commit/push。
