# alpha 1.0.5 车底阴影修复

星看 alpha 1.0.4 触控截图问阴影呢。排查：dashboard-102 同样弱，
非触控/render-scale/dashboard 引入。根因是 0.2.1 RR3 柔化
(blob_softness=1) + 0.2.3 比例边距 (1.35/1.55) 后，shader 内椭圆
平台太窄，影子几乎全缩在车底被车身遮住，侧面/车尾边缘 alpha 近零。
采样 (1920x1080 Jarama/cavallo 同机位, 灰度): 无影 under98/left85/
right76; 旧默认 under46/left75/right71。

修复: shader 内椭圆 smoothstep 平台加宽 (0.55/0.32->0.85/0.62 起,
1.05/1.22->1.25/1.38 止), outer alpha 0.22/0.44->0.30/0.55,
inner 0.68->0.78 (soft 端); 默认 blob_alpha 1->1.25,
blob_softness 1->0.65, margins 1.35/1.55->1.55/1.95。
GL/Vulkan(SPIR-V 重生成)/D3D11 三后端同步。

验收同机位触控截图 docs/shots/shadow-105.jpg:
under4/left31/right40, 路面 ahead106 不变, 柔影贴车底不拉长。
