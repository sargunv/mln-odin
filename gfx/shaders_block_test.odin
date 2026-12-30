#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support/testkit"

// A test block.
// derive(UniformBlock)
@(private = "package")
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

@(test)
shaders__block__tests__a_block_has_its_members_at_their_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	block := &test_ubo_block
	testing.expect_value(t, block.name, "TestUBO")
	testing.expect_value(t, block.size, 144)
	Row :: struct {
		name:   string,
		ty:     Member_Type,
		offset: int,
	}
	members := make([]Row, len(block.members))
	defer delete(members)
	for member, i in block.members {
		members[i] = Row{member.name, member.ty, member.offset}
	}
	want := []Row {
		{"matrix", Member_Type_Mat4{}, 0},
		{"color", Member_Type_Vec3{}, 64},
		{"flag", Member_Type_Int{}, 76},
		{"lights", int(2), 80},
		{"scale", Member_Type_Vec2{}, 112},
		{"count", Member_Type_Uint{}, 120},
		{"pad1", Member_Type_Float{}, 124},
		{"bits", Member_Type_Uvec4{}, 128},
	}
	if testing.expect_value(t, len(members), len(want)) {
		for row, i in want {
			testing.expect_value(t, members[i], row)
		}
	}
}
