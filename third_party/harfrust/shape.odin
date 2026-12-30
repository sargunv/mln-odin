package mln_third_party_harfrust

// `shape` and the `Ot_Shape_Context` type; the pipeline is in shape_2.odin.

// Shapes Unicode content in place using the configured font.
//
// A supplied plan must match the buffer's direction and script. On success
// (nil), the buffer contains glyphs.
//
// Returns an error if the buffer cannot be shaped with the supplied plan or
// lacks the properties needed to build one.
shape :: proc(font: ^Shaper_Font, buffer: ^Buffer, options: Shape_Options) -> Shape_Error {
	if buffer.content_type == .Glyphs {
		return Shape_Error_Already_Shaped{}
	}
	if buffer_is_empty(buffer) {
		return nil
	}
	if options.plan != nil {
		return shape_with_font(options.plan, font, buffer, options.features, options.point_size)
	}
	if buffer.direction == .Invalid {
		return Shape_Error_Direction_Unset{}
	}
	language, _ := &buffer.language.?
	plan := shape_plan_from_layout(
		shaper_font_layout(font),
		buffer.direction,
		buffer.script,
		language,
		options.features,
	)
	defer shape_plan_destroy(&plan)
	return shape_with_font(&plan, font, buffer, options.features, options.point_size)
}

// hb_ot_shape_context_t: <https://github.com/harfbuzz/harfbuzz/blob/22ea52f42fa4fc168be91ef4e56aee3affda6e28/src/hb-ot-shape.cc#L450>
// A stack value for one `shape` call.
@(private)
Ot_Shape_Context :: struct {
	plan:             ^Shape_Plan, // Borrowed: valid until `shape` returns.
	font:             ^Shaper_Font, // Borrowed: valid until `shape` returns.
	buffer:           ^Buffer, // Borrowed: valid until `shape` returns.
	features:         []Feature, // Borrowed: valid until `shape` returns.
	// Transient stuff
	target_direction: Direction,
	point_size:       Maybe(f32),
}
