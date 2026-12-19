# 主菜单报告（alpha 1.0.0_81，待提交）

星拍板：GT 蓝强调色 + 静态背景 + 键盘手柄 + 英文 + 设置持久化。
主菜单落地 = 大更新，pre-alpha 进入 **alpha 1.0.0_81**。

## 实现（client/menu.odin）
- 页面流：主页（START DRIVING / TRACK SELECT / CAR SELECT / SETTINGS / QUIT）
  → 赛道选择（75 条，←→ 切分类过滤，右侧信息卡：名称/类别/ID/场景）
  → 车辆选择（93 台，←→ 切等级，信息卡：功率/扭矩/重量/驱动/档位，
  参数按选中车解析缓存）→ 设置页。
- 设置 10 项映射已有开关：后端/分辨率/全屏/阴影/MSAA/各向异性/
  时段/天气/反射/太阳辉光。反射·辉光·时段·天气即时重烘 env；
  阴影档重载 session；后端/MSAA/各向异性重建渲染器（失败恢复旧后端）；
  分辨率/全屏即时窗口调整。
- 持久化 settings.cfg（key=value，已 gitignore）：启动时文件先于
  CLI 解析，显式开关覆盖文件；菜单改设置与开始驾驶时保存
  （含选中的赛道/车辆）。
- 交互：键盘 ↑↓←→/PgUp/PgDn/Home/End/Tab/Enter/Esc；手柄方向键+
  A/B 边沿触发、左摇杆上下带冷却。驾驶中 Esc/M 回主页（不再直接退出）。
- 视觉：深蓝静态面板 + GT 蓝高亮条/页眉线，英文描边字体，
  选中位置指示 x/75、x/93。
- 分配（清理 P2-1）：菜单标签 init 时构建一次；顶点/索引缓冲保留
  容量；GPU mesh 仅 dirty（翻页/移动/改设置）时重建；HUD 缓冲
  改容量复用，无每帧堆分配。
- 验证注入：--menu-page home|tracks|cars|settings 直达页面；
  --menu-script down,enter,... 每 5 帧注入一键（无头全流程验证）。

## 验收
- 四页 1920x1080 截图：docs/shots/menu-alpha-{home,tracks,cars,settings}.jpg
- 键盘脚本全流程：主页→赛道页选下一条→回主页→设置页改分辨率/MSAA
  （settings.cfg 落盘核对）→回主页→START 真加载 karwada 开跑。
- tools/verify.sh 全过 VERIFY OK（55 测试、黄金 hash
  433eadd906ac353a 不变、sweep、backend-test）；odin check 零警告。
- 950M 成本：菜单静态 mesh，帧成本可忽略。

## 遗留
- 鼠标不支持（星选键盘手柄）；中文菜单后议（字体图集）。
- 赛道信息卡无长度（catalog 未存，加载后才有 total_length）。
- Vulkan/D3D11 菜单真机未验（本机 ICD 异常，GL 验收；菜单走同一
  unlit 管线，理论三后端一致）。
