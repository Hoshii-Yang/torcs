# 触控 UI 与仪表盘冲突修复 + 设置开关（alpha 1.0.4）

## 冲突修复
- 触控激活时仪表盘主面板（转速/档位/速度）缩小到 0.8 倍并移到
  右中（计时面板下方、GEAR +/- 上方），不再压油门/刹车按钮。
- 左下踏板条面板隐藏（按钮本身高亮即踏板反馈），只保留一条
  紧凑 STEER 转向条在转向按钮上方。
- 菜单打开时仪表盘不绘制（此前靠菜单不透明底板遮住）。

## TOUCH UI 设置开关
- 设置页新增第 11 行 `TOUCH UI < OFF/AUTO/ON >`，左右键/点按
  循环 OFF -> AUTO -> ON，即时生效（输入与绘制每帧读模式），
  持久化到 `settings.cfg` 的 `touch_ui=off|auto|on`。
- AUTO（新默认）：桌面不显示，首次真实 SDL 手指触摸后出现
  （鼠标不触发，桌面保持干净）；手机点一下屏幕即出按钮。
- 优先级：CLI `--touch-ui on|off|auto` > settings.cfg >
  graphics.cfg `touch_ui=0|1|2` > 默认 AUTO。graphics.cfg
  已去掉 touch_ui 行（避免覆盖设置页选择），注释写明。
- 菜单点按/悬停不受开关影响（同 1.0.3）。

## 验证
- 新增单测 `test_touch_ui_mode`（三态判定/设置循环/参数解析），
  client 包 8 测试全过。
- 1920x1080 截图：`docs/shots/touch-drive-104.jpg`（触控行驶，
  按钮与仪表无重叠）、`docs/shots/settings-touch-104.jpg`
  （设置页 TOUCH UI < AUTO > 高亮行）。
- `tools/verify.sh` VERIFY OK，黄金 hash `433eadd906ac353a` 不变。
