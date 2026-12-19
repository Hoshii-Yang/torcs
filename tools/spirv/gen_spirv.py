#!/usr/bin/env python3
"""Hand-assemble the Vulkan backend's SPIR-V shaders.

The dev machine has no glslangValidator/glslc, so the client's shader pair
(GLSL sources in rhi/shaders/client.vert / client.frag) is assembled here
word by word. Output patches the vk_spirv_vs / vk_spirv_fs arrays in
rhi/vulkan_spirv.odin. If glslc becomes available, regenerate from the GLSL
sources instead and delete this script:

    glslc -fshader-stage=vertex   rhi/shaders/client.vert -o vs.spv
    glslc -fshader-stage=fragment rhi/shaders/client.frag -o fs.spv

Push-constant layout (both stages, 80 bytes):
    offset  0: mat4 u_mvp
    offset 64: int  u_use_tex
    offset 68: int  u_alpha_test
"""
import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# Opcodes (SPIR-V 1.0)
Op = dict(
    Nop=0, Undef=1, Source=3, Name=5, MemberName=6, String=7, Line=8,
    Extension=10, ExtInstImport=11, ExtInst=12, MemoryModel=14,
    EntryPoint=15, ExecutionMode=16, Capability=17,
    TypeVoid=19, TypeBool=20, TypeInt=21, TypeFloat=22, TypeVector=23,
    TypeMatrix=24, TypeImage=25, TypeSampler=26, TypeSampledImage=27,
    TypeArray=28, TypeRuntimeArray=29, TypeStruct=30, TypeOpaque=31,
    TypePointer=32, TypeFunction=33,
    ConstantTrue=41, ConstantFalse=42, Constant=43, ConstantComposite=44,
    Function=54, FunctionEnd=56, FunctionCall=57,
    Variable=59, ImageTexelPointer=60, Load=61, Store=62,
    AccessChain=65, Decorate=71, MemberDecorate=72,
    VectorExtractDynamic=77, VectorInsertDynamic=78, VectorShuffle=79,
    CompositeConstruct=80, CompositeExtract=81, CompositeInsert=82,
    SampledImage=86, ImageSampleImplicitLod=87,
    FNegate=127, FMul=133, MatrixTimesVector=145,
    INotEqual=171, FOrdLessThan=184,
    Phi=245, SelectionMerge=247, Label=248, Branch=249,
    BranchConditional=250, Kill=252, Return=253,
)
# Decorations / enums
LOCATION, BINDING, BUILTIN, DESCRIPTOR_SET = 30, 33, 11, 34
BLOCK, COL_MAJOR, MATRIX_STRIDE, OFFSET = 2, 5, 7, 35
UNIFORM_CONSTANT, INPUT, UNIFORM, OUTPUT, PUSH_CONSTANT = 0, 1, 2, 3, 9
VERTEX, FRAGMENT = 0, 4
ORIGIN_UPPER_LEFT = 7
POSITION = 0


class Asm:
    def __init__(self):
        self.words = []
        self.next_id = 1

    def id(self):
        i = self.next_id
        self.next_id += 1
        return i

    def emit(self, op, *operands):
        self.words.append((len(operands) + 1) << 16 | Op[op])
        self.words.extend(operands)

    def string_words(self, s):
        b = s.encode() + b"\0"
        b += b"\0" * (-len(b) % 4)
        return list(struct.unpack("<%dI" % (len(b) // 4), b))

    def name(self, target, s):
        self.emit("Name", target, *self.string_words(s))

    def member_name(self, target, member, s):
        self.emit("MemberName", target, member, *self.string_words(s))

    def header(self, bound):
        return [0x07230203, 0x00010000, 0, bound, 0]


def f32(x):
    return struct.unpack("<I", struct.pack("<f", x))[0]


def push_block(a, struct_id):
    """Decorations + names shared by both stages for the push block."""
    a.emit("Decorate", struct_id, BLOCK)
    a.emit("MemberDecorate", struct_id, 0, OFFSET, 0)
    a.emit("MemberDecorate", struct_id, 0, MATRIX_STRIDE, 16)
    a.emit("MemberDecorate", struct_id, 0, COL_MAJOR)
    a.emit("MemberDecorate", struct_id, 1, OFFSET, 64)
    a.emit("MemberDecorate", struct_id, 2, OFFSET, 68)


def build_vs():
    a = Asm()
    void, boolean, flt, integer = a.id(), a.id(), a.id(), a.id()
    v2, v3, v4, mat4 = a.id(), a.id(), a.id(), a.id()
    push_struct = a.id()
    ptr_push_struct, ptr_push_mat4 = a.id(), a.id()
    ptr_in_v3, ptr_in_v2, ptr_out_v3, ptr_out_v2, ptr_out_v4 = (a.id() for _ in range(5))
    func_type = a.id()
    c_int0, c_float1, c_float05 = a.id(), a.id(), a.id()
    pos, color, uv = a.id(), a.id(), a.id()
    v_color, v_uv, gl_pos, push = a.id(), a.id(), a.id(), a.id()
    main = a.id()

    a.emit("Capability", 1)  # Shader
    a.emit("MemoryModel", 0, 1)  # Simple, GLSL450
    a.emit("EntryPoint", VERTEX, main, *a.string_words("main"),
           pos, color, uv, v_color, v_uv, gl_pos)
    for var, name in [(pos, "pos"), (color, "color"), (uv, "uv"),
                      (v_color, "v_color"), (v_uv, "v_uv"),
                      (gl_pos, "gl_Position"), (push, "push")]:
        a.name(var, name)
    a.member_name(push_struct, 0, "u_mvp")
    a.member_name(push_struct, 1, "u_use_tex")
    a.member_name(push_struct, 2, "u_alpha_test")
    push_block(a, push_struct)
    for var, loc in [(pos, 0), (color, 1), (uv, 2), (v_color, 0), (v_uv, 1)]:
        a.emit("Decorate", var, LOCATION, loc)
    a.emit("Decorate", gl_pos, BUILTIN, POSITION)

    a.emit("TypeVoid", void)
    a.emit("TypeBool", boolean)
    a.emit("TypeFloat", flt, 32)
    a.emit("TypeInt", integer, 32, 1)
    a.emit("TypeVector", v2, flt, 2)
    a.emit("TypeVector", v3, flt, 3)
    a.emit("TypeVector", v4, flt, 4)
    a.emit("TypeMatrix", mat4, v4, 4)
    a.emit("TypeStruct", push_struct, mat4, integer, integer)
    a.emit("TypePointer", ptr_push_struct, PUSH_CONSTANT, push_struct)
    a.emit("TypePointer", ptr_push_mat4, PUSH_CONSTANT, mat4)
    a.emit("TypePointer", ptr_in_v3, INPUT, v3)
    a.emit("TypePointer", ptr_in_v2, INPUT, v2)
    a.emit("TypePointer", ptr_out_v3, OUTPUT, v3)
    a.emit("TypePointer", ptr_out_v2, OUTPUT, v2)
    a.emit("TypePointer", ptr_out_v4, OUTPUT, v4)
    a.emit("TypeFunction", func_type, void)
    a.emit("Constant", integer, c_int0, 0)
    a.emit("Constant", flt, c_float1, f32(1.0))
    a.emit("Constant", flt, c_float05, f32(0.5))
    a.emit("Variable", ptr_in_v3, pos, INPUT)
    a.emit("Variable", ptr_in_v3, color, INPUT)
    a.emit("Variable", ptr_in_v2, uv, INPUT)
    a.emit("Variable", ptr_out_v3, v_color, OUTPUT)
    a.emit("Variable", ptr_out_v2, v_uv, OUTPUT)
    a.emit("Variable", ptr_out_v4, gl_pos, OUTPUT)
    a.emit("Variable", ptr_push_struct, push, PUSH_CONSTANT)

    a.emit("Function", void, main, 0, func_type)
    entry = a.id()
    a.emit("Label", entry)
    p = a.id(); a.emit("Load", v3, p, pos)
    px, py, pz = a.id(), a.id(), a.id()
    a.emit("CompositeExtract", flt, px, p, 0)
    a.emit("CompositeExtract", flt, py, p, 1)
    a.emit("CompositeExtract", flt, pz, p, 2)
    p4 = a.id(); a.emit("CompositeConstruct", v4, p4, px, py, pz, c_float1)
    mvp_ptr = a.id(); a.emit("AccessChain", ptr_push_mat4, mvp_ptr, push, c_int0)
    mvp = a.id(); a.emit("Load", mat4, mvp, mvp_ptr)
    clip = a.id(); a.emit("MatrixTimesVector", v4, clip, mvp, p4)
    cx, cy, cz, cw = a.id(), a.id(), a.id(), a.id()
    for i, c in enumerate([cx, cy, cz, cw]):
        a.emit("CompositeExtract", flt, c, clip, i)
    # GL NDC -> Vulkan clip: y negated, z remapped [-1,1] -> [0,1].
    ny = a.id(); a.emit("FNegate", flt, ny, cy)
    hz = a.id(); a.emit("FMul", flt, hz, cz, c_float05)
    hw = a.id(); a.emit("FMul", flt, hw, cw, c_float05)
    nz = a.id()
    # OpFAdd = 129
    a.words.append(5 << 16 | 129); a.words.extend([flt, nz, hz, hw])
    out = a.id(); a.emit("CompositeConstruct", v4, out, cx, ny, nz, cw)
    a.emit("Store", gl_pos, out)
    c = a.id(); a.emit("Load", v3, c, color)
    a.emit("Store", v_color, c)
    t = a.id(); a.emit("Load", v2, t, uv)
    a.emit("Store", v_uv, t)
    a.emit("Return")
    a.emit("FunctionEnd")
    return a.header(a.next_id) + a.words


def build_fs():
    a = Asm()
    void, boolean, flt, integer = a.id(), a.id(), a.id(), a.id()
    v2, v3, v4, mat4 = a.id(), a.id(), a.id(), a.id()
    img, sampled_img = a.id(), a.id()
    push_struct = a.id()
    ptr_push_struct, ptr_push_int = a.id(), a.id()
    ptr_in_v3, ptr_in_v2, ptr_out_v4, ptr_uniform_sampled = (a.id() for _ in range(4))
    func_type = a.id()
    c_int0, c_int1, c_int2 = a.id(), a.id(), a.id()
    c_float1, c_float05 = a.id(), a.id()
    v_color, v_uv, frag, u_tex, push = a.id(), a.id(), a.id(), a.id(), a.id()
    main = a.id()

    a.emit("Capability", 1)
    a.emit("MemoryModel", 0, 1)
    a.emit("EntryPoint", FRAGMENT, main, *a.string_words("main"),
           v_color, v_uv, frag)
    a.emit("ExecutionMode", main, ORIGIN_UPPER_LEFT)
    for var, name in [(v_color, "v_color"), (v_uv, "v_uv"), (frag, "frag"),
                      (u_tex, "u_tex"), (push, "push")]:
        a.name(var, name)
    a.member_name(push_struct, 0, "u_mvp")
    a.member_name(push_struct, 1, "u_use_tex")
    a.member_name(push_struct, 2, "u_alpha_test")
    push_block(a, push_struct)
    for var, loc in [(v_color, 0), (v_uv, 1), (frag, 0)]:
        a.emit("Decorate", var, LOCATION, loc)
    a.emit("Decorate", u_tex, DESCRIPTOR_SET, 0)
    a.emit("Decorate", u_tex, BINDING, 0)

    a.emit("TypeVoid", void)
    a.emit("TypeBool", boolean)
    a.emit("TypeFloat", flt, 32)
    a.emit("TypeInt", integer, 32, 1)
    a.emit("TypeVector", v2, flt, 2)
    a.emit("TypeVector", v3, flt, 3)
    a.emit("TypeVector", v4, flt, 4)
    a.emit("TypeMatrix", mat4, v4, 4)
    # OpTypeImage: sampled type, Dim 2D=1, depth 0, arrayed 0, MS 0,
    # sampled 1, format Unknown=0
    a.emit("TypeImage", img, flt, 1, 0, 0, 0, 1, 0)
    a.emit("TypeSampledImage", sampled_img, img)
    a.emit("TypeStruct", push_struct, mat4, integer, integer)
    a.emit("TypePointer", ptr_push_struct, PUSH_CONSTANT, push_struct)
    a.emit("TypePointer", ptr_push_int, PUSH_CONSTANT, integer)
    a.emit("TypePointer", ptr_in_v3, INPUT, v3)
    a.emit("TypePointer", ptr_in_v2, INPUT, v2)
    a.emit("TypePointer", ptr_out_v4, OUTPUT, v4)
    a.emit("TypePointer", ptr_uniform_sampled, UNIFORM_CONSTANT, sampled_img)
    a.emit("TypeFunction", func_type, void)
    a.emit("Constant", integer, c_int0, 0)
    a.emit("Constant", integer, c_int1, 1)
    a.emit("Constant", integer, c_int2, 2)
    a.emit("Constant", flt, c_float1, f32(1.0))
    a.emit("Constant", flt, c_float05, f32(0.5))
    a.emit("Variable", ptr_in_v3, v_color, INPUT)
    a.emit("Variable", ptr_in_v2, v_uv, INPUT)
    a.emit("Variable", ptr_out_v4, frag, OUTPUT)
    a.emit("Variable", ptr_uniform_sampled, u_tex, UNIFORM_CONSTANT)
    a.emit("Variable", ptr_push_struct, push, PUSH_CONSTANT)

    a.emit("Function", void, main, 0, func_type)
    entry, tex_block, at_check, kill_block, at_merge, else_block, merge = (a.id() for _ in range(7))
    a.emit("Label", entry)
    color = a.id(); a.emit("Load", v3, color, v_color)
    uv = a.id(); a.emit("Load", v2, uv, v_uv)
    use_ptr = a.id(); a.emit("AccessChain", ptr_push_int, use_ptr, push, c_int1)
    use_tex = a.id(); a.emit("Load", integer, use_tex, use_ptr)
    cond = a.id(); a.emit("INotEqual", boolean, cond, use_tex, c_int0)
    a.emit("SelectionMerge", merge, 0)
    a.emit("BranchConditional", cond, tex_block, else_block)

    a.emit("Label", tex_block)
    sampled = a.id(); a.emit("Load", sampled_img, sampled, u_tex)
    texel = a.id(); a.emit("ImageSampleImplicitLod", v4, texel, sampled, uv)
    alpha = a.id(); a.emit("CompositeExtract", flt, alpha, texel, 3)
    at_ptr = a.id(); a.emit("AccessChain", ptr_push_int, at_ptr, push, c_int2)
    alpha_test = a.id(); a.emit("Load", integer, alpha_test, at_ptr)
    at_cond = a.id(); a.emit("INotEqual", boolean, at_cond, alpha_test, c_int0)
    a.emit("SelectionMerge", at_merge, 0)
    a.emit("BranchConditional", at_cond, at_check, at_merge)

    a.emit("Label", at_check)
    discard_cond = a.id(); a.emit("FOrdLessThan", boolean, discard_cond, alpha, c_float05)
    a.emit("SelectionMerge", at_merge, 0)
    a.emit("BranchConditional", discard_cond, kill_block, at_merge)

    a.emit("Label", kill_block)
    a.emit("Kill")

    a.emit("Label", at_merge)
    trgb = a.id(); a.emit("VectorShuffle", v3, trgb, texel, texel, 0, 1, 2)
    c_tex = a.id(); a.emit("FMul", v3, c_tex, color, trgb)
    a.emit("Branch", merge)

    a.emit("Label", else_block)
    a.emit("Branch", merge)

    a.emit("Label", merge)
    c = a.id(); a.emit("Phi", v3, c, c_tex, at_merge, color, else_block)
    alpha_out = a.id(); a.emit("Phi", flt, alpha_out, alpha, at_merge, c_float1, else_block)
    shuffled = a.id(); a.emit("VectorShuffle", v4, shuffled, c, c, 0, 1, 2, 0)
    frag_val = a.id(); a.emit("CompositeInsert", v4, frag_val, alpha_out, shuffled, 3)
    a.emit("Store", frag, frag_val)
    a.emit("Return")
    a.emit("FunctionEnd")
    return a.header(a.next_id) + a.words


def format_array(name, words):
    lines = [f"{name} := [?]u32{{"]
    for i in range(0, len(words), 6):
        chunk = ", ".join(f"0x{w:08x}" for w in words[i:i + 6])
        lines.append("\t" + chunk + ",")
    lines.append("}")
    return "\n".join(lines)


def main():
    path = ROOT / "rhi" / "vulkan_spirv.odin"
    text = path.read_text()
    for name, words in [("vk_spirv_vs", build_vs()), ("vk_spirv_fs", build_fs())]:
        pattern = re.compile(re.escape(name) + r" := \[\?\]u32\{.*?\n\}", re.S)
        if not pattern.search(text):
            sys.exit(f"array {name} not found in {path}")
        text = pattern.sub(format_array(name, words), text, count=1)
        print(f"{name}: {len(words)} words")
    path.write_text(text)
    print(f"patched {path}")


if __name__ == "__main__":
    main()
