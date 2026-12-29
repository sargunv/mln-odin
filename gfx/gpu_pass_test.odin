#+test
#+private file
package mln_gfx

import "core:testing"
import "mln:support/testkit"

dynamic_ :: proc(scissor: Scissor) -> Dynamic_State {
	return Dynamic_State {
		depth_range = Depth_Range{0.0, 1.0},
		scissor = scissor,
		stencil_reference = 0,
		blend_constant = {0.0, 0.0, 0.0, 0.0},
		line_width = 1.0,
	}
}

@(test)
gpu__pass__tests__clamps_scissors_diffs_state_and_resets_on_forget :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{64, 32}
	target := Pass_Target {
		size    = size,
		targets = nil,
	}
	state := Pass_State(Geometry_Id) {
		target = target,
	}

	first := dynamic_(Scissor{x = 10, y = 5, width = 100, height = 100})
	clamped := Scissor {
		x      = 10,
		y      = 5,
		width  = 54,
		height = 27,
	}
	changes := pass_state_update_dynamic(&state, first)
	testing.expect_value(t, changes.depth_range, Maybe(Depth_Range)(Depth_Range{0.0, 1.0}))
	testing.expect_value(t, changes.scissor, Maybe(Scissor)(clamped))
	testing.expect_value(t, changes.stencil_reference, Maybe(u8)(0))
	testing.expect_value(t, changes.blend_constant, Maybe(Rgba)(Rgba{0.0, 0.0, 0.0, 0.0}))
	testing.expect_value(t, changes.line_width, Maybe(f32)(1.0))

	// Same clamped scissor and state reports no changes.
	same_clamped := dynamic_(clamped)
	changes = pass_state_update_dynamic(&state, same_clamped)
	testing.expect_value(
		t,
		changes,
		Dynamic_Changes {
			depth_range = nil,
			scissor = nil,
			stencil_reference = nil,
			blend_constant = nil,
			line_width = nil,
		},
	)

	// Force reports everything changed without mutating state.
	forced := pass_state_diff_dynamic(&state, same_clamped, true)
	testing.expect_value(t, forced.scissor, Maybe(Scissor)(clamped))
	testing.expect_value(t, forced.depth_range, Maybe(Depth_Range)(Depth_Range{0.0, 1.0}))

	// Forget clears both bindings and dynamic state.
	testing.expect(t, pass_state_set_global_index(&state, 3))
	testing.expect(t, !pass_state_set_global_index(&state, 3))
	pass_state_forget(&state)
	testing.expect(t, pass_state_set_global_index(&state, 3))
	testing.expect_value(t, pass_state_update_dynamic(&state, same_clamped).scissor, Maybe(Scissor)(clamped))
}

@(test)
gpu__pass__tests__with_dynamic_skips_matching_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	size := Size{100, 50}
	target := Pass_Target {
		size    = size,
		targets = nil,
	}
	defaults := dynamic_(scissor_whole(size))
	state := pass_state_with_dynamic(Geometry_Id, target, defaults)

	stencil := defaults
	stencil.stencil_reference = 7
	changes := pass_state_update_dynamic(&state, stencil)
	testing.expect_value(t, changes.depth_range, nil)
	testing.expect_value(t, changes.scissor, nil)
	testing.expect_value(t, changes.stencil_reference, Maybe(u8)(7))
	testing.expect_value(t, changes.blend_constant, nil)
	testing.expect_value(t, changes.line_width, nil)
}
