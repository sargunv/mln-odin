package mln_builtins

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The colors of a `fill-extrusion-color` that reads `["elevation"]`, the
// height above the ground: each extrusion's colors at heights a step apart,
// from the ground to its top, which its fragments read at their own height
// from a texture of the bucket's.
//
// An extrusion's colors are a run of the texture's texels, as many pairs as
// it has steps: its colors at the two zooms its tile's values interpolate
// between, side by side. The texture's rows follow on from each other, so a
// run may continue from the end of one row to the start of the next.
// Extrusions whose colors read the same values of their features share a
// run, so a color that reads no feature property has a single run.

// The define of the programs' variants that color extrusions by elevation.
@(private)
ELEVATION_COLOR_DEFINE :: "ELEVATION_COLOR"

// The steps a meter of an extrusion's colors has. The shaders read them at
// this many a meter.
@(private = "file")
STEPS_PER_METER :: f32(4.0)

// The texels of a row of the texture.
@(private = "file")
ROW_TEXELS :: int(1024)

// The most texels of the texture, in rows that every GPU can make. A run
// that would go past them ends where they do, so that the extrusion's
// upper colors are those at the run's top.
@(private = "file")
MAX_TEXELS :: ROW_TEXELS * 2048

// The alpha of a texel whose color blends into the next step's. Extrusions
// ignore their colors' alpha, so the alpha of any other texel says where in
// the step its color gives way to the next step's without blending, in
// 254ths of the step: where a `step` expression changes color.
@(private = "file")
BLENDS :: u8(255)

// A run of texels: where it starts, and how many steps it has.
@(private = "file")
Run :: struct {
	start: u32,
	steps: u32,
}

// The colors of a `fill-extrusion-color` that reads `["elevation"]`, of the
// extrusions of a bucket.
//
// Free it with `elevation_colors_destroy`.
// derive(Wire)
@(private)
Elevation_Colors :: struct {
	expression:  mln_style.Property_Expression(mln_style.Color), // Owned, from `allocator`.
	default:     mln_style.Color,
	// The tile's zoom.
	zoom:        f32,
	// The zooms that the colors interpolate between, the same twice for a
	// color that doesn't read the zoom.
	zooms:       mln_style.Range(f32),
	vertex_data: mln_engine.Interleaved_Vertex_Data,
	// The texels of the runs, premultiplied RGB and the alpha of `BLENDS`,
	// in their order.
	texels:      [dynamic]u8, // Owned.
	// The feature properties the color reads, if they are all it reads of
	// a feature (`mln_style.feature_property_keys`): features with the same values
	// of them share a run.
	keys:        Maybe([]string) `wire:"skip"`, // Owned, with its strings: from `allocator`.
	// The run of each of those values, by the values.
	shared:      mln_style.Sorted_Map(string, Run) `wire:"skip"`, // Owned, with its keys.
	allocator:   runtime.Allocator, // the expression's
}

// Frees a key of `Elevation_Colors.shared`.
@(private = "file")
destroy_key :: proc(key: ^string) {
	delete(key^)
}

@(private = "file")
clone_key :: proc(key: ^string, allocator: runtime.Allocator) -> string {
	return strings.clone(key^, allocator)
}

// Colors of no feature, which the generated `elevation_colors_read` starts
// from. Their lists grow in memory from `allocator`. Free it with
// `elevation_colors_destroy`.
@(private, require_results)
elevation_colors_default :: proc(allocator := context.allocator) -> Elevation_Colors {
	return {
		texels = make([dynamic]u8, allocator),
		shared = mln_style.sorted_map_make(string, Run, destroy_key, nil, allocator = allocator),
		allocator = allocator,
	}
}

// The colors of `expression`, of a tile at `zoom`, with `default`
// where it gives none.
//
// Takes ownership of `expression`, whose memory is from `allocator`. Returns
// memory from `allocator`; free it with `elevation_colors_destroy`.
@(private = "file", require_results)
elevation_colors_make :: proc(
	expression: mln_style.Property_Expression(mln_style.Color),
	default: mln_style.Color,
	zoom: f32,
	allocator := context.allocator,
) -> Elevation_Colors {
	expression := expression
	zoom_constant := expression.base.is_zoom_constant
	zooms := mln_style.Range(f32) {
		min = zoom,
		max = zoom if zoom_constant else zoom + 1.0,
	}
	keys, keyed := mln_style.feature_property_keys(&expression.base.expression.expr, allocator)
	colors := elevation_colors_default(allocator)
	colors.keys = keys if keyed else nil
	colors.expression = expression
	colors.default = default
	colors.zoom = zoom
	colors.zooms = zooms
	colors.vertex_data = mln_engine.Interleaved_Vertex_Data_Uninitialized{}
	return colors
}

// Returns memory from `allocator`; free it with `elevation_colors_destroy`.
@(private, require_results)
elevation_colors_clone :: proc(self: ^Elevation_Colors, allocator := context.allocator) -> Elevation_Colors {
	clone := self^
	clone.expression = mln_style.property_expression_clone(&self.expression, allocator)
	clone.texels = slice.clone_to_dynamic(self.texels[:], allocator)
	if keys, ok := self.keys.?; ok {
		clone_keys := make([]string, len(keys), allocator)
		for key, i in keys {
			clone_keys[i] = strings.clone(key, allocator)
		}
		clone.keys = clone_keys
	}
	clone.shared = mln_style.sorted_map_clone(&self.shared, clone_key, allocator = allocator)
	clone.allocator = allocator
	return clone
}

@(private)
elevation_colors_destroy :: proc(self: ^Elevation_Colors) {
	mln_style.property_expression_destroy(&self.expression, self.allocator)
	delete(self.texels)
	if keys, ok := self.keys.?; ok {
		for key in keys {
			delete(key, self.allocator)
		}
		delete(keys, self.allocator)
	}
	mln_style.sorted_map_destroy(&self.shared)
	self^ = {}
}

// The colors of a run and what they are evaluated with, `context_` but for its
// zoom and elevation, and the step that `step_color` is a fraction of.
@(private = "file")
Step_Colors :: struct {
	colors:   ^Elevation_Colors, // Borrowed: valid until the run's texels are made.
	context_: mln_style.Evaluation_Context, // What it points at is borrowed as `colors` is.
	step:     u32,
}

// The color at `fraction` of the step.
@(private = "file", require_results)
step_color :: proc(self: ^Step_Colors, fraction: f32) -> mln_style.Color {
	self.context_.elevation = (f32(self.step) + fraction) / STEPS_PER_METER
	return mln_style.property_expression_evaluate(&self.colors.expression, &self.context_, self.colors.default)
}

// The texel of the step `step` at `zoom`.
@(private = "file", require_results)
step_texel :: proc(self: ^Step_Colors, zoom: f32, step: u32) -> [4]u8 {
	self.context_.zoom = f64(zoom)
	self.step = step
	here, next := step_color(self, 0.0), step_color(self, 1.0)
	texel_ := texel(here)
	texel_.a = change(self, here, next)
	return texel_
}

// The texels of the steps `steps` of a run of `feature`'s colors, with
// `inputs`. Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
elevation_colors_run_texels :: proc(
	self: ^Elevation_Colors,
	feature: ^mln_style.Geometry_Tile_Feature,
	steps: support.Range(u32),
	inputs: ^mln_style.Evaluation_Context,
	allocator := context.allocator,
) -> []u8 {
	zoom_constant := self.zooms.min == self.zooms.max
	texels := make([dynamic]u8, 0, 8 * int(steps.end - steps.start), allocator)
	step_colors := Step_Colors {
		colors   = self,
		context_ = inputs^,
	}
	step_colors.context_.feature = feature
	for step in steps.start ..< steps.end {
		// The messages of a color that fails to evaluate.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		min_ := step_texel(&step_colors, self.zooms.min, step)
		max_ := min_ if zoom_constant else step_texel(&step_colors, self.zooms.max, step)
		append(&texels, ..min_[:])
		append(&texels, ..max_[:])
	}
	return texels[:]
}

// `steps` more steps, or as many as the texture has room for.
@(private = "file", require_results)
elevation_colors_room :: proc(self: ^Elevation_Colors, steps: u32) -> u32 {
	free := max(MAX_TEXELS - len(self.texels) / 4, 0) / 2
	return min(steps, u32(free))
}

// `feature`'s values of `keys` as text, the same for features with the same
// values. In temp memory.
@(private = "file", require_results)
values_key :: proc(keys: []string, feature: ^mln_style.Geometry_Tile_Feature) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for key, i in keys {
		if i != 0 {
			strings.write_string(&b, ", ")
		}
		if value, ok := mln_style.geometry_tile_feature_value(feature, key, context.temp_allocator); ok {
			strings.write_string(&b, "Some(")
			mln_style.feature_value_debug_format(&b, &value)
			strings.write_byte(&b, ')')
		} else {
			strings.write_string(&b, "None")
		}
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// Adds the colors of `feature`, whose extrusion is `top` meters high,
// for its row `row` of `buffer`, with `inputs`.
@(private = "file")
elevation_colors_add_feature :: proc(
	self: ^Elevation_Colors,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	row: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	top: f32,
	inputs: ^mln_style.Evaluation_Context,
) {
	offset, placed := mln_engine.interleaved_vertex_data_offset(self.vertex_data)
	if !placed {
		return
	}
	// A step past the top, which the top blends toward.
	most := f32(MAX_TEXELS / 2) / STEPS_PER_METER
	steps := support.saturating_cast(u32, support.clamp_nan(top, 0.0, most) * STEPS_PER_METER) + 2
	keys, keyed := self.keys.?
	key := values_key(keys, feature) if keyed else ""
	shared: Run
	is_shared := false
	if keyed {
		if found, ok := mln_style.sorted_map_get(&self.shared, key); ok {
			shared, is_shared = found^, true
		}
	}
	run: Run
	if is_shared && shared.steps >= steps {
		run = shared
	} else if is_shared && int(shared.start) + 2 * int(shared.steps) == len(self.texels) / 4 {
		// The last run grows in place.
		grown := shared.steps + elevation_colors_room(self, steps - shared.steps)
		more := elevation_colors_run_texels(self, feature, {shared.steps, grown}, inputs)
		defer delete(more, context.allocator)
		append(&self.texels, ..more)
		run = {
			start = shared.start,
			steps = grown,
		}
	} else {
		// Another shared run takes twice the steps of the one it
		// replaces, so that taller extrusions seldom need another.
		room := elevation_colors_room(self, max(steps, 2 * shared.steps) if is_shared else steps)
		start := u32(len(self.texels) / 4)
		texels := elevation_colors_run_texels(self, feature, {0, room}, inputs)
		defer delete(texels, context.allocator)
		append(&self.texels, ..texels)
		// Past the texture's texels, the first run's colors.
		run = {start = 0, steps = 1} if room == 0 else {start = start, steps = room}
	}
	if keyed {
		mln_style.sorted_map_insert(&self.shared, strings.clone(key, self.shared.allocator), run)
	}
	value := [2]f32{f32(run.start), f32(run.steps)}
	mln_engine.interleaved_vertex_buffer_fill(buffer, {row, row + 1}, offset, slice.to_bytes(value[:]))
}

// The texture of the runs, for draws of the variants that color by
// elevation (`ELEVATION_COLOR_DEFINE`). Free it with
// `mln_engine.store_shared_destroy`.
@(private, require_results)
elevation_colors_texture :: proc(self: ^Elevation_Colors, res: ^mln_engine.Resources) -> mln_engine.Texture {
	texels := max(len(self.texels) / 4, 1)
	width := min(texels, ROW_TEXELS)
	height := support.div_ceil(texels, ROW_TEXELS)
	data := make([dynamic]u8, 0, 4 * width * height)
	append(&data, ..self.texels[:])
	resize(&data, 4 * width * height)
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {u32(width), u32(height)},
		data = data,
	}
	sampler := mln_gfx.SAMPLER_STATE_DEFAULT
	sampler.filter = .Nearest
	sampler.wrap_u = .Clamp
	sampler.wrap_v = .Clamp
	return mln_engine.resources_image_texture(res, mln_style.shared_premultiplied_image_create(image), sampler)
}

// The premultiplied RGBA texel of `color`.
@(private = "file", require_results)
texel :: proc(color: mln_style.Color) -> [4]u8 {
	texel: [4]u8
	for c, i in mln_style.color_to_premultiplied(color) {
		texel[i] = support.saturating_cast(u8, support.round(c * 255.0))
	}
	return texel
}

// The alpha of the texel of a step whose color is `here` and the next
// step's `next`, of the colors of `step` in between: `BLENDS` where the color
// halfway is about the blend of the two, or else where it changes from nearer
// `here` to nearer `next`.
@(private = "file", require_results)
change :: proc(step: ^Step_Colors, here: mln_style.Color, next: mln_style.Color) -> u8 {
	rgb :: proc(color: mln_style.Color) -> [3]f32 {
		return mln_style.color_to_premultiplied(color).rgb
	}
	distance :: proc(a, b: [3]f32) -> f32 {
		greatest: f32
		for i in 0 ..< 3 {
			greatest = support.max_num(greatest, abs(a[i] - b[i]))
		}
		return greatest
	}
	here, next := rgb(here), rgb(next)
	span := distance(here, next)
	if span < f32(1.0) / f32(255.0) {
		return BLENDS
	}
	blend: [3]f32
	for i in 0 ..< 3 {
		blend[i] = support.midpoint(here[i], next[i])
	}
	if distance(rgb(step_color(step, 0.5)), blend) < span / 4.0 {
		return BLENDS
	}
	// Where the color changes: past `below`, up to `above`.
	below, above := f32(0.0), f32(1.0)
	for _ in 0 ..< 8 {
		fraction := support.midpoint(below, above)
		color := rgb(step_color(step, fraction))
		if distance(color, here) <= distance(color, next) {
			below = fraction
		} else {
			above = fraction
		}
	}
	// Down to a 254th, so that the color at the change is `next`'s, and at
	// least one, since the color at the step is `here`.
	return support.saturating_cast(u8, support.clamp_nan(support.floor(below * 254.0), 1.0, 254.0))
}

// The highest that an extrusion of `feature` in `layer` stands in a tile at
// `zoom`, which draws from it up to the next zoom, in meters, with the
// tile's `inputs`: of its value as laid out, and of the value
// it has at any zoom in between, which a height that reads only the zoom
// has at the frame's. That value is highest at either zoom or at a stop of
// its zoom curve between them.
@(private = "file", require_results)
top :: proc(
	layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
	feature: ^mln_style.Geometry_Tile_Feature,
	zoom: f32,
	inputs: ^mln_style.Evaluation_Context,
) -> f32 {
	context_ := inputs^
	context_.feature = feature
	laid_out :: proc(
		layer: ^mln_engine.Evaluated_Layer(mln_style.Fill_Extrusion),
		context_: ^mln_style.Evaluation_Context,
		zoom: f32,
	) -> f32 {
		context_.zoom = f64(zoom)
		return mln_style.evaluated_evaluate(&layer.paint.fill_extrusion_height, context_)
	}
	highest := laid_out(layer, &context_, zoom)
	highest = support.max_num(highest, laid_out(layer, &context_, zoom + 1.0))
	switch &height in layer.style.paint.fill_extrusion_height.value {
	case mln_style.Property_Value_Undefined:
	case f32:
		highest = support.max_num(highest, height)
	case mln_style.Property_Expression(f32):
		for end in ([2]f32{zoom, zoom + 1.0}) {
			context_.zoom = f64(end)
			highest = support.max_num(highest, mln_style.property_expression_evaluate(&height, &context_, 0.0))
		}
		stops := mln_style.property_expression_base_zoom_stops(&height.base)
		defer delete(stops, context.allocator)
		for stop_ in stops {
			stop := f32(stop_)
			if zoom <= stop && stop < zoom + 1.0 {
				context_.zoom = f64(stop)
				highest = support.max_num(highest, mln_style.property_expression_evaluate(&height, &context_, 0.0))
			}
		}
	}
	return highest
}

// The binder of `fill-extrusion-color`: a plain one, or one of the colors
// of an expression that reads `["elevation"]`. Feature state doesn't change
// the colors by elevation, which are of the features as they are laid out.
//
// The interface is a field beside the variants, as the generated code of
// `Fill_Extrusion_Binders` reads it. The variants know their allocators. Free
// it with `fill_extrusion_color_binder_destroy`.
// derive(Wire)
@(private)
Fill_Extrusion_Color_Binder :: struct {
	paint_property_binder_base: mln_engine.Paint_Property_Binder_Base `wire:"skip"`, // set by `fill_extrusion_color_binder_default`
	variant:                    union #no_nil {
		mln_engine.Paint_Property_Binder(mln_style.Color), // Owned.
		Elevation_Colors, // Owned.
	} `wire:"with=fill_extrusion_color_binder_variant"`,
}

// A plain binder of nothing, which owns nothing. The generated
// `fill_extrusion_color_binder_read` starts from it, since the interface
// doesn't cross the wire.
@(private, require_results)
fill_extrusion_color_binder_default :: proc() -> Fill_Extrusion_Color_Binder {
	return {paint_property_binder_base = {vtable = &fill_extrusion_color_binder_vtable}}
}

// Returns memory from `allocator`; free it with
// `fill_extrusion_color_binder_destroy`.
@(private, require_results)
fill_extrusion_color_binder_clone :: proc(
	self: ^Fill_Extrusion_Color_Binder,
	allocator := context.allocator,
) -> Fill_Extrusion_Color_Binder {
	clone := fill_extrusion_color_binder_default()
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		clone.variant = mln_engine.paint_property_binder_clone(&binder, allocator)
	case Elevation_Colors:
		clone.variant = elevation_colors_clone(&binder, allocator)
	}
	return clone
}

@(private)
fill_extrusion_color_binder_destroy :: proc(self: ^Fill_Extrusion_Color_Binder) {
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		mln_engine.paint_property_binder_destroy(&binder)
	case Elevation_Colors:
		elevation_colors_destroy(&binder)
	}
	self^ = {}
}

// Writes the variant's index, then its value.
@(private)
fill_extrusion_color_binder_variant_write :: proc(
	self: ^intrinsics.type_field_type(Fill_Extrusion_Color_Binder, "variant"),
	w: ^mln_wire.Writer,
) {
	switch &binder in self {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		mln_wire.write_tag(w, 0)
		mln_engine.paint_property_binder_write(&binder, w)
	case Elevation_Colors:
		mln_wire.write_tag(w, 1)
		elevation_colors_write(&binder, w)
	}
}

// Reads what `fill_extrusion_color_binder_variant_write` wrote, into memory from
// `context.allocator`.
@(private)
fill_extrusion_color_binder_variant_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	intrinsics.type_field_type(Fill_Extrusion_Color_Binder, "variant") {
	switch mln_wire.reader_tag(r) or_return {
	case 0:
		return mln_engine.paint_property_binder_read(mln_engine.Paint_Property_Binder(mln_style.Color), r)
	case 1:
		return elevation_colors_read(Elevation_Colors, r)
	case:
		mln_wire.reader_fail_tag(r)
	}
	return
}

// Whether the color `value` reads the elevation of the point it colors,
// which the draws read by elevation (`ELEVATION_COLOR_DEFINE`).
@(private, require_results)
reads_elevation :: proc(value: ^mln_style.Evaluated(mln_style.Color)) -> bool {
	per_feature, ok := &value.(mln_style.Evaluated_Per_Feature(mln_style.Color))
	return ok && mln_style.expr_has(&per_feature.expression.base.expression.expr, .Elevation)
}

// The binder of `value`, of a tile at `zoom`. Copies what it keeps. Returns
// memory from `allocator`; free it with `fill_extrusion_color_binder_destroy`.
@(private, require_results)
fill_extrusion_color_binder_make :: proc(
	value: ^mln_style.Evaluated(mln_style.Color),
	zoom: f32,
	allocator := context.allocator,
) -> Fill_Extrusion_Color_Binder {
	binder := fill_extrusion_color_binder_default()
	if per_feature, ok := &value.(mln_style.Evaluated_Per_Feature(mln_style.Color)); ok && reads_elevation(value) {
		binder.variant = elevation_colors_make(
			mln_style.property_expression_clone(&per_feature.expression, allocator),
			per_feature.default,
			zoom,
			allocator,
		)
	} else {
		binder.variant = mln_engine.paint_property_binder_make(mln_style.Color, value, zoom, allocator)
	}
	return binder
}

// Whether the colors at the binder's two zooms may differ.
@(private, require_results)
fill_extrusion_color_binder_is_interpolated :: proc(self: ^Fill_Extrusion_Color_Binder) -> bool {
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		return mln_engine.paint_property_binder_is_interpolated(&binder)
	case Elevation_Colors:
		return !binder.expression.base.is_zoom_constant
	}
	return false
}

// Places a plain binder's color, or the colors' run, in the rows of `buffer`.
@(private)
fill_extrusion_color_binder_set_row_field :: proc(
	self: ^Fill_Extrusion_Color_Binder,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	source_only: bool,
) {
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		mln_engine.paint_property_binder_set_row_field(&binder, buffer, source_only)
	case Elevation_Colors:
		// The first pair identifies the run. Keep the next color aligned
		// with the same texel boundary as for plain colors.
		offset := mln_engine.interleaved_vertex_buffer_extend_vertex_format(buffer, 8 if source_only else 16, 4)
		binder.vertex_data = mln_engine.Interleaved_Vertex_Data_Interleaved{offset}
	}
}

// The colors by elevation, if the color reads it, else nil. Borrowed: valid
// while `self` is.
@(private, require_results)
fill_extrusion_color_binder_elevation :: proc(self: ^Fill_Extrusion_Color_Binder) -> ^Elevation_Colors {
	colors, _ := &self.variant.(Elevation_Colors)
	return colors
}

// The factor that interpolates between the colors at the binder's two
// zooms.
@(private, require_results)
fill_extrusion_color_binder_interpolation_factor :: proc(self: ^Fill_Extrusion_Color_Binder, zoom: f32) -> f32 {
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		return mln_engine.paint_property_binder_interpolation_factor(&binder, zoom)
	case Elevation_Colors:
		if binder.zooms.min < binder.zooms.max {
			base := &binder.expression.base
			possibly_rounded := support.floor(zoom) if base.use_integer_zoom else zoom
			zooms := mln_style.Range(f64) {
				min = f64(binder.zooms.min),
				max = f64(binder.zooms.max),
			}
			return support.clamp_nan(
				mln_style.property_expression_base_interpolation_factor(base, zooms, f64(possibly_rounded)),
				0.0,
				1.0,
			)
		}
	}
	return 0.0
}

@(private = "file", rodata)
fill_extrusion_color_binder_vtable := mln_engine.Paint_Property_Binder_Base_VTable {
	set_interleaved          = fill_extrusion_color_binder_set_interleaved,
	repopulates              = fill_extrusion_color_binder_repopulates,
	populate                 = fill_extrusion_color_binder_populate,
	update_vectors           = fill_extrusion_color_binder_update_vectors,
	depends_on_feature_state = fill_extrusion_color_binder_depends_on_feature_state,
	is_dynamic               = fill_extrusion_color_binder_is_dynamic,
	step                     = fill_extrusion_color_binder_step,
	binder_vertex_count      = fill_extrusion_color_binder_binder_vertex_count,
	attribute                = fill_extrusion_color_binder_attribute,
}

@(private = "file")
fill_extrusion_color_binder_set_interleaved :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
) {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		mln_engine.paint_property_binder_base_set_interleaved(&binder.paint_property_binder_base, buffer)
	case Elevation_Colors:
		offset := mln_engine.interleaved_vertex_buffer_extend_vertex_format(buffer, 2 * size_of(f32), align_of(f32))
		if _, ok := binder.vertex_data.(mln_engine.Interleaved_Vertex_Data_Uninitialized); ok {
			binder.vertex_data = mln_engine.Interleaved_Vertex_Data_Interleaved{offset}
		}
	}
}

// The colors by elevation need the extrusion's height, which only the layout
// knows.
@(private = "file")
fill_extrusion_color_binder_repopulates :: proc(base: ^mln_engine.Paint_Property_Binder_Base) -> bool {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	_, plain := self.variant.(mln_engine.Paint_Property_Binder(mln_style.Color))
	return plain
}

// Writes a plain binder's values. The colors by elevation are written
// once the extrusion's height is known (`add_elevation_colors`).
@(private = "file")
fill_extrusion_color_binder_populate :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	cx: ^mln_engine.Populate_Context,
) {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	if binder, ok := &self.variant.(mln_engine.Paint_Property_Binder(mln_style.Color)); ok {
		mln_engine.paint_property_binder_base_populate(&binder.paint_property_binder_base, buffer, cx)
	}
}

@(private = "file")
fill_extrusion_color_binder_update_vectors :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	states: ^mln_engine.Feature_States,
	layer: ^mln_engine.Tile_Layer,
) {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	if binder, ok := &self.variant.(mln_engine.Paint_Property_Binder(mln_style.Color)); ok {
		mln_engine.paint_property_binder_base_update_vectors(&binder.paint_property_binder_base, buffer, states, layer)
	}
}

@(private = "file")
fill_extrusion_color_binder_depends_on_feature_state :: proc(base: ^mln_engine.Paint_Property_Binder_Base) -> bool {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	binder, ok := &self.variant.(mln_engine.Paint_Property_Binder(mln_style.Color))
	return ok && mln_engine.paint_property_binder_base_depends_on_feature_state(&binder.paint_property_binder_base)
}

@(private = "file")
fill_extrusion_color_binder_is_dynamic :: proc(base: ^mln_engine.Paint_Property_Binder_Base) -> bool {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	binder, ok := &self.variant.(mln_engine.Paint_Property_Binder(mln_style.Color))
	return ok && mln_engine.paint_property_binder_base_is_dynamic(&binder.paint_property_binder_base)
}

@(private = "file")
fill_extrusion_color_binder_step :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	value: any,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
) -> mln_engine.Paint_Step {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	if binder, ok := &self.variant.(mln_engine.Paint_Property_Binder(mln_style.Color)); ok {
		return mln_engine.paint_property_binder_base_step(&binder.paint_property_binder_base, value, buffer)
	}
	return .Unchanged
}

@(private = "file")
fill_extrusion_color_binder_binder_vertex_count :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
) -> int {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		return mln_engine.paint_property_binder_base_binder_vertex_count(&binder.paint_property_binder_base, buffer)
	case Elevation_Colors:
		if _, placed := mln_engine.interleaved_vertex_data_offset(binder.vertex_data); placed {
			return buffer.vertex_count
		}
	}
	return 0
}

// A plain binder's attribute, or the colors' run of each feature: where
// it starts and its steps.
@(private = "file")
fill_extrusion_color_binder_attribute :: proc(
	base: ^mln_engine.Paint_Property_Binder_Base,
	buffer: ^mln_engine.Interleaved_Vertex_Buffer,
	index: int,
) -> (
	format: mln_gfx.Attribute_Data_Type,
	offset: u32,
	ok: bool,
) {
	self := container_of(base, Fill_Extrusion_Color_Binder, "paint_property_binder_base")
	switch &binder in self.variant {
	case mln_engine.Paint_Property_Binder(mln_style.Color):
		return mln_engine.paint_property_binder_base_attribute(&binder.paint_property_binder_base, buffer, index)
	case Elevation_Colors:
		run_offset := mln_engine.interleaved_vertex_data_offset(binder.vertex_data) or_return
		return .Float2, u32(run_offset), true
	}
	return
}

// Adds the colors by elevation of `feature`, whose extrusions are its
// bucket's row `row`, for each of the layers of `cx` whose color
// reads the elevation.
//
// `binders` is the bucket's `paint_property_binders.layers[:]`, whose binders
// it changes. Borrows every argument.
@(private)
add_elevation_colors :: proc(
	binders: []mln_engine.Layer_Binders_Layer(Fill_Extrusion_Binders),
	cx: ^mln_engine.Build_Cx(mln_style.Fill_Extrusion),
	feature: ^mln_style.Geometry_Tile_Feature,
	row: int,
) {
	layers := mln_engine.build_cx_layers_by_id(cx)
	defer mln_style.sorted_map_destroy(&layers)
	global_state := cx.parameters.global_state
	inputs := mln_style.Evaluation_Context {
		canonical    = &cx.parameters.tile_id.canonical,
		world        = &cx.parameters.world,
		global_state = &global_state.global_state_map if global_state != nil else nil,
	}
	for &layer_binders in binders {
		colors := (&layer_binders.binders.fill_extrusion_color.variant.(Elevation_Colors)) or_continue
		layer := mln_style.sorted_map_get(&layers, layer_binders.id) or_continue
		// The run's key and the messages of values that fail to evaluate.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		highest := top(layer^, feature, colors.zoom, &inputs)
		elevation_colors_add_feature(
			colors,
			&layer_binders.binders.interleaved_vertex_buffer,
			row,
			feature,
			highest,
			&inputs,
		)
	}
}
