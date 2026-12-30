package mln_engine

import mln_gfx "mln:gfx"

// Textures of a layer's own that its draws draw into ahead of a frame and
// that its other draws sample: `Target`s.
//
// A layer makes a target of a size and a clear color
// (`resources_target`) and keeps it. In a frame it pushes the
// draws into the target into the target's group of its draws
// (`draws_target`), and binds the target's texture (`target.texture`) to the
// draws that sample it. The engine makes the target's texture, and the depth
// it draws with, of its size; clears it to its clear color and draws the group
// into it before the frame, or the drape, whose draws sample it; and keeps
// whether it holds what was drawn into it (`target_holds`), so that a layer
// whose target holds the same from frame to frame draws into it once.

// A texture that a layer's draws draw into ahead of the frame, which its
// other draws sample: a handle of the target in the context's store, which
// stays while a clone of the handle does.
//
// Clone it with `target_clone`, compare it with `target_equal` and free each
// clone with `target_destroy`.
Target :: struct {
	key:     Store_Shared(Target_Key), // Owned.
	texture: Texture, // Owned.
}

// Another handle of the same target.
@(require_results)
target_clone :: proc(self: ^Target) -> Target {
	return {key = store_shared_clone(&self.key), texture = store_shared_clone(&self.texture)}
}

target_destroy :: proc(self: ^Target) {
	store_shared_destroy(&self.key)
	store_shared_destroy(&self.texture)
}

// Handles are equal where they hold the same target.
@(require_results)
target_equal :: proc(a, b: ^Target) -> bool {
	return store_shared_equal(&a.key, &b.key) && store_shared_equal(&a.texture, &b.texture)
}

// What the context keeps of a `Target`. A plain value that owns nothing.
@(private)
Target_Objects :: struct {
	size:  mln_gfx.Size,
	// The color the target clears to before its draws.
	clear: mln_gfx.Rgba,
	// Whether the target holds what the draws into it drew, as
	// `target_holds` says.
	holds: bool,
	// Whether the frame drew into the target without failing.
	drawn: bool,
}

// See `resources_target`: of the type the backend draws into for `kind`
// (`draw_context_render_target_type`).
@(private, require_results)
target_make :: proc(
	context_: ^Draw_Context,
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
	clear_: mln_gfx.Rgba,
) -> Target {
	format := mln_gfx.texture_format(.Rgba, draw_context_render_target_type(context_, kind))
	return target_make_with_format(context_, size, format, clear_)
}

// See `resources_target_with_format`.
@(private, require_results)
target_make_with_format :: proc(
	context_: ^Draw_Context,
	size: mln_gfx.Size,
	format: mln_gfx.Texture_Format,
	clear_: mln_gfx.Rgba,
) -> Target {
	texture := TEXTURE2_D_DEFAULT
	texture.size = size
	texture.format = format
	texture.render_target = true
	texture.sampler.filter = .Linear
	handle := draw_context_add_texture(context_, texture)
	key := draw_context_add_target(context_, {size = size, clear = clear_, drawn = false})
	return {key = key, texture = handle}
}

// Makes the target of `size` from now on: of another size, it then
// holds nothing.
target_set_size :: proc(self: ^Target, res: ^Resources, size: mln_gfx.Size) {
	context_ := res.context_
	objects := draw_context_target(context_, self)
	if objects == nil || objects.size == size {
		return
	}
	objects^ = {
		size  = size,
		clear = objects.clear,
		drawn = false,
	}
	if texture := draw_context_texture(context_, &self.texture); texture != nil {
		texture2_d_set_size(texture, size)
	}
}

// The format of the target's texture, if it is still in the context's store.
@(require_results)
target_format :: proc(self: ^Target, res: ^Resources) -> (format: mln_gfx.Texture_Format, ok: bool) {
	texture := draw_context_texture(res.context_, &self.texture)
	if texture == nil {
		return {}, false
	}
	return texture.format, true
}

// Whether the target holds what draws drew into it: from the frame
// whose draws into it were written, until a frame fails to draw them,
// or the target changes size.
@(require_results)
target_holds :: proc(self: ^Target, res: ^Resources) -> bool {
	objects := draw_context_target(res.context_, self)
	return objects != nil && objects.holds
}

// Clears the target to its clear color and its depth to 1, and runs
// `draw` with `parameters` into the target in the opaque pass and then
// the translucent one, each as the first layer of a frame of its own,
// outside any other pass, through `gpu`, the context's. `draw` returns
// whether its draws didn't fail. A target that draws without failing
// holds what it drew once the frame is done (`draw_context_end_targets`).
@(private)
target_render :: proc(
	self: ^Target,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	draw: proc(gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, data: $D) -> bool,
	data: D,
) {
	pass, pass_err := target_pass(self, gpu, parameters.context_)
	if pass_err != nil {
		draw_context_fail(parameters.context_, draw_error_message("Beginning a render target's pass failed", pass_err))
		return
	}
	state := pass_state_make(
		.Opaque,
		layer_depth_layout_for_groups(1, paint_parameters_needs_horizon_depth_span(parameters)),
		mln_gfx.scissor_whole(pass.size),
	)
	drawn := true
	outer, err := paint_parameters_enter_pass(parameters, gpu, pass, state)
	if err == nil {
		for pass in ([2]Pass{.Opaque, .Translucent}) {
			parameters.pass_state.pass = pass
			parameters.pass_state.current_layer = 0
			drawn &= draw(gpu, parameters, data)
		}
		err = paint_parameters_leave_pass(parameters, gpu, outer)
	}
	if err != nil {
		draw_context_fail(parameters.context_, draw_error_message("Rendering a render target's pass failed", err))
		drawn = false
	}
	if objects := draw_context_target(parameters.context_, self); objects != nil {
		objects.drawn = drawn
	}
}

// The pass that clears the target to its clear color, making its texture
// through `gpu`, the context's.
@(private = "file")
target_pass :: proc(
	self: ^Target,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) -> (
	pass: Open_Pass,
	err: mln_gfx.Gpu_Error,
) {
	color, format, size := target_color_attachment(self, gpu, context_) or_return
	return {label = "render target", color = color, size = size, targets = {color = format, sample_count = 1}}, nil
}

// The target's texture as a pass's color attachment that clears it to
// its clear color, with its format and size, making the texture
// through `gpu`, the context's.
@(private)
target_color_attachment :: proc(
	self: ^Target,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) -> (
	attachment: mln_gfx.Color_Attachment,
	format: mln_gfx.Texture_Format,
	size: mln_gfx.Size,
	err: mln_gfx.Gpu_Error,
) {
	id := draw_context_create_texture(context_, gpu, &self.texture) or_return
	texture := draw_context_texture(context_, &self.texture)
	if texture == nil {
		return {}, {}, {}, mln_gfx.Gpu_Error_Unknown_Id("texture")
	}
	format = texture.format
	objects := draw_context_target(context_, self)
	if objects == nil {
		return {}, {}, {}, mln_gfx.Gpu_Error_Unknown_Id("render target")
	}
	return {texture = id, load = objects.clear}, format, objects.size, nil
}

// Marks the target as holding what the frame's draws into it draw,
// until the frame ends without drawing them.
@(private)
target_objects_declare :: proc(self: ^Target_Objects) {
	self.holds = true
	self.drawn = false
}

// Ends the frame of the target: it holds what the frame drew into it
// if the frame drew it, and `submitted`, its work reached the GPU.
@(private)
target_objects_end :: proc(self: ^Target_Objects, submitted: bool) {
	self.holds = self.drawn && submitted
	self.drawn = false
}
