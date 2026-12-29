package mln_builtins

import "core:math"
import mln_style "mln:style"
import "mln:support"

// Shared color-ramp evaluation and invalidation helpers for layers whose
// paint properties sample a 1D color ramp (`heatmap`, `line`, `color-relief`).

// The texels of a color ramp that blends between its colors.
@(private)
BLENDED_RAMP_WIDTH :: u32(256)

// Writes `color`, premultiplied, into the four bytes of `texel`, each channel
// rounded down.
@(private = "file")
color_ramp_write_texel :: proc(texel: []u8, color: mln_style.Color) {
	for channel, i in mln_style.color_to_premultiplied(color) {
		texel[i] = support.saturating_cast(u8, math.floor(channel * 255.0))
	}
}

// A row of `width` texels of `color_value`, a `line-gradient` or
// `heatmap-color` ramp, whose texel `i` holds the color at `i / width`; `ok` is
// false where the ramp is undefined. `global_state` may be nil. Returns memory
// from `allocator`; free it with `mln_style.bitmap_image_destroy`.
@(private, require_results)
color_ramp_image :: proc(
	color_value: ^mln_style.Color_Ramp_Property_Value,
	width: u32,
	global_state: ^mln_style.Global_State_Map,
	camera: Maybe(mln_style.Camera_Context),
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	if mln_style.color_ramp_property_value_is_undefined(color_value) {
		return {}, false
	}
	image = mln_style.bitmap_image_make(mln_style.Premultiplied, {width, 1}, allocator)
	for i in 0 ..< int(width) {
		color := mln_style.color_ramp_property_value_evaluate_ramp_with_camera(
			color_value,
			f64(i) / f64(width),
			global_state,
			camera,
		)
		color_ramp_write_texel(image.data[4 * i:4 * i + 4], color)
	}
	return image, true
}

// Rows of `width` texels of `color_value`, a `line-gradient` ramp: one row for
// each part of a line in `rows`, from and to a fraction of the line's length,
// whose texel `i` holds the color `i / (width - 1)` of the way along that part.
// Its first and last texels hold the colors at the part's ends, so the tiles on
// either side of a part's end agree there. `ok` is false where the ramp is
// undefined. `global_state` may be nil. Returns memory from `allocator`; free
// it with `mln_style.bitmap_image_destroy`.
@(private, require_results)
color_ramp_rows :: proc(
	color_value: ^mln_style.Color_Ramp_Property_Value,
	width: u32,
	rows: [][2]f64,
	global_state: ^mln_style.Global_State_Map,
	camera: Maybe(mln_style.Camera_Context),
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	if mln_style.color_ramp_property_value_is_undefined(color_value) {
		return {}, false
	}
	height := support.try_int_cast(u32, len(rows)) or_return
	image = mln_style.bitmap_image_make(mln_style.Premultiplied, {width, height}, allocator)
	for range, row in rows {
		start, end := range[0], range[1]
		texels := image.data[row * int(width) * 4:]
		for i in 0 ..< int(width) {
			progress := start + (end - start) * f64(i) / f64(width - 1)
			color := mln_style.color_ramp_property_value_evaluate_ramp_with_camera(
				color_value,
				progress,
				global_state,
				camera,
			)
			color_ramp_write_texel(texels[4 * i:4 * i + 4], color)
		}
	}
	return image, true
}

// Tracks the global-state and camera snapshots last used to build a layer's
// color ramp and reports when an evaluation invalidates the cached ramp.
//
// Free it with `color_ramp_state_destroy`.
@(private)
Color_Ramp_State :: struct {
	global_state: ^mln_style.Shared_Global_State_Map, // Strong. May be nil.
	camera:       Maybe(mln_style.Camera_Context),
}

@(private)
color_ramp_state_destroy :: proc(self: ^Color_Ramp_State) {
	support.arc_release(self.global_state)
	self^ = {}
}

// Updates the tracked snapshots for `parameters` and returns whether the
// cached ramp for `ramp_value` needs to be rebuilt.
//
// A new or changed layer always needs a new ramp; otherwise only a change
// to a global-state key, camera input, or host-dependent function that
// `ramp_value` reads invalidates it.
@(private)
color_ramp_state_update :: proc(
	self: ^Color_Ramp_State,
	ramp_value: ^mln_style.Color_Ramp_Property_Value,
	parameters: ^mln_style.Property_Evaluation_Parameters,
) -> bool {
	// The set of a shared one, or nil.
	refs :: proc(shared: ^mln_style.Shared_Sorted_Set(string)) -> ^mln_style.Sorted_Set(string) {
		return &shared.sorted_set if shared != nil else nil
	}

	global_state_differs := self.global_state != parameters.global_state
	deps := mln_style.color_ramp_property_value_dependencies(ramp_value)
	ramp_affected :=
		parameters.layer_changed ||
		(global_state_differs &&
				.Global_State in deps &&
				mln_style.global_state_refs_intersect(
					mln_style.color_ramp_property_value_global_state_refs(ramp_value),
					refs(parameters.changed_global_state_keys),
				)) ||
		(parameters.camera_changed && .Camera in deps) ||
		(parameters.host_changed &&
				.Host in deps &&
				mln_style.host_function_refs_intersect(
					mln_style.color_ramp_property_value_host_function_refs(ramp_value),
					refs(parameters.invalidated_host_functions),
				))
	previous := self.global_state
	self.global_state = support.arc_clone(parameters.global_state)
	support.arc_release(previous)
	self.camera = parameters.camera
	return ramp_affected
}

// The global-state snapshot to evaluate the color ramp against, or nil.
// Borrowed: valid until `self` changes.
@(private, require_results)
color_ramp_state_global_state :: proc(self: ^Color_Ramp_State) -> ^mln_style.Global_State_Map {
	return &self.global_state.global_state_map if self.global_state != nil else nil
}
