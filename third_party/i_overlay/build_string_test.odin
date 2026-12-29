#+test
#+private file
package mln_third_party_i_overlay

import "core:slice"
import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

clip_rule :: proc(invert: bool) -> Clip_Rule {
	return Clip_Rule{invert = invert, boundary_included = false}
}

clip_path :: proc(shape: []i_float.Int_Point, path: []i_float.Int_Point, invert: bool) -> i_shape.Int_Paths {
	overlay := string_overlay_from_shape(shape)
	string_overlay_add_string_path(&overlay, path)
	return string_overlay_clip_string_lines(overlay, .Non_Zero, clip_rule(invert))
}

paths_equal :: proc(a: []i_shape.Int_Path, b: []$P) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if !slice.equal(a[i][:], b[i][:]) {
			return false
		}
	}
	return true
}

paths_destroy :: proc(paths: ^i_shape.Int_Paths) {
	for path in paths {
		delete(path)
	}
	delete(paths^)
	paths^ = nil
}

@(test)
port__build__string__tests__repeated_string_points_are_normalized_consistently :: proc(t: ^testing.T) {
	testkit.begin(t)
	shape := []i_float.Int_Point{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	clean := []i_float.Int_Point{{-5, 5}, {5, 5}, {15, 5}}
	repeated := []i_float.Int_Point{{-5, 5}, {-5, 5}, {5, 5}, {5, 5}, {15, 5}, {15, 5}}

	expected := clip_path(shape, clean, false)
	defer paths_destroy(&expected)
	result := clip_path(shape, repeated, false)
	defer paths_destroy(&result)

	testing.expect(t, paths_equal(result[:], expected[:]))
	testing.expect(t, paths_equal(result[:], [][]i_float.Int_Point{{{0, 5}, {5, 5}, {10, 5}}}))
}

@(test)
port__build__string__tests__zero_area_subject_contours_do_not_affect_clipping :: proc(t: ^testing.T) {
	testkit.begin(t)
	line := []i_float.Int_Point{{-5, 0}, {15, 0}}
	expected_outside := [][]i_float.Int_Point{line}
	contours := [][]i_float.Int_Point{{{0, 0}}, {{0, 0}, {0, 0}}, {{0, 0}, {10, 0}}, {{0, 0}, {5, 0}, {10, 0}}}

	for contour in contours {
		inside := clip_path(contour, line, false)
		testing.expect(t, len(inside) == 0)
		paths_destroy(&inside)
		outside := clip_path(contour, line, true)
		testing.expect(t, paths_equal(outside[:], expected_outside))
		paths_destroy(&outside)
	}
}
