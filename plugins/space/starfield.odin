package mln_plugins_space

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:mem"
import "core:sync"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import glam "mln:third_party/glam"

@(private = "file")
Slot :: enum u32 {
	Density,
	Distribution,
	Pole,
	Width,
	Color,
	Opacity,
	Size,
	Blur,
	Image,
	Size_Variation,
	Brightness_Variation,
	Twinkle,
	Speed,
	Seed,
	Time,
	Density_Image,
	Center,
	Roll,
}

// Each entry is what `mln_plugin.property_desc_paint` returns for it, written
// out: `transitions` is true for floats, colors, vectors, positions and
// rotations, and false for strings and enums, and off for `star-seed` and
// `star-time`. Not written after start.
@(private = "file")
starfield_paint := [?]mln_plugin.Property_Desc {
	{name = "star-density", scope = .Paint, default = mln_plugin.Property_Default_Float(4000.0), transitions = true},
	{
		name = "star-distribution",
		scope = .Paint,
		default = mln_plugin.Property_Default_Enum{variants = {"uniform", "band"}},
	},
	{name = "star-band-pole", scope = .Paint, default = mln_plugin.Lat_Lng{90.0, 0.0}, transitions = true},
	{name = "star-band-width", scope = .Paint, default = mln_plugin.Property_Default_Float(10.0), transitions = true},
	{name = "star-color", scope = .Paint, default = mln_plugin.COLOR_WHITE, transitions = true},
	{name = "star-opacity", scope = .Paint, default = mln_plugin.Property_Default_Float(1.0), transitions = true},
	{name = "star-size", scope = .Paint, default = mln_plugin.Property_Default_Float(2.0), transitions = true},
	{name = "star-blur", scope = .Paint, default = mln_plugin.Property_Default_Float(0.4), transitions = true},
	{name = "star-image", scope = .Paint, default = string("")},
	{
		name = "star-size-variation",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{
		name = "star-brightness-variation",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{name = "star-twinkle", scope = .Paint, default = mln_plugin.Property_Default_Float(0.0), transitions = true},
	{
		name = "star-twinkle-speed",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
	{name = "star-seed", scope = .Paint, default = mln_plugin.Property_Default_Float(0.0)},
	{name = "star-time", scope = .Paint, default = mln_plugin.Property_Default_Float(-1.0)},
	{name = "star-density-image", scope = .Paint, default = string("")},
	{name = "star-center", scope = .Paint, default = mln_plugin.Lat_Lng{0.0, 0.0}, transitions = true},
	{
		name = "star-roll",
		scope = .Paint,
		default = mln_plugin.Property_Default_Rotation_Degrees(0.0),
		transitions = true,
	},
}

// A population of stars fixed to the celestial sphere.
//
// The zero value is ready to add; free it with `starfield_plugin_destroy`.
Starfield_Plugin :: struct {
	shared: Maybe(Shared),
}

// The frame clock reading the starfields of one plugin count their twinkle
// from, set once. Crosses threads.
@(private)
Origin :: struct {
	once:  sync.Once,
	value: i64, // set once, under `once`
}

@(private = "file")
Shared_Origin :: struct {
	using arc: support.Arc,
	origin:    Origin,
}

@(private = "file")
Shared :: struct {
	program: ^mln_plugin.Program, // Owned.
	sprite:  mln_plugin.Texture_Slot,
	density: mln_plugin.Texture_Slot,
	origin:  ^Shared_Origin, // Strong.
}

// Returns a copy sharing `shared`'s program and origin; free it with
// `shared_destroy`.
@(private = "file")
shared_clone :: proc(shared: ^Shared) -> Shared {
	return {
		program = mln_plugin.program_clone(shared.program),
		sprite = shared.sprite,
		density = shared.density,
		origin = support.arc_clone(shared.origin),
	}
}

@(private = "file")
shared_destroy :: proc(shared: ^Shared) {
	mln_plugin.program_destroy(shared.program)
	support.arc_release(shared.origin)
	shared^ = {}
}

// The type of `Starfield_Plugin`, which `register` adds. Not written after
// start.
@(private)
starfield_plugin_type := mln_plugin.Layer_Plugin_Type(Starfield_Plugin, Starfield, struct {}) {
	instance_type   = &starfield_type,
	desc            = starfield_plugin_desc,
	init            = starfield_plugin_init,
	create_instance = starfield_plugin_create_instance,
	destroy         = starfield_plugin_destroy,
}

@(private = "file")
starfield_plugin_desc :: proc(plugin: ^Starfield_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.mlnrs.plugin.starfield",
		input = .Frame,
		properties = starfield_paint[:],
		reads_style_images = true,
	}
}

@(private = "file")
starfield_plugin_init :: proc(plugin: ^Starfield_Plugin, host: ^mln_plugin.Host) -> (err: mln_plugin.Error) {
	program := starfield(host) or_return
	defer if err != nil {
		mln_plugin.program_destroy(program)
	}
	sprite := mln_plugin.program_texture_slot(program, "sprite_tex") or_return
	density := mln_plugin.program_texture_slot(program, "density_tex") or_return
	starfield_plugin_destroy(plugin)
	plugin.shared = Shared {
		program = program,
		sprite  = sprite,
		density = density,
		origin  = support.arc_create(Shared_Origin{}),
	}
	return nil
}

@(private = "file")
starfield_plugin_create_instance :: proc(
	plugin: ^Starfield_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Starfield,
	err: mln_plugin.Error,
) {
	shared, ok := &plugin.shared.?
	if !ok {
		return {}, mln_plugin.error_invalid_state("uninitialized starfield")
	}
	return {shared = shared_clone(shared), allocator = context.allocator}, nil
}

starfield_plugin_destroy :: proc(plugin: ^Starfield_Plugin) {
	if shared, ok := &plugin.shared.?; ok {
		shared_destroy(shared)
	}
	plugin^ = {}
}

@(private)
Starfield :: struct {
	shared:    Shared, // Owned.
	quad:      Quad, // Owned.
	sprite:    Maybe(Image), // Owned.
	mask:      Maybe(Image), // Owned.
	clock:     Clock,
	// The allocator of the images' names.
	allocator: runtime.Allocator,
}

// The frame clock reading and the speed since then.
@(private = "file")
Clock_Last :: struct {
	now:   i64,
	speed: f32,
}

// Integrate rate changes without multiplying the new speed by the whole age of the map.
@(private)
Clock :: struct {
	last:  Maybe(Clock_Last),
	turns: f64,
}

// The origin, which is `now` if none is set yet.
@(private = "file")
origin_get_or_init :: proc(origin: ^Origin, now: i64) -> i64 {
	Capture :: struct {
		origin: ^Origin,
		now:    i64,
	}
	set :: proc(data: rawptr) {
		capture := (^Capture)(data)
		capture.origin.value = capture.now
	}
	capture := Capture{origin, now}
	sync.once_do(&origin.once, set, &capture)
	return origin.value
}

@(private)
clock_advance :: proc(clock: ^Clock, origin: ^Origin, now: Maybe(i64), time_: f32, speed: f32) {
	now_, has_now := now.?
	if time_ >= 0.0 || !has_now {
		clock.last = nil
		clock.turns = f64(support.max_num(time_, 0.0)) * f64(speed)
	} else {
		previous, had_previous := clock.last.?
		clock.last = Clock_Last{now_, speed}
		if !had_previous {
			clock.turns = 0.0
			previous = {origin_get_or_init(origin, now_), speed}
		}
		clock.turns += f64(intrinsics.saturating_sub(now_, previous.now)) * 1e-9 * f64(previous.speed)
	}
	clock.turns = support.rem_euclid(clock.turns, 1.0)
}

@(private)
clock_phase :: proc(clock: ^Clock) -> f32 {
	return f32(clock.turns)
}

@(private = "file", rodata)
starfield_type := mln_plugin.Layer_Instance_Type(Starfield, struct {}) {
	evaluate = starfield_evaluate,
	prepare  = starfield_prepare,
	destroy  = starfield_destroy,
}

@(private = "file")
starfield_evaluate :: proc(instance: ^Starfield, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	layer := mln_plugin.evaluate_cx_evaluated(cx)
	number :: proc(layer: ^mln_plugin.Evaluated_Layer, slot: Slot) -> f32 {
		return mln_plugin.evaluated_layer_paint_f32(layer, u32(slot)) or_else 0.0
	}
	time_ := mln_plugin.evaluated_layer_paint_f32(layer, u32(Slot.Time)) or_else -1.0
	speed := support.clamp_nan(number(layer, .Speed), 0.0, 60.0)
	// Advance in evaluate so speed changes while the layer is hidden are recorded before it draws again.
	now, has_now := mln_plugin.evaluate_cx_time_point_ns(cx)
	clock_advance(&instance.clock, &instance.shared.origin.origin, now if has_now else nil, time_, speed)
	if number(layer, .Density) <= 0.0 || number(layer, .Size) <= 0.0 || number(layer, .Opacity) <= 0.0 {
		return {}
	}
	if color, err := mln_plugin.evaluated_layer_paint_color(layer, u32(Slot.Color)); err != nil || !(color.a > 0.0) {
		return {}
	}
	twinkles := number(layer, .Twinkle) > 0.0 && speed > 0.0 && time_ < 0.0
	if twinkles {
		_, twinkles = mln_plugin.evaluate_cx_time_point_ns(cx)
	}
	return {passes = {.Translucent}, needs_repaint = twinkles}
}

@(private = "file")
starfield_prepare :: proc(instance: ^Starfield, cx: ^mln_plugin.Prepare_Cx(struct {}), draws: ^mln_plugin.Draws) {
	_ = starfield_draw(instance, cx, draws)
}

@(private = "file")
starfield_draw :: proc(
	starfield: ^Starfield,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) -> (
	err: mln_plugin.Error,
) {
	layer := cx.evaluated
	number :: proc(layer: ^mln_plugin.Evaluated_Layer, slot: Slot) -> (value: f32, err: mln_plugin.Error) {
		return mln_plugin.evaluated_layer_paint_f32(layer, u32(slot))
	}
	unit :: proc(layer: ^mln_plugin.Evaluated_Layer, slot: Slot) -> (value: f32, err: mln_plugin.Error) {
		v := number(layer, slot) or_return
		return support.clamp_nan(v, 0.0, 1.0), nil
	}
	target := support.clamp_nan(number(layer, .Density) or_return, 0.0, 32_768.0) * 4.0 * f32(math.PI)
	size := support.clamp_nan(number(layer, .Size) or_return, 0.0, 512.0)
	opacity := unit(layer, .Opacity) or_return
	paint_color := mln_plugin.evaluated_layer_paint_color(layer, u32(Slot.Color)) or_return
	color := mln_plugin.color_to_premultiplied(paint_color) * opacity
	sprite_name := mln_plugin.evaluated_layer_paint_str(layer, u32(Slot.Image)) or_return
	mask_name := mln_plugin.evaluated_layer_paint_str(layer, u32(Slot.Density_Image)) or_return
	sprite := image_resolve(&starfield.sprite, cx, sprite_name, .Clamp, starfield.allocator) or_return
	if sprite == nil {
		return nil
	}
	mask := image_resolve(&starfield.mask, cx, mask_name, .Repeat, starfield.allocator) or_return
	if mask == nil {
		return nil
	}
	pole := mln_plugin.evaluated_layer_paint_lat_lng(layer, u32(Slot.Pole)) or_return
	sin_lon, cos_lon := support.sin_cos(math.to_radians(pole.longitude))
	sin_lat, cos_lat := support.sin_cos(math.to_radians(pole.latitude))
	width: f32
	if (mln_plugin.evaluated_layer_paint_enum(layer, u32(Slot.Distribution)) or_return) == 1 {
		width = 1.0 / math.to_radians(support.clamp_nan(number(layer, .Width) or_return, 0.1, 90.0))
	}
	frame := cx.frame
	info := mln_plugin.frame_info(frame)
	phase := clock_phase(&starfield.clock)
	projection_ := projection(
		frame,
		mln_plugin.evaluated_layer_paint_lat_lng(layer, u32(Slot.Center)) or_return,
		mln_plugin.evaluated_layer_paint_rotation_degrees(layer, u32(Slot.Roll)) or_return,
	) or_return
	props := Stars {
		projection = glam.mat4_to_cols_array(projection_),
		color      = color,
		band       = {f32(sin_lon * cos_lat), f32(sin_lat), f32(cos_lon * cos_lat), width},
		shape      = {
			size * info.pixel_ratio / f32(max(info.width, 1)),
			size * info.pixel_ratio / f32(max(info.height, 1)),
			unit(layer, .Blur) or_return,
			unit(layer, .Size_Variation) or_return,
		},
		population = {
			target,
			support.floor(support.clamp_nan(number(layer, .Seed) or_return, 0.0, 65535.0)),
			unit(layer, .Brightness_Variation) or_return,
			unit(layer, .Twinkle) or_return,
		},
		appearance = {phase, sprite.mode, sprite.aspect, 1.0 if mask_name != "" else 0.0},
	}
	program := starfield.shared.program
	// The target is at most 32,768 * 4 * pi, so the capacity fits a `u32`.
	capacity := u32(math.next_power_of_two(int(support.saturating_cast(u32, support.ceil(target)))))
	mesh := quad_mesh(&starfield.quad, cx, program, capacity) or_return
	res := mln_plugin.prepare_cx_resources(cx)
	mln_plugin.mesh_set_texture(mesh, res, starfield.shared.sprite, sprite.texture) or_return
	mln_plugin.mesh_set_sampler(mesh, res, starfield.shared.density, image_sampler(.Repeat)) or_return
	mln_plugin.mesh_set_texture(mesh, res, starfield.shared.density, mask.texture) or_return
	return draw(draws, program, mesh, mem.ptr_to_bytes(&props))
}

@(private)
starfield_destroy :: proc(starfield: ^Starfield) {
	shared_destroy(&starfield.shared)
	quad_destroy(&starfield.quad)
	if sprite, ok := &starfield.sprite.?; ok {
		image_destroy(sprite)
	}
	if mask, ok := &starfield.mask.?; ok {
		image_destroy(mask)
	}
	starfield^ = {}
}
