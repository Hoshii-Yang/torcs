# 清理报告（pre-alpha 0.1.2_75，待提交）

> 2026-12-19 执行 CLEANUP_PLAN.md（星审阅通过）。与画面轮 0.1.1_74 并行，
> 避开 client/ 渲染、shader、docs/shots、FRONTEND 报告；未 commit/push，等星说提交。

## 完成

### 迭代 1：P1 泄漏（部分）
- `assets/align.odin` cell_verts 内层 dynamic 数组改 temp_allocator，与 map 同生命周期，每 session 加载不再漏。
- 跳过：load_texture 所有权、find_engine_wav（client/session.odin，画面轮范围）。

### 迭代 2：后端 shutdown 补漏（部分）
- `rhi/vulkan.odin` vk_free_state 补 delete swap_msaa 三数组。
- `rhi/d3d11.odin` d3d_shutdown_state 补 release 纹理 dsv。
- `assets/acc.odin` refs 改 clear 复用，不再每 SURF 新分配。
- `content/content.odin` 行尾空白清除。
- 跳过：hotreload/cli/session 三项（client/ 范围）。

### 迭代 3：死字段（部分）
- `assets/scene.odin` 删 Scene_Batch.mat_rgb（只写不读）。
- `track/types.odin` Surface.roughness/bump_size 保留并注释数据完整性。
- 跳过：Vk/D3D is_shadow（写处在画面轮改动的 d3d11_resources.odin）、Buffer.count（rhi.odin 画面轮改动中）。

### 迭代 4：track/params 同包拆分（纯搬移）
- track.odin 806 行 → types.odin 163 / load.odin 355 / query.odin 294。
- params.odin 797 行 → params.odin 326（接口）/ parse.odin 373 / text.odin 108。
- 零接口变化，调用方不动。

## 跳过待后续
- 迭代 5 session_load temp 自回收、迭代 6 main App_State 打包、迭代 7 文档同步：与画面轮文件重叠，待画面轮提交后或并入主菜单轮。
- 迭代 1/2/3 中 client/ 与画面文件相关项（见上）。

## 验证
- 55 测试全绿（game3+params6+track6+vehicle2+sim28+race1+assets8+content1）。
- 黄金 hash `433eadd906ac353a` 不变。
- track/params/assets/rhi/content check 零警告；windows_amd64 rhi 对象生成通过。
