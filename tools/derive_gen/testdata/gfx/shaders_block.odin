// Port of crates/core/gfx/src/shaders/block.rs: the layout types that `derive(UniformBlock)`
// output names, and its test block: derive_gen's fixture of `uniform_block!`.
package mln_gfx

// The layout of a uniform block, or of an element of a storage buffer of them.
Block :: struct {
	// The name of the Rust struct.
	name:    string,
	// Its size in bytes, a multiple of 16.
	size:    int,
	// Its members, in order, each after the one before it without a gap.
	members: []Member,
}

Member :: struct {
	name:   string,
	ty:     Member_Type,
	// Its offset in bytes in the block.
	offset: int,
}

// The type of a member, by the Rust type of its field (`Vec4Array(usize)` is its
// payload, `int`).
Member_Type :: union #no_nil {
	Member_Type_Float,
	Member_Type_Int,
	Member_Type_Uint,
	Member_Type_Vec2,
	Member_Type_Vec3,
	Member_Type_Vec4,
	Member_Type_Uvec4,
	Member_Type_Mat4,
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

// A test block (block.rs's `TestUBO`).
// derive(UniformBlock)
Test_UBO :: struct #align (16) {
	matrix_: [16]f32 `debug:"matrix"`,
	// A color.
	color:   [3]f32,
	flag:    i32,
	lights:  [2][4]f32,
	scale:   [2]f32,
	count:   u32,
	pad1:    f32,
	bits:    [4]u32,
}

// The layout of the block that `T` is, for generic code.
// impl(UniformBlock)
test_ubo_block_of :: proc($T: typeid) -> ^Block where T == Test_UBO {
	return &test_ubo_block
}
