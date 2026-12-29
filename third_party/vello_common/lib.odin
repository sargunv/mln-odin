// Package vello_common rasterizes filled paths into sparse strips: the coverage
// of the 4x4 tiles that a path's outline crosses, and the runs of full tiles
// between them. It holds the parts of the vello_common crate 0.5.0 (Apache-2.0
// or MIT) that do so, with the fill rules of the peniko crate 0.6.1 and the
// arithmetic of the fearless_simd crate 1.4.0.
//
// It has no clipping, strokes, images or paints.
//
//     generator := strip_generator_make(width, height, level_detect())
//     defer strip_generator_destroy(&generator)
//     storage := strip_storage_make()
//     defer strip_storage_destroy(&storage)
//     strip_generator_generate_filled_path(&generator, path.elements[:], .Non_Zero, transform, &storage)
//
//     segments := strip_fill_segments(storage.strips[:], {0, 0, columns, rows})
//     for segment in strip_fill_segments_next(&segments) {
//         // The tiles tile_x0 to tile_x1 of the row tile_y, with the coverage
//         // from storage.alphas or, without an alpha_idx, full.
//     }
package mln_third_party_vello_common

// Which side of a path's outlines is inside.
Fill :: enum u8 {
	// Where the outlines' winding number isn't 0.
	Non_Zero,
	// Where the winding number is odd.
	Even_Odd,
}

// A rectangle between its top left corner `(x0, y0)`, which it has, and its
// bottom right corner `(x1, y1)`, which it hasn't.
Rect_U16 :: struct {
	x0, y0, x1, y1: u16,
}

rect_u16_is_empty :: proc "contextless" (self: Rect_U16) -> bool {
	return self.x0 >= self.x1 || self.y0 >= self.y1
}
