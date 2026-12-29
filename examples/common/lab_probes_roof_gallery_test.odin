#+test
#+private file
package mln_examples_common

import "core:slice"
import "core:testing"
import "mln:support/testkit"

@(test)
lab__probes__roof_gallery__tests__the_gallery_shows_every_roof_shape_of_the_style_spec :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Sorted, each shape once.
	shapes := make([dynamic]string, context.temp_allocator)
	for pavilion in pavilions {
		append(&shapes, pavilion.shape)
	}
	slice.sort(shapes[:])
	present := slice.unique(shapes[:])
	expected := [?]string {
		"flat",
		"skillion",
		"gabled",
		"hipped",
		"half_hipped",
		"pyramidal",
		"mansard",
		"gambrel",
		"saltbox",
		"round",
		"dome",
	}
	slice.sort(expected[:])
	testing.expectf(t, slice.equal(present, expected[:]), "expected %v, got %v", expected, present)
}
