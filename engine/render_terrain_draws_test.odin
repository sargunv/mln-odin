#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"

@(rodata)
composite_shading_vtable := Surface_Shading_VTable {
	program = proc(self: ^Surface_Shading) -> ^mln_gfx.Program {return &programs_terrain},
	set_neighbors = proc(self: ^Surface_Shading, below, above: bool) {},
}

@(rodata)
alone_shading_vtable := Surface_Shading_VTable {
	program = proc(self: ^Surface_Shading) -> ^mln_gfx.Program {return &programs_terrain},
}

expect_roles :: proc(t: ^testing.T, found, expected: []Stack_Role, loc := #caller_location) {
	testing.expectf(t, slice.equal(found, expected), "expected %v, found %v", expected, found, loc = loc)
}

@(test)
render__terrain__draws__tests__stack_roles_absorbs_both_below_and_above_plain_stacks_in_same_run :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	stacks := drape_stacks_of({{0, Draped{.Plain, 0.0}}, {1, Draped{.Lit, 0.0}}, {2, Draped{.Plain, 0.0}}})
	defer drape_stacks_destroy(&stacks)
	shading := Surface_Shading{&composite_shading_vtable}
	expect_roles(
		t,
		stack_roles({nil, &shading, nil}, &stacks),
		{Stack_Role_Absorbed{}, Stack_Role_Composite{below = 0, above = 2}, Stack_Role_Absorbed{}},
	)
	// A shading that draws its own drape alone.
	shading.vtable = &alone_shading_vtable
	expect_roles(t, stack_roles({nil, &shading, nil}, &stacks), {{}, {}, {}})
}

@(test)
render__terrain__draws__tests__stack_roles_skips_mixed_blend_and_different_run_or_lighting_mix :: proc(t: ^testing.T) {
	testkit.begin(t)
	stacks := drape_stacks_of(
		{
			{0, Draped{.Plain, 1.0}},
			{1, Draped{.Blends, 0.0}},
			{2, Draped{.Lit, 0.0}},
			{3, Draped{.Plain, 0.5}},
			{4, nil},
			{5, Draped{.Lit, 0.0}},
			{6, Draped{.Plain, 0.0}},
		},
	)
	defer drape_stacks_destroy(&stacks)
	shading := Surface_Shading{&composite_shading_vtable}
	// Stack 0's layers are lit before they blend, stack 2 has another lighting mix,
	// and stack 3 is in another run than stack 2, but in stack 4's.
	expect_roles(
		t,
		stack_roles({nil, &shading, nil, &shading, nil}, &stacks),
		{{}, Stack_Role_Composite{}, {}, Stack_Role_Composite{above = 4}, Stack_Role_Absorbed{}},
	)
}
