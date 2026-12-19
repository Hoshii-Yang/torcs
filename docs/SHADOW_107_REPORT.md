# alpha 1.0.7 阴影再回调

星说 alpha 1.0.6 阴影还是太强（blob_alpha 0.85，车底灰度 26）。
默认 blob_alpha 0.85 -> 0.55（client/lighting.odin 默认 +
graphics.cfg，cfg 可调），即 1.0.6 试档表里车底灰度 50 的一档。
1.0.5 的平台加宽/margins/softness 保留，三后端共用同一参数
无需改 shader。

验收（1920x1080 Jarama/sc-cavallo-360 同机位，定格 300 帧，
9x9 均值灰度，under=(960,1000) left=(760,1000)
right=(1160,1000) ahead=(960,560)）：

under50 / left63 / right66 / ahead119，与 1.0.6 试档 0.55
（50/63/65/118）一致。截图 docs/shots/shadow-107.jpg。
tools/verify.sh VERIFY OK，黄金 hash 433eadd906ac353a 不变。
