# 待定项目修复报告（alpha 1.0.1）

1. 轮子对齐：rel_pos 被减 statGC（36GP 偏 0.17~0.46m）+ 车身原点在 GC 高度整车浮空 + 右轮自旋反向 + camber 未用。恢复原版语义、model_pos 下移 stat_gc.z、变换顺序 spin*flip、加 camber。截图 cars-36gp-silber-w25b / motorunion-typec / sc-cavallo-360。
2. 5 赛道对齐：dirt-5/garguree/dirt-1 纹理过滤漏检（分层 dirt 回退）、dirt-4 偏移差 710m（bbox 多起点种子）、garage 误报（边距对称验收）、dz IQR 守卫（仅 layer2）。sweep --scenes 75 ok 0 warn，其余 70 条零 diff。截图 align-*.jpg。
3. 占位车/缺贴图：template 车借模型+皮肤、.ac 车回退+面法线、longjour 递归贴图、donor 借图 3 条。sweep --cars 93 ok 0 warn、--scenes 0 missing。截图 fix3-*.jpg。
4. cleanup：is_shadow 死字段删、load_texture 所有权注释。App_State 拆分未做（遗留）。
5. D3D11 present：未做（遗留，需真机验证条件；现 offscreen+readback）。
6. Windows exe CI：草案 docs/ci-draft/windows-release.yml（workflow 权限+Odin nightly URL 待钉）。

验证：verify.sh VERIFY OK（含新增 sweep --scenes 步）、黄金 hash 433eadd906ac353a 不变。
遗留：ref-boxer .ac loc 变换、grade 高程（36 条赛道，单独立项）、dirt-5 路面带窄（场景数据）、App_State、D3D11 present、Windows 预编译 exe。
