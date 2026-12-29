package mln_third_party_read_fonts

// Traversal of a `COLR` paint graph into a `Paint_Sink`.

import font_types "mln:third_party/font_types"

// Bounds how deep a paint graph is followed, and detects cycles in it.
// HarfBuzz bounds its own paint context the same way; see
// <https://github.com/harfbuzz/harfbuzz/blob/724ef405f3a0a0b2792c7a575d1f3341b41ca950/src/OT/Color/COLR/COLR.hh#L74>.
@(private)
Paint_Decycler :: Decycler

// The room a `Color_Stop_List` is made with.
//
// The largest gradient in Noto Color Emoji has 13 stops.
//
// Only one `Color_Stop_List` will be created per paint graph traversal.
@(private = "file")
MAX_INLINE_COLOR_STOPS :: int(32)

// Color stops. They live on `context.temp_allocator`.
@(private)
Color_Stop_List :: [dynamic]Color_Stop

// A cycle never ends, so it exceeds the nesting limit like a graph that
// is merely too deep.
@(private)
error_from_decycler_error :: proc(err: Decycler_Error) -> Error {
	return .None if err == .None else .Limit_Exceeded
}

// Maximum number of nodes visited during a single traversal.
//
// Prevents excessive execution time on graphs with high fan-out. This is the
// 16384 cap recommended by security analysis. It is above HarfBuzz's limit
// of 2048
// (<https://github.com/harfbuzz/harfbuzz/blob/9f2f03173b7fee860cc00d999857d09fa4a362e2/src/hb-limits.hh#L96>)
// because some glyphs, such as the flags in Noto Color Emoji, visit about
// 6700 nodes.
@(private)
MAX_NODES :: u32(16384)

@(private)
get_clipbox_font_units :: proc(
	colr_instance: ^Colr_Instance,
	glyph: font_types.Glyph_Id,
) -> (
	box: font_types.Bounding_Box(f32),
	ok: bool,
) {
	clip_box := colr_v1_clip_box(&colr_instance.tables.colr, glyph) or_return
	return resolve_clip_box(colr_instance, &clip_box), true
}

@(private)
color_stop_from_resolved_color_stop :: proc(resolved_stop: Resolved_Color_Stop) -> Color_Stop {
	return {offset = resolved_stop.offset, alpha = resolved_stop.alpha, palette_index = resolved_stop.palette_index}
}

// `stops_buf` lives on the temp allocator, so a state has nothing to destroy.
@(private)
Traversal_State :: struct {
	instance:   Colr_Instance,
	sink:       ^Paint_Sink, // Borrowed: valid while the state is used.
	stops_buf:  Color_Stop_List,
	nodes_left: u32,
}

// Its stops come from `context.temp_allocator`.
@(private)
traversal_state_make :: proc(instance: Colr_Instance, sink: ^Paint_Sink) -> Traversal_State {
	return {
		instance = instance,
		sink = sink,
		stops_buf = make(Color_Stop_List, 0, MAX_INLINE_COLOR_STOPS, context.temp_allocator),
		nodes_left = MAX_NODES,
	}
}

@(private)
traversal_state_resolve_paint :: proc(
	self: ^Traversal_State,
	paint: ^Paint,
) -> (
	resolved: Resolved_Paint,
	err: Error,
) {
	if self.nodes_left == 0 {
		return {}, .Limit_Exceeded
	}
	self.nodes_left -= 1
	return resolve_paint(&self.instance, paint)
}

@(private)
traverse_with_callbacks :: proc(
	paint: ^Resolved_Paint,
	state: ^Traversal_State,
	decycler: ^Paint_Decycler,
	recurse_depth: int,
) -> Error {
	if recurse_depth >= MAX_RECURSION_DEPTH {
		return .Limit_Exceeded
	}
	switch &p in paint {
	case Resolved_Paint_Colr_Layers:
		for layer_index in p.range.start ..< p.range.end {
			// Cycles are detected by the paint's id.
			layer_paint, paint_id, ok := colr_v1_layer(&state.instance.tables.colr, layer_index)
			if !ok {
				return .Malformed
			}
			cycle_guard, enter_err := decycler_enter(decycler, paint_id)
			error_from_decycler_error(enter_err) or_return
			resolved := traversal_state_resolve_paint(state, &layer_paint) or_return
			traverse_with_callbacks(&resolved, state, cycle_guard.decycler, recurse_depth + 1) or_return
		}
	case Resolved_Paint_Solid,
	     Resolved_Paint_Linear_Gradient,
	     Resolved_Paint_Radial_Gradient,
	     Resolved_Paint_Sweep_Gradient:
		maybe_brush := resolved_paint_as_brush(paint, &state.instance, &state.stops_buf) or_return
		if brush, ok := maybe_brush.(Brush); ok {
			paint_sink_fill(state.sink, brush)
		}
	case Resolved_Paint_Glyph:
		glyph := p.glyph
		// Look for the pattern `(transform)* fill` and optimize it to a
		// single paint call
		next_paint := traversal_state_resolve_paint(state, &p.paint) or_return
		// Collect any chain of intermediate transforms
		intermediate_transform: Maybe(font_types.Matrix(f32))
		for transform, child_paint in resolved_paint_as_transform(&next_paint) {
			child_paint := child_paint
			if existing_transform, ok := intermediate_transform.?; ok {
				intermediate_transform = font_types.matrix_mul(existing_transform, transform)
			} else {
				intermediate_transform = transform
			}
			next_paint = traversal_state_resolve_paint(state, &child_paint) or_return
		}
		// If the next paint is a brush, we can optimize the traversal to a
		// single fill_glyph call
		maybe_brush := resolved_paint_as_brush(&next_paint, &state.instance, &state.stops_buf) or_return
		switch brush in maybe_brush {
		case Brush:
			paint_sink_fill_glyph(state.sink, glyph, intermediate_transform, brush)
			return .None
		// Valid brush but doesn't produce any rendering, so we can
		// skip the glyph entirely
		case Maybe_Brush_Non_Rendering:
			return .None
		// Not a brush, fall through to the unoptimized path
		case Maybe_Brush_None:
		}
		// In case the optimization was not successful, just push a clip,
		// and continue unoptimized traversal.
		paint_sink_push_clip_glyph(state.sink, glyph)
		if transform, ok := intermediate_transform.?; ok {
			paint_sink_push_transform(state.sink, transform)
		}
		result := traverse_with_callbacks(&next_paint, state, decycler, recurse_depth + 1)
		if intermediate_transform != nil {
			paint_sink_pop_transform(state.sink)
		}
		paint_sink_pop_clip(state.sink)
		return result
	case Resolved_Paint_Colr_Glyph:
		glyph := font_types.Glyph_Id(p.glyph)
		base_glyph, base_glyph_paint_id, ok := colr_v1_base_glyph(&state.instance.tables.colr, glyph)
		if !ok {
			return .Missing_Resource
		}
		cycle_guard, enter_err := decycler_enter(decycler, base_glyph_paint_id)
		error_from_decycler_error(enter_err) or_return
		draw_result := paint_sink_paint_cached_color_glyph(state.sink, glyph) or_return
		switch draw_result {
		case .Ok:
		case .Unimplemented:
			clip_box, has_clip_box := get_clipbox_font_units(&state.instance, glyph)
			if has_clip_box {
				paint_sink_push_clip_box(state.sink, clip_box)
			}
			result := traverse_unresolved_paint(&base_glyph, state, cycle_guard.decycler, recurse_depth + 1)
			if has_clip_box {
				paint_sink_pop_clip(state.sink)
			}
			return result
		}
	case Resolved_Paint_Transform:
		return traverse_transform(paint, &p.paint, state, decycler, recurse_depth)
	case Resolved_Paint_Translate:
		return traverse_transform(paint, &p.paint, state, decycler, recurse_depth)
	case Resolved_Paint_Scale:
		return traverse_transform(paint, &p.paint, state, decycler, recurse_depth)
	case Resolved_Paint_Rotate:
		return traverse_transform(paint, &p.paint, state, decycler, recurse_depth)
	case Resolved_Paint_Skew:
		return traverse_transform(paint, &p.paint, state, decycler, recurse_depth)
	case Resolved_Paint_Composite:
		paint_sink_push_layer(state.sink, .Src_Over)
		result := traverse_unresolved_paint(&p.backdrop_paint, state, decycler, recurse_depth + 1)
		if result != .None {
			paint_sink_pop_layer_with_mode(state.sink, .Src_Over)
			return result
		}
		paint_sink_push_layer(state.sink, p.mode)
		result = traverse_unresolved_paint(&p.source_paint, state, decycler, recurse_depth + 1)
		paint_sink_pop_layer_with_mode(state.sink, p.mode)
		paint_sink_pop_layer_with_mode(state.sink, .Src_Over)
		return result
	}
	return .None
}

// Traverses `next_paint`, the paint inside the transform paint `paint`, under
// the matrix of `paint`.
@(private = "file")
traverse_transform :: proc(
	paint: ^Resolved_Paint,
	next_paint: ^Paint,
	state: ^Traversal_State,
	decycler: ^Paint_Decycler,
	recurse_depth: int,
) -> Error {
	transform, _, ok := resolved_paint_as_transform(paint)
	if !ok {
		return .Malformed
	}
	paint_sink_push_transform(state.sink, transform)
	result := traverse_unresolved_paint(next_paint, state, decycler, recurse_depth + 1)
	paint_sink_pop_transform(state.sink)
	return result
}

@(private = "file")
traverse_unresolved_paint :: proc(
	paint: ^Paint,
	state: ^Traversal_State,
	decycler: ^Paint_Decycler,
	recurse_depth: int,
) -> Error {
	resolved_paint := traversal_state_resolve_paint(state, paint) or_return
	return traverse_with_callbacks(&resolved_paint, state, decycler, recurse_depth)
}

@(private)
traverse_v0_range :: proc(range: Range(int), instance: ^Colr_Instance, sink: ^Paint_Sink) -> Error {
	for layer_index in range.start ..< range.end {
		layer_glyph, palette_index, ok := colr_v0_layer(&instance.tables.colr, layer_index)
		if !ok {
			return .Malformed
		}
		paint_sink_fill_glyph(
			sink,
			font_types.Glyph_Id(layer_glyph),
			nil,
			Brush_Solid{palette_index = palette_index, alpha = 1.0},
		)
	}
	return .None
}
