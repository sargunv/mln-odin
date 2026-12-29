#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// Both results are extracted with the overlay's own reused buffer.
@(test)
port__core__extract__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj := [][]i_float.Int_Point{{{0, 0}, {4, 0}, {4, 4}, {0, 4}}, {{1, 1}, {1, 3}, {3, 3}, {3, 1}}}

	overlay := overlay_make(8)
	defer overlay_destroy(&overlay)
	for contour in subj {
		overlay_add_path_iter(&overlay, contour, .Subject)
	}

	shapes_0 := overlay_overlay(&overlay, .Subject, .Non_Zero)
	defer i_shape.int_shapes_destroy(&shapes_0)

	testing.expect(t, len(shapes_0) == 1)

	overlay.options.output_direction = .Clockwise
	shapes_1 := overlay_overlay(&overlay, .Subject, .Non_Zero)
	defer i_shape.int_shapes_destroy(&shapes_1)

	testing.expect(t, len(shapes_1) == 1)
}
