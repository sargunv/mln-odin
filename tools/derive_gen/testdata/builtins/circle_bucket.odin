// Port of crates/core/builtins/src/layers/circle/bucket.rs's binders and bucket:
// derive_gen's fixture of `paint_property_binders!` and of `wire:"skip"`.
package mln_builtins

import mln_engine "../engine"
import mln_style "../style"

// derive(PaintPropertyBinders(mln_style.Circle_Paint_Properties(.Possibly_Evaluated)))
Circle_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	circle_blur:               mln_engine.Paint_Property_Binder(f32) `attributes:"blur"`,
	circle_color:              mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
	circle_opacity:            mln_engine.Paint_Property_Binder(f32) `attributes:"opacity"`,
	circle_radius:             mln_engine.Paint_Property_Binder(f32) `attributes:"radius"`,
	circle_stroke_color:       mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"stroke_color"`,
	circle_stroke_opacity:     mln_engine.Paint_Property_Binder(f32) `attributes:"stroke_opacity"`,
	circle_stroke_width:       mln_engine.Paint_Property_Binder(f32) `attributes:"stroke_width"`,
}

// derive(PaintPropertyBinders(mln_style.Circle_Paint_Properties(.Possibly_Evaluated), rows))
Circle_Row_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	circle_color:              mln_engine.Paint_Property_Binder(mln_style.Color) `attributes:"color"`,
	circle_radius:             mln_engine.Paint_Property_Binder(f32) `attributes:"radius"`,
}

// derive(PaintPropertyBinders(mln_style.Circle_Paint_Properties(.Possibly_Evaluated), fixed_rows))
Circle_Fixed_Row_Binders :: struct {
	features:                  mln_engine.Row_Features,
	interleaved_vertex_buffer: mln_engine.Interleaved_Vertex_Buffer,
	circle_radius:             mln_engine.Paint_Property_Binder(f32) `attributes:"radius"`,
	circle_blur:               mln_engine.Paint_Property_Binder(f32) `attributes:"blur"`,
}

// The binders' typed table, for the tests, which are in another package.
circle_binders_table :: proc() -> ^mln_engine.Paint_Binders_Type(
	Circle_Binders,
	mln_style.Circle_Paint_Properties(.Possibly_Evaluated),
) {
	return &circle_binders_type
}

// The fixture leaves out the bucket's `vertices` (a `GeometryVec`) and its
// `paint_property_binders` (a `LayerBinders`), whose types it doesn't port.
// derive(Wire)
Circle_Bucket :: struct {
	// The center of each point, which the upload keeps before the vertices move.
	centers:       [dynamic][2]i16 `wire:"skip"`, // Owned.
	// In `circle-sort-key` order, each of the circles of one key.
	segments:      [dynamic]Segment_Base, // Owned.
	// Compact per-point paint bytes, by layer.
	compact_paint: map[string][dynamic]u8 `wire:"skip"`, // Owned.
	binders:       Circle_Binders `wire:"with=circle_binders"`,
}

circle_bucket_destroy :: proc(b: ^Circle_Bucket) {
	delete(b.centers)
	delete(b.segments)
	for _, &bytes in b.compact_paint {
		delete(bytes)
	}
	delete(b.compact_paint)
	circle_binders_destroy(&b.binders)
}
