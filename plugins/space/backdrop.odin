package mln_plugins_space

import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:mem"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import glam "mln:third_party/glam"

@(private = "file")
Slot :: enum u32 {
	Color,
	Gradient,
	Gradient_Color,
	Angle,
	Stops,
	Image,
	Image_Opacity,
	Center,
	Roll,
}

@(private = "file")
LINEAR :: u32(1)
@(private = "file")
RADIAL :: u32(2)

// Each entry is what `mln_plugin.property_desc_paint` returns for it, written
// out: `transitions` is true for floats, colors, vectors, positions and
// rotations, and false for strings and enums. Not written after start.
@(private = "file")
backdrop_paint := [?]mln_plugin.Property_Desc {
	{name = "backdrop-color", scope = .Paint, default = mln_plugin.COLOR_TRANSPARENT, transitions = true},
	{
		name = "backdrop-gradient",
		scope = .Paint,
		default = mln_plugin.Property_Default_Enum{variants = {"none", "linear", "radial"}},
	},
	{name = "backdrop-gradient-color", scope = .Paint, default = mln_plugin.COLOR_TRANSPARENT, transitions = true},
	{
		name = "backdrop-gradient-angle",
		scope = .Paint,
		default = mln_plugin.Property_Default_Rotation_Degrees(0.0),
		transitions = true,
	},
	{name = "backdrop-gradient-stops", scope = .Paint, default = [2]f32{0.0, 1.0}, transitions = true},
	{name = "backdrop-image", scope = .Paint, default = string("")},
	{
		name = "backdrop-image-opacity",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
	{name = "backdrop-center", scope = .Paint, default = mln_plugin.Lat_Lng{0.0, 0.0}, transitions = true},
	{
		name = "backdrop-roll",
		scope = .Paint,
		default = mln_plugin.Property_Default_Rotation_Degrees(0.0),
		transitions = true,
	},
}

// A panoramic skybox over a viewport-sized color or gradient.
//
// The zero value is ready to add; free it with `backdrop_plugin_destroy`.
Backdrop_Plugin :: struct {
	shared: Maybe(Shared),
}

@(private = "file")
Shared :: struct {
	program: ^mln_plugin.Program, // Owned.
	texture: mln_plugin.Texture_Slot,
}

// Returns a copy sharing `shared`'s program; free it with `shared_destroy`.
@(private = "file")
shared_clone :: proc(shared: ^Shared) -> Shared {
	return {program = mln_plugin.program_clone(shared.program), texture = shared.texture}
}

@(private = "file")
shared_destroy :: proc(shared: ^Shared) {
	mln_plugin.program_destroy(shared.program)
	shared^ = {}
}

// The type of `Backdrop_Plugin`, which `register` adds. Not written after
// start.
@(private)
backdrop_plugin_type := mln_plugin.Layer_Plugin_Type(Backdrop_Plugin, Backdrop, struct {}) {
	instance_type   = &backdrop_type,
	desc            = backdrop_plugin_desc,
	init            = backdrop_plugin_init,
	create_instance = backdrop_plugin_create_instance,
	destroy         = backdrop_plugin_destroy,
}

@(private = "file")
backdrop_plugin_desc :: proc(plugin: ^Backdrop_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = "org.maplibre.mlnrs.plugin.backdrop",
		input = .Frame,
		properties = backdrop_paint[:],
		reads_style_images = true,
	}
}

@(private = "file")
backdrop_plugin_init :: proc(plugin: ^Backdrop_Plugin, host: ^mln_plugin.Host) -> (err: mln_plugin.Error) {
	program := backdrop(host) or_return
	defer if err != nil {
		mln_plugin.program_destroy(program)
	}
	texture := mln_plugin.program_texture_slot(program, "sky_tex") or_return
	backdrop_plugin_destroy(plugin)
	plugin.shared = Shared {
		program = program,
		texture = texture,
	}
	return nil
}

@(private = "file")
backdrop_plugin_create_instance :: proc(
	plugin: ^Backdrop_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Backdrop,
	err: mln_plugin.Error,
) {
	shared, ok := &plugin.shared.?
	if !ok {
		return {}, mln_plugin.error_invalid_state("uninitialized backdrop")
	}
	return {shared = shared_clone(shared), allocator = context.allocator}, nil
}

backdrop_plugin_destroy :: proc(plugin: ^Backdrop_Plugin) {
	if shared, ok := &plugin.shared.?; ok {
		shared_destroy(shared)
	}
	plugin^ = {}
}

@(private)
Backdrop :: struct {
	shared:    Shared, // Owned.
	quad:      Quad, // Owned.
	image:     Maybe(Image), // Owned.
	// The allocator of `image`'s name.
	allocator: runtime.Allocator,
}

@(private = "file")
has_base :: proc(layer: ^mln_plugin.Evaluated_Layer) -> bool {
	color, color_err := mln_plugin.evaluated_layer_paint_color(layer, u32(Slot.Color))
	if color_err == nil && color.a > 0.0 {
		return true
	}
	kind, kind_err := mln_plugin.evaluated_layer_paint_enum(layer, u32(Slot.Gradient))
	if kind_err != nil || kind == 0 {
		return false
	}
	gradient_color, gradient_color_err := mln_plugin.evaluated_layer_paint_color(layer, u32(Slot.Gradient_Color))
	return gradient_color_err == nil && gradient_color.a > 0.0
}

@(private = "file")
has_panorama :: proc(layer: ^mln_plugin.Evaluated_Layer) -> bool {
	name, name_err := mln_plugin.evaluated_layer_paint_str(layer, u32(Slot.Image))
	if name_err != nil || name == "" {
		return false
	}
	opacity, opacity_err := mln_plugin.evaluated_layer_paint_f32(layer, u32(Slot.Image_Opacity))
	return opacity_err == nil && opacity > 0.0
}

@(private = "file", rodata)
backdrop_type := mln_plugin.Layer_Instance_Type(Backdrop, struct {}) {
	evaluate = backdrop_evaluate,
	prepare  = backdrop_prepare,
	destroy  = backdrop_destroy,
}

@(private = "file")
backdrop_evaluate :: proc(instance: ^Backdrop, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	layer := mln_plugin.evaluate_cx_evaluated(cx)
	if has_base(layer) || has_panorama(layer) {
		return {passes = {.Translucent}}
	}
	return {}
}

@(private = "file")
backdrop_prepare :: proc(instance: ^Backdrop, cx: ^mln_plugin.Prepare_Cx(struct {}), draws: ^mln_plugin.Draws) {
	_ = backdrop_draw(instance, cx, draws)
}

@(private = "file")
backdrop_draw :: proc(
	backdrop: ^Backdrop,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) -> (
	err: mln_plugin.Error,
) {
	layer := cx.evaluated
	name := ""
	if has_panorama(layer) {
		name = mln_plugin.evaluated_layer_paint_str(layer, u32(Slot.Image)) or_return
	}
	image := image_resolve(&backdrop.image, cx, name, .Repeat, backdrop.allocator) or_return
	if image == nil {
		// A missing panorama still leaves the base visible.
		image = image_resolve(&backdrop.image, cx, "", .Repeat, backdrop.allocator) or_return
		if image == nil {
			return nil
		}
	}
	rays_: [16]f32
	opacity: f32
	if image.mode != 0.0 {
		projection_ := projection(
			cx.frame,
			mln_plugin.evaluated_layer_paint_lat_lng(layer, u32(Slot.Center)) or_return,
			mln_plugin.evaluated_layer_paint_rotation_degrees(layer, u32(Slot.Roll)) or_return,
		) or_return
		if inverse, ok := rays(projection_); ok {
			rays_ = glam.mat4_to_cols_array(inverse)
			opacity = support.clamp_nan(
				mln_plugin.evaluated_layer_paint_f32(layer, u32(Slot.Image_Opacity)) or_return,
				0.0,
				1.0,
			)
		}
	}
	info := mln_plugin.frame_info(cx.frame)
	w, h := f32(max(info.width, 1)), f32(max(info.height, 1))
	kind := mln_plugin.evaluated_layer_paint_enum(layer, u32(Slot.Gradient)) or_return
	// Map clip coordinates to a fraction of the viewport's extent along
	// the gradient direction, or the distance from its center to a corner.
	axis: [2]f32
	switch kind {
	case LINEAR:
		angle := mln_plugin.evaluated_layer_paint_rotation_degrees(layer, u32(Slot.Angle)) or_return
		sin, cos := support.sin_cos(math.to_radians(angle))
		span := 2.0 * (w * abs(sin) + h * abs(cos))
		axis = {w * sin / span, -h * cos / span}
	case RADIAL:
		diagonal := libc.hypotf(w, h)
		axis = {w / diagonal, h / diagonal}
	}
	stops := mln_plugin.evaluated_layer_paint_vec2(layer, u32(Slot.Stops)) or_return
	start := support.clamp_nan(stops.x, 0.0, 1.0)
	end := support.clamp_nan(stops.y, 0.0, 1.0)
	props := Program_Backdrop {
		rays      = rays_,
		color     = mln_plugin.color_to_premultiplied(
			mln_plugin.evaluated_layer_paint_color(layer, u32(Slot.Color)) or_return,
		),
		end_color = mln_plugin.color_to_premultiplied(
			mln_plugin.evaluated_layer_paint_color(layer, u32(Slot.Gradient_Color)) or_return,
		),
		axis      = {axis[0], axis[1], f32(kind), start},
		params    = {1.0 / support.max_num(end - start, 1e-6), opacity, 0.0, 0.0},
	}
	program := backdrop.shared.program
	mesh := quad_mesh(&backdrop.quad, cx, program, nil) or_return
	res := mln_plugin.prepare_cx_resources(cx)
	mln_plugin.mesh_set_sampler(mesh, res, backdrop.shared.texture, image_sampler(.Repeat)) or_return
	res = mln_plugin.prepare_cx_resources(cx)
	mln_plugin.mesh_set_texture(mesh, res, backdrop.shared.texture, image.texture) or_return
	return draw(draws, program, mesh, mem.ptr_to_bytes(&props))
}

@(private)
backdrop_destroy :: proc(backdrop: ^Backdrop) {
	shared_destroy(&backdrop.shared)
	quad_destroy(&backdrop.quad)
	if image, ok := &backdrop.image.?; ok {
		image_destroy(image)
	}
	backdrop^ = {}
}
