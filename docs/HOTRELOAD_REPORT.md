# 热重载报告 — pre-alpha 0.2.0_77

> 2026-12-19，方案 HOTRELOAD_PLAN.md 星审阅通过。
> 准则：前端速度第一，后端扎实第一。未 commit/push，待星说提交。

## 落地（6 小迭代）

1. **Graphics_Params + tune uniform**：反射权重/Fresnel/玻璃因子/车漆饱和/Blob 缩放·alpha·偏移从 shader/CPU 硬编码改为参数，Frame_Uniforms 扩至 352B（tune/tune2），三后端同数学，默认值与旧常数逐一相等（行为不变）。
2. **graphics.cfg 热读**：`client/graphics_params.odin`，key=value、未知键忽略、畸形保留旧值、范围钳制；优先级 默认 < cfg < CLI（CLI 显式开关用 bit_set 标记，热读不覆盖）。仓库根 `graphics.cfg` 为默认档样例。
3. **GL shader 热重载**：监听 `rhi/shaders/*_gl.*`，帧间重编链接、整 kind 原子换管线、失败保留旧 program 并打印编译日志。
4. **Vulkan shader 热重载**：监听 GLSL twins，运行时调 glslang（$GLSLANG 或 ~/workspace/tools/glslang）编 SPIR-V，`create_program_spirv` 新建 program（管线缓存按 id 新建，旧 program 走 pending destroy 延迟销毁）；无 glslang 降级日志、保留旧版。
5. **D3D11 接口对齐**：`create_program_hlsl` 运行时 D3DCompile，watcher 从 d3d11_resources.odin 提取 D3D_HLSL 字面量热编；windows_amd64 对象生成通过，无真机验证（同既有状态）。
6. **文档**：开发准则补「前端速度第一/后端扎实第一」，README 开关表补 --dev/--graphics-cfg。

统一开关 `--hot-reload` 或 `--dev`：game.so + graphics.cfg + shader 三者同开，状态行各自打印；release 默认关、零运行时成本（watcher 不 init、poll 直接返回）。

## 验证

- 热改实测（GL，240 帧 autopilot，进程不重启）：运行中改 cfg reflections 0→1.6/refl_car_weight→2.2，日志 `[graphics] reload #1`；改 client_gl.frag，`[shader] reload #1 Client (gl) ok`；再写入非法 GLSL，`reload failed, keeping previous program` 且截图正常保存。截图 docs/shots/hotreload-020.jpg。
- `tools/verify.sh` 全过：release 构建、55 测试、黄金 hash `433eadd906ac353a` 不变、sweep、backend-test（Vulkan ICD 既有异常，GL 完成并回退日志正常）。
- windows_amd64 rhi 对象生成通过；SPIR-V 已重生成（gen_spirv.py）；odin check client 零警告。

## 遗留

- Vulkan 热重载本机 ICD 无 VK_KHR_surface 无法实机验证，代码路径与 GL 同构，待真机/ICD 恢复补测。
- D3D11 热重载同既有状态：接口对齐+对象验证，未实机。
- cfg 暂不含时段/天气/阴影档位等结构性开关（仍走 CLI），需要再扩。
