# 仪表盘报告（alpha 1.0.2）

CMRT（AC Content Manager Race Telemetry）极简风仪表盘，替代旧 HUD。

## 布局
- 右下主面板：28 段彩色转速条（绿→黄→橙→红，>93% 红线全红闪烁+红边框）、大档位（黄）、大速度、RPM 数字、KM/H
- 左下：油门（绿）/刹车（红）竖条 + THR/BRK、方向转角横条（中心刻度+蓝色标记）
- 右上计时：LAP/CUR/LAST/BEST（m:ss.mmm）/DELTA（绿快红慢）+ 中心零点 delta 条（±2s 满量程）
- 左上：赛道名、车辆名、FPS（真实帧率 EMA）
- 半透明黑面板（alpha 0.6）、3×5 笔画字、参数外置

## 配置（graphics.cfg，热重载）
`dashboard = 1`（0 关，仅 PAUSED）、`dashboard_scale = 1.0`、`dashboard_alpha = 0.6`

## 实现
- 新材质 flag FLAG_UI=2048：顶点色 + alpha=u_mat_amb.x，三后端同步（GL GLSL / Vulkan SPIR-V 已重生成 / D3D11 HLSL，未真机验证）
- delta：race.Delta_Tracker 最佳圈 256 bin 参考轨迹（位置分箱记录用时），新最佳圈自动晋升参考；含单元测试
- 踏板/转角：Session.last_ctrl（物理线程快照同步）、转角按 steer_lock 归一
- 红线取 engine.revs_limiter

## 验收
1920×1080 自动驾驶行驶中截图 docs/shots/dashboard-102.jpg（149 km/h、3 挡、7775 rpm、油门全开；软件渲染 FPS 显示 2 为真实值，MSAA 关以加速软件渲染，布局与默认一致）。verify 全过，黄金 hash 不变。
