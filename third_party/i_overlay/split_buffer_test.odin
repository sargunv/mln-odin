#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// Runs of one overlay reuse its sort storage, whichever solver they use, and
// give the first run's result.
@(test)
port__split__buffer__overlays_reuse_sort_storage :: proc(t: ^testing.T) {
	testkit.begin(t)
	overlay := overlay_make(0)
	defer overlay_destroy(&overlay)
	// Rectangles that cross their neighbors, enough of them that the sorts need
	// scratch.
	contours: [128][4]i_float.Int_Point
	for &contour, i in contours {
		x, y := i32(i) * 4096, i32(i % 2) * 1024
		contour = {{x, y}, {x + 5000, y}, {x + 5000, y + 4096}, {x, y + 4096}}
	}
	run :: proc(overlay: ^Overlay, contours: ^[128][4]i_float.Int_Point) -> (points: int) {
		clear(&overlay.segments)
		for &contour in contours {
			overlay_add_path_iter(overlay, contour[:], .Subject)
		}
		shapes := overlay_overlay(overlay, .Subject, .Non_Zero)
		defer i_shape.int_shapes_destroy(&shapes)
		for shape in shapes {
			for contour in shape {
				points += len(contour)
			}
		}
		return
	}
	capacities :: proc(overlay: ^Overlay) -> [3]int {
		buffer := &overlay.sort_buffer
		return {cap(buffer.segments), cap(buffer.marks), cap(buffer.ends)}
	}

	overlay.solver = solver_list
	expected := run(&overlay, &contours)
	testing.expect(t, expected > 0)
	initial := capacities(&overlay)
	for capacity in initial {
		testing.expect(t, capacity > 0)
	}
	for solver in ([]Solver{solver_list, solver_tree, solver_frag}) {
		overlay.solver = solver
		testing.expect_value(t, run(&overlay, &contours), expected)
		testing.expect_value(t, capacities(&overlay), initial)
	}
}
