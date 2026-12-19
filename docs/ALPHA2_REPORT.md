# Alpha v2.0.0 晨报（2026-12-20）

版本 alpha2.0.0_94（N=git提交次数），verify VERIFY OK，黄金hash 433eadd906ac353a不变，sweep 75/93全过。

## 成果
- Phase1+2 光照：方向光打进来（车身受光背光差70→83）、AO双层接触影（车底30.7）、车窗fresnel半透明0.44-0.74、车衣clearcoat反射、环境层次、赛道立体。cfg: sun_strength/ambient_floor/ao_strength/coat_strength热重载，三后端同步。
- Phase3 场景：白天/黄昏/黑夜×晴阴雾，选赛道页开关+CLI+settings持久化。黑夜尾灯增强，车灯锥光shader未支持（遗留）。
- Phase4 菜单：XMB/RGUI/Metro三主题，键盘鼠标触屏DualShock/XInput360，信息卡，画质/低配预设，12截图。
- Phase5 性能：低配预设720p scale0.5、动态分辨率EMA步降实测0.85→0.70、low帧时=high的0.30×（软件GL相对值，真机估算标注）。

## 截图视频
docs/shots/alpha2-*.jpg 共19张1920x1080；docs/shots/alpha2-tour.mp4 巡览视频1.3M。

## 遗留
黑夜车灯锥光/星月、触屏滑动滚动列表、--menu-theme CLI、Vulkan/D3D11真机验证、README N随提交刷新。
