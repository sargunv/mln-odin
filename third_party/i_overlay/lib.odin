// Package i_overlay has boolean operations on polygons (union, intersection,
// difference and xor) with holes, self-intersections and several contours, under
// any of four fill rules, and the clipping of open paths by polygons.
//
// `Overlay` and `String_Overlay` (`int_clip_clip_path`) take integer points
// within `-2^30 ..= 2^30 - 1`. `Float_Overlay` (`single_float_overlay_overlay`)
// takes finite floating-point coordinates with absolute values of at most
// `2^500`, and works on the integer grid too. Each splits the segments of its
// input where they cross, sweeps over them to find which sides are filled, and
// walks the graph of the ones it keeps to extract the result.
//
//	// Define the subject "O"
//	main_contour := [][2]f64{{1, 0}, {4, 0}, {4, 5}, {1, 5}} // closed by itself
//	hole_contour := [][2]f64{{2, 1}, {2, 4}, {3, 4}, {3, 1}}
//	subj := [][][2]f64{main_contour, hole_contour}
//
//	// Define the clip "-"
//	clip := [][2]f64{{0, 2}, {5, 2}, {5, 3}, {0, 3}}
//
//	// One shape: its outer contour, and two holes
//	result := single_float_overlay_overlay(subj, clip, .Union, .Even_Odd)
//	defer i_shape.shapes_destroy(&result)
//
// The first contour of a shape is its outer boundary, counterclockwise, and the
// rest are holes, clockwise, unless `output_direction` says otherwise.
//
// It follows the i_overlay crate 9.5.0 (MIT).
package mln_third_party_i_overlay
