#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import "mln:support/testkit"

PLAIN :: Draped{.Plain, 0.0}
BLENDS :: Draped{.Blends, 0.0}
LIT :: Draped{.Lit, 0.0}
STANDS :: Maybe(Draped){}
ON_GROUND :: Draped{.On_Ground, 0.0}

// The stacks of `layers`, each a list of style indexes, and whether the
// surface lights each. Returns memory from `context.temp_allocator`.
stacks_of :: proc(t: ^testing.T, layers: []Drape_Stacks_Of_Layer) -> (split: [][]u32, lit: []bool) {
	stacks := drape_stacks_of(layers)
	defer drape_stacks_destroy(&stacks)
	any_drapes := false
	for layer in layers {
		any_drapes ||= layer.draped != nil
	}
	testing.expect_value(t, !drape_stacks_is_empty(&stacks), any_drapes)
	split = make([][]u32, drape_stacks_len(&stacks), context.temp_allocator)
	for stack in 0 ..< drape_stacks_len(&stacks) {
		split[stack] = slice.clone(drape_stacks_layers(&stacks, stack), context.temp_allocator)
	}
	starts := make([dynamic]u32, context.temp_allocator)
	firsts := make([dynamic]u32, context.temp_allocator)
	for stack_layers, stack in split {
		append(&starts, drape_stacks_start(&stacks, stack))
		append(&firsts, stack_layers[0])
	}
	testing.expectf(t, slice.equal(firsts[:], starts[:]), "first layers %v, starts %v", firsts, starts)
	lit = make([]bool, drape_stacks_len(&stacks), context.temp_allocator)
	for stack in 0 ..< drape_stacks_len(&stacks) {
		lit[stack] = drape_stacks_lit_layer(&stacks, stack) != nil
	}
	return split, lit
}

// Expects the stacks `expected` in `split`.
expect_split :: proc(
	t: ^testing.T,
	layers: []Drape_Stacks_Of_Layer,
	expected, split: [][]u32,
	loc := #caller_location,
) {
	equal := len(expected) == len(split)
	if equal {
		for stack, i in expected {
			equal &&= slice.equal(stack, split[i])
		}
	}
	testing.expectf(t, equal, "%v: expected %v, got %v", layers, expected, split, loc = loc)
}

// Consecutive layers that drape are one stack, which a layer that
// stands splits; layers that stand at either end start or end none. The
// frame's layers skip those it doesn't draw, which split no stack.
@(test)
render__terrain__stacks__tests__layers_that_stand_split_the_draped_layers_into_stacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	Layer :: struct {
		index:  u32,
		drapes: bool,
	}
	Case :: struct {
		layers:   []Layer,
		expected: [][]u32,
	}
	cases := [8]Case {
		{{{0, true}, {1, true}, {2, true}}, {{0, 1, 2}}},
		{{{0, true}, {1, true}, {2, false}, {3, true}}, {{0, 1}, {3}}},
		{{{0, false}, {1, true}, {2, true}}, {{1, 2}}},
		{{{0, true}, {1, true}, {2, false}, {3, false}}, {{0, 1}}},
		{{{0, true}, {1, false}, {2, false}, {3, true}}, {{0}, {3}}},
		{{{2, true}, {5, true}}, {{2, 5}}},
		{{{0, false}, {1, false}}, {}},
		{{}, {}},
	}
	for c_ in cases {
		input := make([dynamic]Drape_Stacks_Of_Layer, context.temp_allocator)
		for layer in c_.layers {
			append(&input, Drape_Stacks_Of_Layer{layer.index, PLAIN if layer.drapes else nil})
		}
		split, lit := stacks_of(t, input[:])
		expect_split(t, input[:], c_.expected, split)
		for stack_lit in lit {
			testing.expectf(t, !stack_lit, "%v", c_.layers)
		}
	}
}

Lit_Case :: struct {
	layers: []Drape_Stacks_Of_Layer,
	stacks: [][]u32,
	lit:    []bool,
}

expect_lit_case :: proc(t: ^testing.T, c_: Lit_Case, loc := #caller_location) {
	split, lit := stacks_of(t, c_.layers)
	expect_split(t, c_.layers, c_.stacks, split, loc)
	testing.expectf(t, slice.equal(c_.lit, lit), "%v: expected %v, got %v", c_.layers, c_.lit, lit, loc = loc)
}

// A layer that stands and draws onto the ground is the last layer of
// the stack it ends: of the layers under it, of its own without any,
// or past a lit layer, whose stack holds slopes.
@(test)
render__terrain__stacks__tests__a_layer_that_draws_onto_the_ground_ends_the_stack_it_draws_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [4]Lit_Case {
		{{{0, PLAIN}, {1, ON_GROUND}, {2, PLAIN}}, {{0, 1}, {2}}, {false, false}},
		{{{0, ON_GROUND}, {1, PLAIN}}, {{0}, {1}}, {false, false}},
		{{{0, PLAIN}, {1, STANDS}, {2, ON_GROUND}, {3, ON_GROUND}}, {{0}, {2}, {3}}, {false, false, false}},
		{{{0, LIT}, {1, ON_GROUND}}, {{0}, {1}}, {true, false}},
	}
	for c_ in cases {
		expect_lit_case(t, c_)
	}
}

// A layer that the surface lights has a stack to itself, between the
// layers under and over it, but a layer that blends over a lit one
// blends over its colors, in one stack with it, which the surface
// doesn't light. A blend under a lit layer, or past a layer that
// stands, doesn't keep it in its stack.
@(test)
render__terrain__stacks__tests__a_lit_layer_stands_alone_but_for_a_blend_over_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [4]Lit_Case {
		{{{0, PLAIN}, {1, LIT}, {2, PLAIN}, {3, PLAIN}}, {{0}, {1}, {2, 3}}, {false, true, false}},
		{{{0, LIT}, {1, LIT}, {2, STANDS}, {3, LIT}}, {{0}, {1}, {3}}, {true, true, true}},
		{{{0, PLAIN}, {1, LIT}, {2, PLAIN}, {3, BLENDS}, {4, LIT}}, {{0, 1, 2, 3}, {4}}, {false, true}},
		{{{0, BLENDS}, {1, LIT}, {2, STANDS}, {3, BLENDS}}, {{0}, {1}, {3}}, {false, true, false}},
	}
	for c_ in cases {
		expect_lit_case(t, c_)
	}
}

@(test)
render__terrain__stacks__tests__only_mixed_blends_require_lighting_before_compositing :: proc(t: ^testing.T) {
	testkit.begin(t)
	stacks := drape_stacks_of(
		{
			{0, Draped{.Plain, 1.0}},
			{1, BLENDS},
			{2, PLAIN},
			{3, STANDS},
			{4, Draped{.Plain, 0.5}},
			{5, Draped{.Blends, 0.5}},
		},
	)
	defer drape_stacks_destroy(&stacks)
	testing.expect(t, slice.equal(drape_stacks_layers(&stacks, 0), []u32{0, 1}))
	testing.expect(t, drape_stacks_lights_before_blending(&stacks, 0))
	testing.expect_value(t, drape_stacks_lighting_mix(&stacks, 0), 0.0)
	testing.expect(t, slice.equal(drape_stacks_layers(&stacks, 1), []u32{2}))
	testing.expect(t, !drape_stacks_lights_before_blending(&stacks, 1))
	testing.expect_value(t, drape_stacks_lighting_mix(&stacks, 2), 0.5)
}

// Consecutive draped layers with different lighting mixes split into
// separate stacks so an unlit overlay (e.g. a navigation route) stays
// unlit above a lit basemap.
@(test)
render__terrain__stacks__tests__differing_lighting_mix_splits_plain_drape_stacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	stacks := drape_stacks_of(
		{{0, Draped{.Plain, 1.0}}, {1, Draped{.Plain, 1.0}}, {2, Draped{.Plain, 0.0}}, {3, Draped{.Plain, 0.5}}},
	)
	defer drape_stacks_destroy(&stacks)
	testing.expect_value(t, drape_stacks_len(&stacks), 3)
	testing.expect(t, slice.equal(drape_stacks_layers(&stacks, 0), []u32{0, 1}))
	testing.expect_value(t, drape_stacks_lighting_mix(&stacks, 0), 1.0)
	testing.expect(t, slice.equal(drape_stacks_layers(&stacks, 1), []u32{2}))
	testing.expect_value(t, drape_stacks_lighting_mix(&stacks, 1), 0.0)
	testing.expect(t, slice.equal(drape_stacks_layers(&stacks, 2), []u32{3}))
	testing.expect_value(t, drape_stacks_lighting_mix(&stacks, 2), 0.5)
}

@(test)
render__terrain__stacks__tests__same_run_groups_only_contiguous_draped_stacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	stacks := drape_stacks_of({{0, PLAIN}, {1, LIT}, {2, PLAIN}, {3, STANDS}, {4, PLAIN}, {5, ON_GROUND}, {6, PLAIN}})
	defer drape_stacks_destroy(&stacks)
	testing.expect_value(t, drape_stacks_len(&stacks), 5)
	testing.expect(t, drape_stacks_same_run(&stacks, 0, 1))
	testing.expect(t, drape_stacks_same_run(&stacks, 1, 2))
	testing.expect(t, !drape_stacks_same_run(&stacks, 2, 3))
	testing.expect(t, !drape_stacks_same_run(&stacks, 3, 4))
}
