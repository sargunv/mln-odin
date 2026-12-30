package mln_gfx

// Uniform blocks, each declared once with `// derive(UniformBlock)`: the
// struct the renderer writes, and the layout of its members that each
// shading language reads it with.
//
// A block is a `struct #align(16)` whose fields are its members; a member
// named for an Odin keyword takes a trailing `_` and carries the name that
// the shaders use as `debug:"name"`. A dot's color and radius, under the
// marker:
//
//	Dot_Props_UBO :: struct #align (16) {
//		color:  [4]f32,
//		radius: f32,
//		pad1:   f32,
//		pad2:   [2]f32,
//	}
//
// A member's type is `f32`, `i32`, `u32`, `[2]f32`, `[3]f32`, `[4]f32`,
// `[4]u32`, `[16]f32` or `[N][4]f32`. derive_gen writes the block's layout into the
// file's `_derived.odin`, as the variable `<name>_block`, with checks that
// fail the build unless the layouts that `Block` names all put each member
// where the struct has it: the struct has no padding, so its size is a
// multiple of 16 and each member follows the one before it, and each member's
// offset is a multiple of 4 for a scalar, 8 for a `[2]f32` and 16 for the
// others. A block makes up a gap with members it names `pad*`.

import "core:fmt"
import "core:strings"

// The layout of a uniform block, or of an element of a storage buffer of
// them, which `// derive(UniformBlock)` declares with its struct.
//
// Each member is at its offset in the struct in every layout that the
// backends read a block with: `std140` uniform blocks and `std430` storage
// buffers in GLSL and GLSL ES, WGSL's uniform and storage address spaces,
// HLSL constant and structured buffers, and MSL, which reads a
// `Member_Type_Vec3` as a `packed_float3`.
Block :: struct {
	// The struct's name, without underscores.
	name:    string,
	// Its size in bytes, a multiple of 16.
	size:    int,
	// Its members, in order, each after the one before it without a gap.
	members: []Member, // Borrowed: static.
}

// A member of a `Block`.
Member :: struct {
	name:   string,
	ty:     Member_Type,
	// Its offset in bytes in the block.
	offset: int,
}

// The type of a `Member`, by the type of its field.
Member_Type :: union #no_nil {
	// `f32`.
	Member_Type_Float,
	// `i32`.
	Member_Type_Int,
	// `u32`.
	Member_Type_Uint,
	// `[2]f32`.
	Member_Type_Vec2,
	// `[3]f32`, 12 bytes at a multiple of 16.
	Member_Type_Vec3,
	// `[4]f32`.
	Member_Type_Vec4,
	// `[4]u32`.
	Member_Type_Uvec4,
	// `[16]f32`, a column-major 4 by 4 matrix.
	Member_Type_Mat4,
	// `[n][4]f32`, by its `n`.
	int,
}
Member_Type_Float :: struct {}
Member_Type_Int :: struct {}
Member_Type_Uint :: struct {}
Member_Type_Vec2 :: struct {}
Member_Type_Vec3 :: struct {}
Member_Type_Vec4 :: struct {}
Member_Type_Uvec4 :: struct {}
Member_Type_Mat4 :: struct {}

// Whether `member` only makes up a gap in its block.
@(require_results)
member_is_pad :: proc(member: Member) -> bool {
	return strings.has_prefix(member.name, "pad")
}

// Writes the GLSL macros that read the members of `block`, but its pads, from the
// expression `access`: `<prefix>_<member>`, and `<prefix>_<member>(i)` for an array.
write_member_macros :: proc(out: ^strings.Builder, prefix, access: string, block: ^Block) {
	for member in block.members {
		if member_is_pad(member) {
			continue
		}
		if _, is_array := member.ty.(int); is_array {
			fmt.sbprintf(out, "#define %s_%s(mln_i) %s.%s[mln_i]\n", prefix, member.name, access, member.name)
		} else {
			fmt.sbprintf(out, "#define %s_%s %s.%s\n", prefix, member.name, access, member.name)
		}
	}
}
