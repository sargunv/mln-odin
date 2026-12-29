package mln_third_party_skrifa

import "core:mem"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Precomputes the full set of glyph styles for the font behind
// `context_`.
//
// Returns memory from `allocator`; free with `glyph_styles_destroy`.
@(private)
glyph_styles_from_context :: proc(context_: ^Autohint_Context, allocator := context.allocator) -> Glyph_Styles {
	shaper := shaper_make(context_, SHAPER_MODE)
	styles := glyph_style_map_make(autohint_context_glyph_count(context_), &shaper, allocator)
	return Glyph_Styles(support.arc_create(styles, glyph_style_map_destroy, allocator))
}

// Takes ownership of `styles`. Returns memory from `allocator`; free with
// `located_state_destroy`.
@(private = "file")
located_state_make :: proc(
	context_: ^Autohint_Context,
	styles: Glyph_Styles,
	lazy_metrics: bool,
	allocator := context.allocator,
) -> Located_State {
	metrics: Unscaled_Style_Metrics_Set
	if lazy_metrics {
		metrics = unscaled_style_metrics_set_lazy((^Glyph_Style_Map)(styles), allocator)
	} else {
		metrics = unscaled_style_metrics_set_precomputed(context_, SHAPER_MODE, (^Glyph_Style_Map)(styles), allocator)
	}
	return {
		styles = styles,
		metrics = metrics,
		is_fixed_width = autohint_context_is_fixed_pitch(context_),
		style = autohint_context_style(context_),
	}
}

// Returns the state of `font` at its location, measured from
// `outlines`.
//
// The state is computed once and stored with the font, so every scaler
// that draws the font from the same sources shares one copy. One copy is
// kept for each combination of base source and `VARC` that a scaler
// draws from.
//
// The metrics are measured from outlines at the location, so a variable
// font keeps one copy per location. A font without variations has only
// its default location, so it keeps a single copy. The glyph styles are
// the same at every location because style coverage reads the
// substitutions for all locations. A font at a non-default location takes
// them from the default location's copy instead of computing its own.
//
// The result is a new strong reference; release it with `support.arc_release`.
// The state comes from `allocator`, which must outlive the font, as the font
// keeps it.
@(private)
located_state_of_outlines :: proc(
	font: ^read_fonts.Font,
	outlines: read_fonts.Outline_Glyphs,
	allocator := context.allocator,
) -> ^Located_State {
	Env :: struct {
		font:      ^read_fonts.Font,
		outlines:  read_fonts.Outline_Glyphs,
		key:       Source_Key,
		allocator: mem.Allocator,
	}
	outlines := outlines
	env := Env{font, outlines, source_key_of(&outlines), allocator}
	build :: proc(e: ^Env) -> ^Located_State {
		cx := font_context_make(e.font, e.outlines)
		styles: Glyph_Styles
		if len(read_fonts.font_normalized_coords(e.font)) == 0 {
			styles = glyph_styles_from_context(&cx.autohint_context, e.allocator)
		} else {
			default := read_fonts.font_default_instance(e.font)
			defer read_fonts.font_destroy(&default)
			default_outlines := read_fonts.font_outline_glyphs_with(&default, source_key_order(e.key))
			default_state := located_state_of_outlines(&default, default_outlines, e.allocator)
			defer support.arc_release(default_state)
			styles = glyph_styles_clone(default_state.styles)
		}
		state := located_state_make(&cx.autohint_context, styles, true, e.allocator)
		return support.arc_create(state, located_state_destroy, e.allocator)
	}
	data := read_fonts._get_or_init_scaling_data(font, proc(allocator: mem.Allocator) -> support.Erased {
			return support.erased_make(Scaling_Data{}, scaling_data_destroy, allocator)
		}, allocator)
	if scaling_data, ok := support.erased_get(data, Scaling_Data); ok {
		return support.arc_clone(once_get_or_init(&scaling_data.autohint[env.key], build, &env)^)
	}
	// Something else than this package filled the slot, so this state is
	// this scaler's alone.
	return build(&env)
}

// The base sources, in the order of the keys. nil is no base source.
@(private = "file", rodata)
source_key_bases := [5]Maybe(read_fonts.Glyph_Source) {
	nil,
	read_fonts.Glyph_Source.Glyf,
	read_fonts.Glyph_Source.Cff2,
	read_fonts.Glyph_Source.Cff,
	read_fonts.Glyph_Source.Type1,
}

// The number of source keys: each base source, with and without `VARC`.
@(private)
SOURCE_KEY_COUNT :: len(source_key_bases) * 2

@(private = "file")
source_key_of :: proc(outlines: ^read_fonts.Outline_Glyphs) -> Source_Key {
	base := 0
	if source, ok := read_fonts.outline_glyphs_underlying_source(outlines); ok {
		switch source {
		case .Glyf:
			base = 1
		case .Cff2:
			base = 2
		case .Cff:
			base = 3
		case .Type1:
			base = 4
		case .Varc:
			base = 0
		}
	}
	varc := read_fonts.outline_glyphs_source(outlines) == .Varc
	return Source_Key(base * 2 + int(varc))
}

// Returns an order that resolves to the same sources.
@(private = "file")
source_key_order :: proc(self: Source_Key) -> read_fonts.Glyph_Source_Order {
	sources: [2]read_fonts.Glyph_Source
	count := 0
	if self % 2 == 1 {
		sources[count] = .Varc
		count += 1
	}
	if base, ok := source_key_bases[self / 2].?; ok {
		sources[count] = base
		count += 1
	}
	return read_fonts.glyph_source_order_make(sources[:count])
}

// Draws the glyph at `size`, hinted, into `pen`, and returns its adjusted
// metrics.
//
// `context_` reads the font of the instance's state, at its location.
@(private)
instance_draw :: proc(
	self: ^Instance,
	context_: ^Autohint_Context,
	size: Size,
	glyph_id: font_types.Glyph_Id,
	path_style: Path_Style,
	pen: ^read_fonts.Path_Sink,
) -> (
	metrics: Adjusted_Metrics,
	err: Draw_Error,
) {
	state := self.state
	style, has_style := glyph_style_map_style((^Glyph_Style_Map)(state.styles), glyph_id)
	if !has_style {
		return {}, Draw_Error_Glyph_Not_Found(glyph_id)
	}
	unscaled_metrics, has_metrics := unscaled_style_metrics_set_get(
		&state.metrics,
		context_,
		SHAPER_MODE,
		(^Glyph_Style_Map)(state.styles),
		glyph_id,
		context.temp_allocator,
	)
	if !has_metrics {
		return {}, Draw_Error_Glyph_Not_Found(glyph_id)
	}
	defer unscaled_style_metrics_destroy(&unscaled_metrics)
	outline := outline_default(context.temp_allocator)
	defer outline_destroy(&outline)
	has_overlaps, has_outline, fill_err := autohint_context_fill_outline(context_, glyph_id, &outline, .Jit)
	if !has_outline {
		return {}, Draw_Error_Glyph_Not_Found(glyph_id)
	}
	if fill_err != nil {
		return {}, fill_err
	}
	units_per_em := outline.units_per_em
	scale := scale_make(
		size.? or_else f32(units_per_em),
		units_per_em,
		state.style,
		self.target,
		unscaled_style_metrics_style_class(&unscaled_metrics).script.group,
	)
	hinted_metrics := hint_outline(&outline, &unscaled_metrics, &scale, style)
	h_advance := outline.advance
	pp1x: i32
	pp2x := fixed_mul(h_advance, hinted_metrics.x_scale)
	is_light := target_is_light(self.target) || target_preserve_linear_metrics(self.target)
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afloader.c#L422>
	if edge_metrics, ok := hinted_metrics.edge_metrics.?; ok && !is_light && .No_Advance not_in scale.flags {
		old_rsb := pp2x - edge_metrics.right_opos
		old_lsb := edge_metrics.left_opos
		new_lsb := edge_metrics.left_pos
		pp1x_uh := new_lsb - old_lsb
		pp2x_uh := edge_metrics.right_pos + old_rsb
		if old_lsb < 24 {
			pp1x_uh -= 8
		}
		if old_rsb < 24 {
			pp2x_uh += 8
		}
		pp1x = pix_round(pp1x_uh)
		pp2x = pix_round(pp2x_uh)
		if pp1x >= new_lsb && old_lsb > 0 {
			pp1x -= 64
		}
		if pp2x <= edge_metrics.right_pos && old_rsb > 0 {
			pp2x += 64
		}
	} else {
		pp2x = pix_round(pp2x)
	}
	if pp1x != 0 {
		for &point in outline.points {
			point.x -= pp1x
		}
	}
	advance: i32
	if !is_light &&
	   (state.is_fixed_width || (unscaled_metrics.digits_have_same_width && glyph_style_is_digit(style))) {
		advance = fixed_mul(h_advance, scale.x_scale)
	} else if h_advance != 0 {
		advance = pp2x - pp1x
	}
	outline_to_path(&outline, path_style, pen) or_return
	metrics = {
		has_overlaps  = has_overlaps,
		advance_width = font_types.f26_dot6_to_f32(font_types.F26_Dot6(pix_round(advance))),
	}
	return metrics, nil
}
