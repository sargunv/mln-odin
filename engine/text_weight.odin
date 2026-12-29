package mln_engine

@(require) import "mln:support" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper

// The weight, style and variation coordinates the map draws a variable font at.

// The weight the map shapes and draws a variable font at: regular, within
// the range of the font's `wght` axis. Every label that a font draws comes
// out at this one weight, so a font whose default instance is far from
// regular (the variable Noto Sans CJK defaults to Thin, 100) still draws as
// body text. A device font loads at its face's `weight` instead
// (`font_face_device`).
@(private)
REGULAR_WEIGHT :: f32(400.0)

when FEATURE_FONT_FACE_SHAPER {
	// A coordinate on an OpenType variation axis (`tag`, such as `wght`, and
	// its finite value).
	@(private)
	Variation :: struct {
		tag:   [4]u8,
		value: f32,
	}

	// A variation coordinate on `tag` at `value`; `ok` is false when
	// `value` isn't finite.
	@(private, require_results)
	variation_make :: proc(tag: [4]u8, value: f32) -> (variation: Variation, ok: bool) {
		if !support.is_finite(value) {
			return
		}
		return {tag = tag, value = value}, true
	}

	// `weight` within the axis; `ok` is false for an inverted weight range, which is
	// unusable, just like a missing axis.
	@(private, require_results)
	within_axis :: proc(weight, min_, max_: f32) -> (clamped: f32, ok: bool) {
		if !(min_ <= max_) {
			return
		}
		return support.clamp_nan(weight, min_, max_), true
	}

	// The OpenType `ital` coordinate for italic text (`1` is fully italic).
	@(private = "file")
	ITALIC_VALUE :: f32(1.0)

	// The OpenType `slnt` coordinate for italic text when a font has no `ital`
	// axis: CSS Fonts 4's default 14° oblique angle, negative because OpenType
	// measures slant counter-clockwise from upright.
	@(private = "file")
	SLANT_ANGLE :: f32(-14.0)

	// `font` at `weight`, clamped to its `wght` axis: `font` itself when it has
	// no such axis or that is its default. Only the tests draw a font at a weight
	// without explicit variations.
	//
	// The arguments and the result are as `with_variations`'s.
	@(private, require_results)
	at_weight :: proc(font: read_fonts.Font, weight: f32, allocator := context.allocator) -> read_fonts.Font {
		return with_variations(font, weight, false, {}, allocator)
	}

	// `font` at `variations`, plus `weight` on its `wght` axis when `variations`
	// doesn't set `wght`, and `ital` (else `slnt`) when `italic` is asked for and
	// `variations` sets neither: `font` itself when every requested axis is
	// missing, inverted, or already at its default.
	//
	// Takes ownership of `font`. An instance comes from `allocator`; free the
	// result with `read_fonts.font_destroy`.
	@(private, require_results)
	with_variations :: proc(
		font: read_fonts.Font,
		weight: f32,
		italic: bool,
		variations: []Variation,
		allocator := context.allocator,
	) -> read_fonts.Font {
		WGHT :: font_types.Tag{'w', 'g', 'h', 't'}
		ITAL :: font_types.Tag{'i', 't', 'a', 'l'}
		SLNT :: font_types.Tag{'s', 'l', 'n', 't'}
		Settings_Setting :: struct {
			tag:         font_types.Tag,
			setting:     f32,
			non_default: bool,
		}
		font := font
		settings := make([dynamic]Settings_Setting, context.temp_allocator)
		axes := read_fonts.font_axes(&font)
		apply :: proc(
			settings: ^[dynamic]Settings_Setting,
			axes: read_fonts.Axes,
			tag: font_types.Tag,
			value: f32,
		) -> bool {
			axis := read_fonts.axes_get_by_tag(axes, tag) or_return
			clamped := within_axis(value, read_fonts.axis_min_value(&axis), read_fonts.axis_max_value(&axis)) or_return
			non_default := clamped != read_fonts.axis_default_value(&axis)
			for &existing in settings {
				if existing.tag == tag {
					existing = {tag, clamped, non_default}
					return true
				}
			}
			append(settings, Settings_Setting{tag, clamped, non_default})
			return true
		}
		sets_wght, sets_slant := false, false
		for variation in variations {
			tag := font_types.Tag(variation.tag)
			apply(&settings, axes, tag, variation.value)
			sets_wght ||= tag == WGHT
			sets_slant ||= tag == ITAL || tag == SLNT
		}
		if !sets_wght {
			apply(&settings, axes, WGHT, weight)
		}
		if italic && !sets_slant && !apply(&settings, axes, ITAL, ITALIC_VALUE) {
			apply(&settings, axes, SLNT, SLANT_ANGLE)
		}
		non_default := false
		values := make([]read_fonts.Variation, len(settings), context.temp_allocator)
		for setting, i in settings {
			non_default ||= setting.non_default
			values[i] = {
				tag   = setting.tag,
				value = setting.setting,
			}
		}
		if !non_default {
			return font
		}
		defer read_fonts.font_destroy(&font)
		return read_fonts.instance_builder_build(
			read_fonts.instance_builder_variations(read_fonts.font_instance_builder(&font, allocator), values),
		)
	}

	when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
		// `weight` clamped to `font`'s `wght` axis, as `at_weight` draws it, or
		// nil when it has no such axis.
		@(private, require_results)
		on_axis :: proc(font: ^read_fonts.Font, weight: f32) -> Maybe(f32) {
			axis, ok := read_fonts.axes_get_by_tag(read_fonts.font_axes(font), {'w', 'g', 'h', 't'})
			if !ok {
				return nil
			}
			position, usable := within_axis(weight, read_fonts.axis_min_value(&axis), read_fonts.axis_max_value(&axis))
			return position if usable else nil
		}
	}
}
