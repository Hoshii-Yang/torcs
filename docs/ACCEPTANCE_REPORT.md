# 常驻验收进程报告（pre-alpha 0.2.2，待提交）

> 准则：前端速度第一，后端扎实第一。进程一直开着，小改走热重载。
> 方案：~/workspace/projects/torcs-odin-notes/RESIDENT_ACCEPTANCE_PLAN.md（星审阅通过）

## 用法
```bash
./build.sh client
tools/acceptance.sh /tmp/accept.cmd --res 1920x1080   # 常驻，崩溃自动重启
# 等 /tmp/accept.cmd.ready 出现（定格帧到达），然后写指令：
cat > /tmp/accept.cmd <<'EOF'
shot /tmp/base.ppm
set reflections=0
shot /tmp/refl0.ppm
set reflections=1.6
shot /tmp/refl16.ppm
time dusk
shot /tmp/dusk.ppm
EOF
# /tmp/accept.cmd.done 出现 = 本批完成；quit 退出
```
指令：`set key=value`（graphics.cfg 键）/ `time noon|morning|dusk|track` /
`weather clear|overcast` / `camera close|far|topdown` / `shot path.ppm` / `quit`。
`--acceptance <cmdfile> [--accept-freeze N]`（默认定格 60 帧）隐含
autopilot+hot-reload；启动前的旧指令文件不重放，改文件才触发。

## 实现
- `client/acceptance.odin`：指令文件 mtime 监听→队列→逐帧服务；
  set 走 Graphics_Params 同一解析器，time/weather 原地重烘 env
  （session 保留全景像素，不重加载、不重置车辆），camera 即时切换。
- 定格后暂停物理快照，空闲 50ms 睡眠只监听不渲染；cfg/shader
  热重载通道保持活着（改 graphics.cfg/shader 同样即时生效）。
- 定格帧不显示 PAUSED 提示（与旧流程截图逐像素一致的前提）。
- `tools/acceptance.sh`：崩溃自动重启（上限 ACCEPT_MAX_RESTARTS，
  默认 10），同参数恢复场景+定格帧，touch 指令文件重放。
- release 不受影响：验收逻辑仅 --acceptance 时启用。

## 验证（2026-12-19，Jarama/cavallo，960x540 软件渲染）
- **像素一致**：旧流程 `--autopilot --frames 60 --screenshot` 与
  常驻定格首张 `cmp` 逐字节一致。
- **批量计时**：旧流程 30s/张；常驻三档反射对照（0/0.7/1.6）
  整批 1s；五张混合批（反射三档+黄昏+远机位）约 2s。
- **崩溃恢复**：kill -9 client 后 wrapper 自动重启，恢复定格帧，
  重放截图与旧流程逐字节一致。
- 解析器单元测试 `client/acceptance_test.odin`；55 测试、黄金
  hash `433eadd906ac353a` 不变（verify.sh）。
- 遗留：指令文件轮询粒度 50ms；换赛道/车辆仍需重启进程
  （同参数恢复是确定性的前提）；Vulkan 窗口路径本机 ICD 既有
  异常，验收默认 GL。
