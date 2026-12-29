// Package ab_glyph_rasterizer draws the outlines of glyphs, or any other closed
// lines, onto a grid and tells how much of each pixel they cover. It has the
// line drawing of the ab_glyph_rasterizer crate 0.1.10 (Apache-2.0), whose
// coverage values it gives bit for bit (testdata/README.md). Curves are the
// caller's to flatten into lines.
//
//     rasterizer := rasterizer_make(width, height)
//     defer rasterizer_destroy(&rasterizer)
//
//     // draw outlines
//     rasterizer_draw_line(&rasterizer, l0, l1)
//
//     // iterate over the resultant pixel alphas, e.g. save pixel to a buffer
//     rasterizer_for_each_pixel(&rasterizer, proc(index: int, alpha: f32, pixels: []u8) {
//         // ...
//     }, pixels)
package mln_third_party_ab_glyph_rasterizer
