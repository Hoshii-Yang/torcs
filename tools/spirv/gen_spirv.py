#!/usr/bin/env python3
"""Compile the Vulkan backend's SPIR-V shaders with glslang.

Phase 8 hand-assembled SPIR-V because the dev machine had no GLSL
compiler; Phase 9 installed official glslang 16.7.0 at
~/workspace/tools/glslang (override with $GLSLANG). Sources are the
Vulkan twins in rhi/shaders/ (client/sky/shadow .vert/.frag); output
patches the vk_spirv_* arrays in rhi/vulkan_spirv.odin.

Push-constant layout (all programs, 128 bytes):
    offset   0: mat4 u_mvp
    offset  64: vec4 u_model_pos_yaw
    offset  80: vec4 u_mat_amb        (w = shininess)
    offset  96: vec4 u_mat_emis_flags (w = packed flags float)
    offset 112: vec4 u_mat_spec
Frame UBO at set 1 binding 0, shadow sampler set 1 binding 1,
diffuse texture set 0 binding 0.
"""
import os
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GLSLANG = os.environ.get(
    "GLSLANG", str(Path.home() / "workspace/tools/glslang/bin/glslang"))

SHADERS = [
    ("vk_spirv_vs", "client.vert"),
    ("vk_spirv_fs", "client.frag"),
    ("vk_spirv_sky_vs", "sky.vert"),
    ("vk_spirv_sky_fs", "sky.frag"),
    ("vk_spirv_shadow_vs", "shadow.vert"),
    ("vk_spirv_shadow_fs", "shadow.frag"),
    ("vk_spirv_env_convert_vs", "env_convert.vert"),
    ("vk_spirv_env_convert_fs", "env_convert.frag"),
]

HEADER = """// Embedded SPIR-V for the Vulkan backend, compiled from the GLSL
// sources in rhi/shaders/ (client/sky/shadow .vert/.frag) with
// glslang 16.7.0. Regenerate: python3 tools/spirv/gen_spirv.py
// (needs glslang; see that script). Do not edit the arrays by hand.
//
// Push constants (128B): mat4 u_mvp, vec4 u_model_pos_yaw,
// vec4 u_mat_amb (w=shininess), vec4 u_mat_emis_flags (w=packed
// flags: bit0 use_tex, bit1 alpha_test, bit2 lit), vec4 u_mat_spec.
// Frame UBO set 1 binding 0, shadow sampler set 1 binding 1,
// diffuse texture set 0 binding 0. Clip y negated and z remapped
// GL [-1,1] -> Vulkan [0,1] in the vertex shaders.
package rhi

"""


def compile_shader(src: Path) -> list[int]:
    with tempfile.NamedTemporaryFile(suffix=".spv") as tmp:
        subprocess.run(
            [GLSLANG, "-V", "--target-env", "vulkan1.0", str(src),
             "-o", tmp.name],
            check=True, capture_output=True, text=True)
        data = Path(tmp.name).read_bytes()
    assert len(data) % 4 == 0
    return list(struct.unpack("<%dI" % (len(data) // 4), data))


def format_array(name: str, words: list[int]) -> str:
    lines = [f"{name} := [?]u32{{"]
    for i in range(0, len(words), 6):
        chunk = ", ".join(f"0x{w:08x}" for w in words[i:i + 6])
        lines.append("\t" + chunk + ",")
    lines.append("}")
    return "\n".join(lines)


def main() -> None:
    if not Path(GLSLANG).exists():
        sys.exit(f"glslang not found at {GLSLANG} (set $GLSLANG)")
    out = [HEADER]
    for name, fname in SHADERS:
        words = compile_shader(ROOT / "rhi" / "shaders" / fname)
        print(f"{name}: {len(words)} words ({fname})")
        out.append(format_array(name, words))
        out.append("")
    path = ROOT / "rhi" / "vulkan_spirv.odin"
    path.write_text("\n".join(out))
    print(f"wrote {path}")


if __name__ == "__main__":
    main()
