package mln_third_party_skrifa

import "base:runtime"
import "core:sync"
import "mln:support"
import font_types "mln:third_party/font_types"

// Returns the largest width, if any.
unscaled_axis_metrics_max_width :: proc(self: ^Unscaled_Axis_Metrics) -> Maybe(i32) {
	if len(self.widths) == 0 {
		return nil
	}
	return self.widths[len(self.widths) - 1]
}

// Scaled metrics for a single axis.
//
// The zero value appends from `context.allocator`; `scale_style_metrics` makes
// both arrays on the caller's. Destroy with `scaled_axis_metrics_destroy`.
Scaled_Axis_Metrics :: struct {
	// The dimension of this axis.
	dim:           Dimension,
	// Font unit to 26.6 scale in the axis direction.
	scale:         i32,
	// 1/64 pixel delta in the axis direction.
	delta:         i32,
	widths:        Scaled_Widths, // Owned.
	// The scaled width metrics.
	width_metrics: Width_Metrics,
	blues:         Scaled_Blues, // Owned.
}

// Frees the widths and blues.
@(private)
scaled_axis_metrics_destroy :: proc(self: ^Scaled_Axis_Metrics) {
	delete(self.widths)
	delete(self.blues)
	self^ = {}
}

// Returns the associated style class.
unscaled_style_metrics_style_class :: proc(self: ^Unscaled_Style_Metrics) -> ^Style_Class {
	return &style_classes[self.class_ix]
}

// Creates a precomputed style metrics set containing all metrics
// required by the glyph map.
//
// Returns memory from `allocator`; free with
// `unscaled_style_metrics_set_destroy`.
@(private)
unscaled_style_metrics_set_precomputed :: proc(
	context_: ^Autohint_Context,
	shaper_mode: Shaper_Mode,
	style_map: ^Glyph_Style_Map,
	allocator := context.allocator,
) -> Unscaled_Style_Metrics_Set {
	shaper := shaper_make(context_, shaper_mode)
	metrics := make([dynamic]Unscaled_Style_Metrics, 0, int(style_map.metrics_count), allocator)
	it := glyph_style_map_metrics_styles(style_map)
	for style in glyph_style_map_metrics_styles_next(&it) {
		append(&metrics, compute_unscaled_style_metrics(&shaper, style, .Jit, allocator))
	}
	return metrics
}

// Creates an unscaled style metrics set where each entry will be
// initialized as needed.
//
// Returns memory from `allocator`, from which the set also stores the
// metrics it computes later, on any thread; free with
// `unscaled_style_metrics_set_destroy`.
@(private)
unscaled_style_metrics_set_lazy :: proc(
	style_map: ^Glyph_Style_Map,
	allocator := context.allocator,
) -> Unscaled_Style_Metrics_Set {
	metrics := make([dynamic]Maybe(Unscaled_Style_Metrics), int(style_map.metrics_count), allocator)
	return support.arc_create(
		Unscaled_Style_Metrics_Set_Lazy{metrics = metrics},
		unscaled_style_metrics_set_lazy_destroy,
		allocator,
	)
}

// Returns the unscaled style metrics for the given style map and glyph
// identifier.
//
// A lazy set computes missing metrics from `context_`, which it does not
// read otherwise.
//
// Returns a copy in memory from `allocator`; free with
// `unscaled_style_metrics_destroy`.
@(private)
unscaled_style_metrics_set_get :: proc(
	self: ^Unscaled_Style_Metrics_Set,
	context_: ^Autohint_Context,
	shaper_mode: Shaper_Mode,
	style_map: ^Glyph_Style_Map,
	glyph_id: font_types.Glyph_Id,
	allocator := context.allocator,
) -> (
	metrics: Unscaled_Style_Metrics,
	ok: bool,
) {
	style := glyph_style_map_style(style_map, glyph_id) or_return
	index := glyph_style_map_metrics_index(style_map, style) or_return
	switch &set in self {
	case [dynamic]Unscaled_Style_Metrics:
		if index < len(set) {
			return unscaled_style_metrics_clone(set[index], allocator), true
		}
	case ^Unscaled_Style_Metrics_Set_Lazy:
		return unscaled_style_metrics_set_lazy_get(set, context_, shaper_mode, style, index, allocator)
	}
	return {}, false
}

// The metrics at `index`, which are those of `style`.
@(private = "file")
unscaled_style_metrics_set_lazy_get :: proc(
	lazy: ^Unscaled_Style_Metrics_Set_Lazy,
	context_: ^Autohint_Context,
	shaper_mode: Shaper_Mode,
	style: Glyph_Style,
	index: int,
	allocator: runtime.Allocator,
) -> (
	metrics: Unscaled_Style_Metrics,
	ok: bool,
) {
	{
		sync.rw_mutex_shared_guard(&lazy.lock)
		if index >= len(lazy.metrics) {
			return {}, false
		}
		if entry, present := lazy.metrics[index].?; present {
			return unscaled_style_metrics_clone(entry, allocator), true
		}
	}
	// The lock can't be upgraded and contention is expected to be low, so let's
	// just race to compute the new metrics.
	style_class := glyph_style_class(style)
	if style_class == nil {
		return {}, false
	}
	shaper := shaper_make(context_, shaper_mode)
	metrics = compute_unscaled_style_metrics(&shaper, style_class, .Jit, allocator)
	// The set outlives the caller's memory: its copy is from its own
	// allocator.
	stored := Maybe(Unscaled_Style_Metrics)(unscaled_style_metrics_clone(metrics, lazy.arc.allocator))
	{
		sync.rw_mutex_guard(&lazy.lock)
		stored, lazy.metrics[index] = lazy.metrics[index], stored
	}
	// The metrics of a thread that won the race, freed outside the lock.
	if replaced, present := &stored.?; present {
		unscaled_style_metrics_destroy(replaced)
	}
	return metrics, true
}

// Scaled metrics for a single style and script.
//
// Destroy with `scaled_style_metrics_destroy`.
Scaled_Style_Metrics :: struct {
	// Multidimensional scaling factors and deltas.
	scale: Scale,
	// Per-dimension scaled metrics.
	axes:  [2]Scaled_Axis_Metrics, // Owned.
}

// Frees both axes.
@(private)
scaled_style_metrics_destroy :: proc(self: ^Scaled_Style_Metrics) {
	support.destroy_all(self.axes[:], scaled_axis_metrics_destroy)
	self^ = {}
}

// A scaled stem width.
Scaled_Width :: struct {
	// Width after applying scale.
	scaled: i32,
	// Grid-fitted width.
	fitted: i32,
}

@(private)
Scaled_Widths :: [dynamic]Scaled_Width

// Flags that define how scaling and hinting is applied.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aftypes.h#L115>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.h#L143>
Scale_Flags :: distinct bit_set[Scale_Flag;u32]

Scale_Flag :: enum u32 {
	// Stem width snapping.
	Horizontal_Snap,
	// Stem height snapping.
	Vertical_Snap,
	// Stem width/height adjustment.
	Stem_Adjust,
	// Monochrome rendering.
	Mono,
	// Disable horizontal hinting.
	No_Horizontal,
	// Disable vertical hinting.
	No_Vertical,
	// Disable advance hinting.
	No_Advance,
}

// Captures scaling parameters which may be modified during metrics computation.
Scale :: struct {
	// Flags that determine hinting functionality.
	flags:        Scale_Flags,
	// Font unit to 26.6 scale in the X direction.
	x_scale:      i32,
	// Font unit to 26.6 scale in the Y direction.
	y_scale:      i32,
	// In 1/64 device pixels.
	x_delta:      i32,
	// In 1/64 device pixels.
	y_delta:      i32,
	// Font size in pixels per em.
	size:         f32,
	// From the source font.
	units_per_em: i32,
}

// Create initial scaling parameters from metrics and hinting target.
scale_make :: proc(size: f32, units_per_em: i32, font_style: Style, target: Target, group: Script_Group) -> Scale {
	scale := i32(
		font_types.fixed_div(
			font_types.Fixed(support.saturating_cast(i32, size * 64)),
			font_types.Fixed(units_per_em),
		),
	)
	flags: Scale_Flags
	is_italic := font_style != Style_Normal{}
	is_mono := target == Target_Mono{}
	is_light := target_is_light(target) || target_preserve_linear_metrics(target)
	// Snap vertical stems for monochrome and horizontal LCD rendering.
	if is_mono || target_is_lcd(target) {
		flags |= {.Horizontal_Snap}
	}
	// Snap horizontal stems for monochrome and vertical LCD rendering.
	if is_mono || target_is_vertical_lcd(target) {
		flags |= {.Vertical_Snap}
	}
	// Adjust stems to full pixels unless in LCD or light modes.
	if !(target_is_lcd(target) || is_light) {
		flags |= {.Stem_Adjust}
	}
	if is_mono {
		flags |= {.Mono}
	}
	if group == .Default {
		// Disable horizontal hinting completely for LCD, light hinting
		// and italic fonts
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2674>
		if target_is_lcd(target) || is_light || is_italic {
			flags |= {.No_Horizontal}
		}
	} else {
		// CJK doesn't hint advances
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L1432>
		flags |= {.No_Advance}
	}
	return {x_scale = scale, y_scale = scale, size = size, units_per_em = units_per_em, flags = flags}
}

// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L59>
@(private)
sort_and_quantize_widths :: proc(widths: ^Unscaled_Widths, threshold: i32) {
	if len(widths) <= 1 {
		return
	}
	table := widths[:]
	support.sort_unstable(table)
	cur_ix := 0
	cur_val := table[cur_ix]
	last_ix := len(table) - 1
	ix := 1
	// Compute and use mean values for clusters not larger than
	// `threshold`.
	for ix < len(table) {
		if (table[ix] - cur_val) > threshold || ix == last_ix {
			sum: i32
			// Fix loop for end of array?
			if (table[ix] - cur_val <= threshold) && ix == last_ix {
				ix += 1
			}
			for &val in table[cur_ix:ix] {
				sum += val
				val = 0
			}
			table[cur_ix] = sum / i32(ix)
			if ix < last_ix {
				cur_ix = ix + 1
				cur_val = table[cur_ix]
			}
		}
		ix += 1
	}
	cur_ix = 1
	// Compress array to remove zero values
	for i in 1 ..< len(table) {
		if table[i] != 0 {
			table[cur_ix] = table[i]
			cur_ix += 1
		}
	}
	resize(widths, cur_ix)
}

// Fixed point helpers
//
// Note: lots of bit fiddling based fixed point math in the autohinter
// so we're opting out of using the strongly typed variants because they
// just add noise and reduce clarity.

@(private)
fixed_mul :: proc(a: i32, b: i32) -> i32 {
	return i32(font_types.fixed_mul(font_types.Fixed(a), font_types.Fixed(b)))
}

@(private)
fixed_div :: proc(a: i32, b: i32) -> i32 {
	return i32(font_types.fixed_div(font_types.Fixed(a), font_types.Fixed(b)))
}

@(private)
fixed_mul_div :: proc(a: i32, b: i32, c_: i32) -> i32 {
	return i32(font_types.fixed_mul_div(font_types.Fixed(a), font_types.Fixed(b), font_types.Fixed(c_)))
}

@(private)
pix_round :: proc(a: i32) -> i32 {
	return (a + 32) &~ 63
}

@(private)
pix_floor :: proc(a: i32) -> i32 {
	return a &~ 63
}
