package mln_gfx

// A primitive type and its point size or line width: `DRAW_MODE_TRIANGLES`,
// `DRAW_MODE_TRIANGLE_STRIP` or a `draw_mode_lines`.
Draw_Mode :: struct {
	kind: Draw_Mode_Type,
	size: f32,
}

@(require_results)
draw_mode_lines :: proc(line_width: f32) -> Draw_Mode {
	assert(line_width > 0.0)
	return Draw_Mode{kind = .Lines, size = line_width}
}

DRAW_MODE_TRIANGLES :: Draw_Mode {
	kind = .Triangles,
}

DRAW_MODE_TRIANGLE_STRIP :: Draw_Mode {
	kind = .Triangle_Strip,
}

@(require_results)
draw_mode_primitive_type :: proc(m: Draw_Mode) -> Primitive_Type {
	switch m.kind {
	case .Points:
		return .Point
	case .Lines, .Line_Loop, .Line_Strip:
		return .Line
	case .Triangles, .Triangle_Strip, .Triangle_Fan:
		return .Triangle
	}
	return .Triangle
}
