package mln_plugins_image_process

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The style layer type name for `Image_Process_Plugin`.
LAYER_TYPE :: "org.maplibre.mlnrs.plugin.image-process"

// Scratch passes draw into depthless offscreen targets; the final pass draws
// onto the map or a shared target at the layer's depth so opaque layers above
// can mask it with early-Z.
@(private = "file")
SCRATCH_DRAW :: mln_plugin.Draw_Options {
	depth = mln_plugin.Depth_Mode_Off{},
	clip  = false,
}
@(private = "file")
MAIN_DRAW :: mln_plugin.Draw_Options {
	depth = mln_plugin.Depth_Mode_Layer{sub_layer = .L0},
	clip = false,
}

// Layer plugin for `org.maplibre.mlnrs.plugin.image-process`, which `register`
// adds. The zero value is ready to add; free it with
// `image_process_plugin_destroy`.
Image_Process_Plugin :: struct {
	program: Maybe(Image_Process_Plugin_Program), // Owned; nil until `init`.
}

// The program and the slots of its textures.
@(private = "file")
Image_Process_Plugin_Program :: struct {
	program: ^mln_plugin.Program, // Owned.
	slots:   Pass_Inputs(mln_plugin.Texture_Slot),
}

// Destroys the program.
image_process_plugin_destroy :: proc(plugin: ^Image_Process_Plugin) {
	if program, ok := &plugin.program.?; ok {
		mln_plugin.program_destroy(program.program)
	}
	plugin^ = {}
}

// The textures a pass samples, or their slots in the program.
@(private = "file")
Pass_Inputs :: struct($T: typeid) {
	// The image the pass processes.
	image:    T,
	// The shared target its `combine` operations read. The texture is nil where
	// the pass's `Pass_Variant` doesn't declare it.
	other:    T,
	// The pre-blur input its `sharpen` or `high-pass` reads. Nil like `other`.
	original: T,
}

@(private = "file")
pass_inputs_destroy :: proc(inputs: ^Pass_Inputs(^mln_plugin.Texture)) {
	mln_plugin.texture_destroy(inputs.image)
	mln_plugin.texture_destroy(inputs.other)
	mln_plugin.texture_destroy(inputs.original)
	inputs^ = {}
}

// Whether both sample the same textures (`mln_plugin.texture_equal`), and lack
// the same ones.
@(private = "file", require_results)
pass_inputs_equal :: proc(a, b: ^Pass_Inputs(^mln_plugin.Texture)) -> bool {
	same :: proc(a, b: ^mln_plugin.Texture) -> bool {
		return a == b || a != nil && b != nil && mln_plugin.texture_equal(a, b)
	}
	return same(a.image, b.image) && same(a.other, b.other) && same(a.original, b.original)
}

// The slots of `program`'s textures.
@(private = "file")
pass_inputs_of :: proc(
	program: ^mln_plugin.Program,
) -> (
	slots: Pass_Inputs(mln_plugin.Texture_Slot),
	err: mln_plugin.Error,
) {
	slots.image = mln_plugin.program_texture_slot(program, "image") or_return
	slots.other = mln_plugin.program_texture_slot(program, "other") or_return
	slots.original = mln_plugin.program_texture_slot(program, "original") or_return
	return slots, nil
}

// A pass's quad over what it draws into, with the textures and variant it uses.
@(private = "file")
Pass_Mesh :: struct {
	textures: Pass_Inputs(^mln_plugin.Texture), // Owned.
	variant:  Pass_Variant,
	// Whether it blends over what it draws into, as the last pass does.
	blends:   bool,
	mesh:     ^mln_plugin.Mesh, // Owned.
}

@(private = "file")
pass_mesh_destroy :: proc(pass: ^Pass_Mesh) {
	pass_inputs_destroy(&pass.textures)
	mln_plugin.mesh_destroy(pass.mesh)
	pass^ = {}
}

// Per-layer render-thread instance for `Image_Process_Plugin`: the evaluated
// source/operations, the animation clock origin, a cached 1×1 white texture
// for standalone `gradient` layers without a source target, the scratch
// targets of its passes but the last, and the meshes of the passes. Free it
// with `image_process_instance_destroy`.
Image_Process_Instance :: struct {
	program:        ^mln_plugin.Program, // Owned.
	slots:          Pass_Inputs(mln_plugin.Texture_Slot),
	source:         Maybe(string), // Owned.
	operations:     [dynamic]Evaluated_Operation, // Owned.
	origin_time_ns: Maybe(i64),
	white:          ^mln_plugin.Texture, // Owned.
	scratch:        [dynamic]Image_Process_Instance_Scratch, // Owned.
	passes:         [dynamic]Pass_Mesh, // Owned.
	// The allocator of `source`, of the arrays and of what `operations` owns.
	allocator:      runtime.Allocator,
}

// The scratch target of a pass and its channel type.
@(private = "file")
Image_Process_Instance_Scratch :: struct {
	target:       ^mln_plugin.Target, // Owned.
	channel_type: mln_plugin.Texture_Channel_Type,
}

// Destroys the program, the textures, targets and meshes, and frees the
// operations.
image_process_instance_destroy :: proc(instance: ^Image_Process_Instance) {
	mln_plugin.program_destroy(instance.program)
	if source, ok := instance.source.?; ok {
		delete(source, instance.allocator)
	}
	support.destroy_list(&instance.operations, evaluated_operation_destroy, instance.allocator)
	mln_plugin.texture_destroy(instance.white)
	for &scratch in instance.scratch {
		mln_plugin.target_destroy(scratch.target)
	}
	delete(instance.scratch)
	support.destroy_list(&instance.passes, pass_mesh_destroy)
	instance^ = {}
}

// The type of `Image_Process_Plugin`, which `register` adds. Not written after
// start.
image_process_plugin_type := mln_plugin.Layer_Plugin_Type(Image_Process_Plugin, Image_Process_Instance, struct {}) {
	instance_type   = &image_process_instance_type,
	desc            = image_process_plugin_desc,
	init            = image_process_plugin_init,
	create_instance = image_process_plugin_create_instance,
	destroy         = image_process_plugin_destroy,
}

@(private = "file")
image_process_plugin_desc :: proc(plugin: ^Image_Process_Plugin) -> mln_plugin.Layer_Desc {
	return {name = LAYER_TYPE, input = .Frame, tile_order = .By_Id, terrain_mode = .Flat}
}

@(private = "file")
image_process_plugin_init :: proc(plugin: ^Image_Process_Plugin, host: ^mln_plugin.Host) -> (err: mln_plugin.Error) {
	program := create_program(host) or_return
	defer if err != nil {
		mln_plugin.program_destroy(program)
	}
	slots := pass_inputs_of(program) or_return
	image_process_plugin_destroy(plugin)
	plugin.program = Image_Process_Plugin_Program {
		program = program,
		slots   = slots,
	}
	return nil
}

@(private = "file")
image_process_plugin_create_instance :: proc(
	plugin: ^Image_Process_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Image_Process_Instance,
	err: mln_plugin.Error,
) {
	program, ok := &plugin.program.?
	if !ok {
		return {}, mln_plugin.error_invalid_state("ImageProcessPlugin used before init()")
	}
	allocator := context.allocator
	return {
			program = mln_plugin.program_clone(program.program),
			slots = program.slots,
			operations = make([dynamic]Evaluated_Operation, allocator),
			scratch = make([dynamic]Image_Process_Instance_Scratch, allocator),
			passes = make([dynamic]Pass_Mesh, allocator),
			allocator = allocator,
		},
		nil
}

@(private = "file", rodata)
image_process_instance_type := mln_plugin.Layer_Instance_Type(Image_Process_Instance, struct {}) {
	evaluate = image_process_instance_evaluate,
	prepare  = image_process_instance_prepare,
	destroy  = image_process_instance_destroy,
}

// The values of `operation` for the frame. Free the result, whose memory is from
// `allocator`, with `evaluated_operation_destroy`.
@(private = "file", require_results)
evaluate_operation :: proc(
	operation: ^Operation,
	cx: ^mln_plugin.Evaluate_Cx,
	allocator := context.allocator,
) -> Evaluated_Operation {
	switch &op in operation {
	case Operation_Blur:
		return Evaluated_Operation_Blur{size = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.size, 0.0)}
	case Operation_Noise:
		return Evaluated_Operation_Noise {
			size = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.size, 0.0),
			amount = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.amount, 0.0),
			speed = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.speed, 0.0),
			anchor = op.anchor,
		}
	case Operation_Threshold:
		return Evaluated_Operation_Threshold{cutoff = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.cutoff, 0.5)}
	case Operation_Invert:
		return Evaluated_Operation_Invert{}
	case Operation_Sharpen:
		return Evaluated_Operation_Sharpen {
			size = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.size, 0.0),
			amount = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.amount, 1.0),
		}
	case Operation_High_Pass:
		return Evaluated_Operation_High_Pass{size = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.size, 0.0)}
	case Operation_Convolve:
		return Evaluated_Operation_Convolve{kernel = slice.clone_to_dynamic(op.kernel[:], allocator)}
	case Operation_Offset:
		return Evaluated_Operation_Offset{translate = mln_plugin.evaluate_cx_eval_expr_vec2(cx, &op.translate, {})}
	case Operation_Dilate:
		return Evaluated_Operation_Dilate{size = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.size, 0.0)}
	case Operation_Erode:
		return Evaluated_Operation_Erode{size = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.size, 0.0)}
	case Operation_Combine:
		return Evaluated_Operation_Combine{target = strings.clone(op.target, allocator), mode = op.mode}
	case Operation_Opacity:
		return Evaluated_Operation_Opacity{value = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.value, 1.0)}
	case Operation_Color:
		return Evaluated_Operation_Color {
			color = mln_plugin.evaluate_cx_eval_expr_color(cx, &op.color, mln_plugin.COLOR_WHITE),
		}
	case Operation_Luminance:
		return Evaluated_Operation_Luminance{}
	case Operation_Ramp:
		evaluated_stops := make([dynamic]Evaluated_Operation_Ramp_Stop, 0, len(op.stops), allocator)
		for &stop in op.stops {
			at := mln_plugin.evaluate_cx_eval_expr_f32(cx, &stop.at, 0.0)
			color := mln_plugin.evaluate_cx_eval_expr_color(cx, &stop.color, mln_plugin.COLOR_TRANSPARENT)
			append(&evaluated_stops, Evaluated_Operation_Ramp_Stop{at, color})
		}
		return Evaluated_Operation_Ramp{stops = evaluated_stops}
	case Operation_Gradient:
		switch &kind in op.kind {
		case Gradient_Kind_Linear:
			linear := Evaluated_Gradient_Linear {
				angle  = mln_plugin.evaluate_cx_eval_expr_f32(cx, &kind.angle, 0.0),
				center = mln_plugin.evaluate_cx_eval_expr_vec2(cx, &kind.center, {}),
			}
			if expr, ok := &kind.length.?; ok {
				linear.length = mln_plugin.evaluate_cx_eval_expr_f32(cx, expr, 0.0)
			}
			return Evaluated_Operation_Gradient{linear}
		case Gradient_Kind_Radial:
			radial := Evaluated_Gradient_Radial {
				center = mln_plugin.evaluate_cx_eval_expr_vec2(cx, &kind.center, {}),
			}
			if expr, ok := &kind.radius.?; ok {
				radial.radius = mln_plugin.evaluate_cx_eval_expr_f32(cx, expr, 0.0)
			}
			return Evaluated_Operation_Gradient{radial}
		}
	case Operation_Bands:
		return Evaluated_Operation_Bands {
			count = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.count, 0.0),
			width = mln_plugin.evaluate_cx_eval_expr_f32(cx, &op.width, 0.5),
		}
	}
	return {}
}

@(private = "file")
image_process_instance_evaluate :: proc(
	instance: ^Image_Process_Instance,
	cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	evaluated := mln_plugin.evaluate_cx_evaluated(cx)
	target_name := mln_plugin.evaluated_layer_member(evaluated, SOURCE_MEMBER, Target_Name)
	if source, ok := instance.source.?; ok {
		delete(source, instance.allocator)
	}
	instance.source = nil
	if target_name != nil {
		instance.source = strings.clone(target_name.name, instance.allocator)
	}
	support.destroy_all(instance.operations[:], evaluated_operation_destroy, instance.allocator)
	clear(&instance.operations)
	animated := false
	if ops := mln_plugin.evaluated_layer_member(evaluated, OPERATIONS_MEMBER, Operations); ops != nil {
		reserve(&instance.operations, len(ops.steps))
		for &operation in ops.steps {
			evaluated_operation := evaluate_operation(&operation, cx, instance.allocator)
			if noise, ok := evaluated_operation.(Evaluated_Operation_Noise);
			   ok && noise.size > 0.0 && noise.amount > 0.0 && noise.speed > 0.0 {
				animated = true
			}
			append(&instance.operations, evaluated_operation)
		}
	}
	if now, ok := mln_plugin.evaluate_cx_time_point_ns(cx); ok && instance.origin_time_ns == nil {
		instance.origin_time_ns = now
	}
	if !image_process_instance_has_input(instance) {
		return {}
	}
	evaluation := mln_plugin.Evaluation {
		passes = {.Translucent},
	}
	if animated {
		_, evaluation.needs_repaint = mln_plugin.evaluate_cx_time_point_ns(cx)
	}
	return evaluation
}

// Draws each pass but the last into a scratch target, from the source
// target (or solid white when `org.maplibre.mlnrs.plugin:source-target` is omitted and
// the first operation is `gradient`) or the pass before, and the last in
// the layer's place. A layer without a source target whose first
// operation is not `gradient`, or that reads a target the frame doesn't
// have, draws nothing.
@(private = "file")
image_process_instance_prepare :: proc(
	instance: ^Image_Process_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) {
	if !image_process_instance_has_input(instance) {
		return
	}
	is_high :: proc(channel_type: mln_plugin.Texture_Channel_Type) -> bool {
		return channel_type != .Unsigned_Byte
	}
	info := mln_plugin.frame_info(cx.frame)
	view := mln_plugin.frame_view(cx.frame)
	view_info := mln_plugin.view_info(view)
	frame := Size{info.width, info.height}
	ratio := info.pixel_ratio if info.pixel_ratio > 0.0 else 1.0
	logical := [2]f32{support.max_num(f32(frame.width) / ratio, 1.0), support.max_num(f32(frame.height) / ratio, 1.0)}
	logical_size := Size {
		support.saturating_cast(u32, support.max_num(support.ceil(logical[0]), 1.0)),
		support.saturating_cast(u32, support.max_num(support.ceil(logical[1]), 1.0)),
	}
	destination := mln_plugin.prepare_cx_destination_info(cx)
	dest_size := Size{max(destination.width, 1), max(destination.height, 1)}
	source_size := dest_size
	source_name, has_source := instance.source.?
	high_precision := false
	if has_source {
		if source_info, ok := mln_plugin.prepare_cx_shared_target_info(cx, source_name); ok {
			source_size = {max(source_info.width, 1), max(source_info.height, 1)}
			high_precision = is_high(source_info.channel_type)
		}
	}
	high_precision = high_precision || is_high(destination.channel_type)
	if !high_precision {
		for &operation in instance.operations {
			combine := (&operation.(Evaluated_Operation_Combine)) or_continue
			if target, ok := mln_plugin.prepare_cx_shared_target_info(cx, combine.target);
			   ok && is_high(target.channel_type) {
				high_precision = true
				break
			}
		}
	}
	scratch_channel := mln_plugin.Texture_Channel_Type.Half_Float if high_precision else .Unsigned_Byte
	elapsed_s := f64(0.0)
	if now, ok := info.time_point_ns.?; ok {
		origin := instance.origin_time_ns.? or_else now
		instance.origin_time_ns = origin
		elapsed_s = f64(intrinsics.saturating_sub(now, origin)) * 1e-9
	}
	needs_map_unproject := false
	for &operation in instance.operations {
		noise := (&operation.(Evaluated_Operation_Noise)) or_continue
		if _, ok := noise.anchor.(Noise_Anchor_Viewport); !ok {
			needs_map_unproject = true
			break
		}
	}
	origin_world: [2]f64
	unproject: [3][4]f32
	if needs_map_unproject {
		wx, wy, world_err := mln_plugin.view_world_from_lat_lng(view, view_info.center)
		if world_err != nil {
			wx, wy = 0.5, 0.5
		}
		world_size := 512.0 * support.exp2(view_info.zoom)
		proj := mln_plugin.frame_camera_relative_projection(cx.frame, [3]f64{wx, wy, 0.0}, false)
		origin_world = {wx, wy}
		unproject = unproject_plane(&proj, world_size)
	}
	frame_params := Frame_Params {
		source_size    = source_size,
		dest_size      = dest_size,
		logical        = logical,
		logical_size   = logical_size,
		high_precision = high_precision,
		zoom           = view_info.zoom,
		origin_world   = origin_world,
		elapsed_s      = elapsed_s,
		unproject      = unproject,
	}
	passes := plan(instance.operations[:], &frame_params)
	defer {
		support.destroy_all(passes[:], pass_destroy)
		delete(passes, context.allocator)
	}

	// The source target's texture or, without a source target, the white one.
	source_tex: ^mln_plugin.Texture
	defer mln_plugin.texture_destroy(source_tex)
	if has_source {
		source_tex = mln_plugin.prepare_cx_read_shared_target(cx, source_name)
		if source_tex == nil {
			return
		}
	}
	// The shared target each pass combines with, nil for none and for one that
	// its pass took over.
	others := make([dynamic]^mln_plugin.Texture, 0, len(passes))
	defer {
		for &other in others {
			mln_plugin.texture_destroy(other)
		}
		delete(others)
	}
	for &pass in passes {
		other: ^mln_plugin.Texture
		if other_name, ok := pass.other.?; ok {
			other = mln_plugin.prepare_cx_read_shared_target(cx, other_name)
			if other == nil {
				return
			}
		}
		append(&others, other)
	}

	scratch_count := len(passes) - 1
	if len(instance.scratch) > scratch_count {
		for &scratch in instance.scratch[scratch_count:] {
			mln_plugin.target_destroy(scratch.target)
		}
		resize(&instance.scratch, scratch_count)
	}
	if len(instance.passes) > len(passes) {
		for &pass in instance.passes[len(passes):] {
			pass_mesh_destroy(&pass)
		}
		resize(&instance.passes, len(passes))
	}

	{
		res := mln_plugin.prepare_cx_resources(cx)
		if !has_source {
			white_err: mln_plugin.Error
			source_tex, white_err = image_process_instance_ensure_white(instance, res)
			if white_err != nil {
				return
			}
		}
		input := mln_plugin.texture_clone(source_tex)
		defer mln_plugin.texture_destroy(input)
		scratch_textures := make([dynamic]^mln_plugin.Texture, 0, scratch_count)
		defer {
			for &texture in scratch_textures {
				mln_plugin.texture_destroy(texture)
			}
			delete(scratch_textures)
		}
		// What a return leaves of them is released before the scratch textures
		// and the input.
		defer for &other in others {
			mln_plugin.texture_destroy(other)
			other = nil
		}
		for &pass, index in passes {
			variant := pass_variant(&pass)
			textures: Pass_Inputs(^mln_plugin.Texture)
			if pass_variant_uses_other(variant) {
				textures.other = others[index]
				others[index] = nil
				if textures.other == nil {
					textures.other = mln_plugin.texture_clone(input)
				}
			}
			if pass_variant_uses_original(variant) {
				original := input
				switch from in pass.original {
				case Original_Input:
					switch k in from {
					case Original_Input_Source:
						original = source_tex
					case int:
						original = scratch_textures[k] if k < len(scratch_textures) else input
					}
				case nil:
				}
				textures.original = mln_plugin.texture_clone(original)
			}
			textures.image = mln_plugin.texture_clone(input)
			last := index == scratch_count
			if image_process_instance_ensure_mesh(instance, res, index, textures, variant, last) != nil {
				return
			}
			if index < scratch_count {
				next_input, scratch_err := image_process_instance_ensure_scratch(
					instance,
					res,
					index,
					pass.size,
					scratch_channel,
				)
				if scratch_err != nil {
					return
				}
				append(&scratch_textures, mln_plugin.texture_clone(next_input))
				mln_plugin.texture_destroy(input)
				input = next_input
			}
		}
	}

	for &pass, index in passes {
		group: ^mln_plugin.Draw_Group
		draw: mln_plugin.Draw_Options
		if index < scratch_count {
			group = mln_plugin.draws_target(draws, instance.scratch[index].target)
			draw = SCRATCH_DRAW
		} else {
			group = mln_plugin.draws_main(draws)
			draw = MAIN_DRAW
		}
		_ = mln_plugin.draw_group_set_block(group, instance.program, "process", mem.ptr_to_bytes(&pass.block))
		_ = mln_plugin.draw_group_push(group, instance.passes[index].mesh, draw, nil)
	}
}

// Whether the layer has an input to draw from: either a declared
// `org.maplibre.mlnrs.plugin:source-target` or a pipeline starting with `gradient`.
@(private = "file")
image_process_instance_has_input :: proc(instance: ^Image_Process_Instance) -> bool {
	if instance.source != nil {
		return true
	}
	if len(instance.operations) == 0 {
		return false
	}
	_, ok := instance.operations[0].(Evaluated_Operation_Gradient)
	return ok
}

// Returns a cached 1×1 opaque white texture used as the initial input when
// `org.maplibre.mlnrs.plugin:source-target` is omitted for a standalone `gradient`.
// Free the result, a new reference, with `mln_plugin.texture_destroy`.
@(private = "file")
image_process_instance_ensure_white :: proc(
	instance: ^Image_Process_Instance,
	res: ^mln_plugin.Resources,
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
	if instance.white != nil {
		return mln_plugin.texture_clone(instance.white), nil
	}
	sampler := mln_plugin.Sampler_State {
		filter         = .Linear,
		wrap_u         = .Clamp,
		wrap_v         = .Clamp,
		max_anisotropy = 1,
	}
	tex := mln_plugin.resources_create_texture(res, .Rgba8_Unorm, sampler) or_return
	defer if err != nil {
		mln_plugin.texture_destroy(tex)
	}
	mln_plugin.resources_write_texture(res, tex, {255, 255, 255, 255}, 1, 1) or_return
	instance.white = mln_plugin.texture_clone(tex)
	return tex, nil
}

// Ensures the scratch target of the pass at `index` has `size` and
// `channel_type` and returns its color texture, a new reference to free with
// `mln_plugin.texture_destroy`.
@(private = "file")
image_process_instance_ensure_scratch :: proc(
	instance: ^Image_Process_Instance,
	res: ^mln_plugin.Resources,
	index: int,
	size: Size,
	channel_type: mln_plugin.Texture_Channel_Type,
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
	is_new := index == len(instance.scratch)
	if is_new || instance.scratch[index].channel_type != channel_type {
		target := mln_plugin.resources_create_target(
			res,
			size.width,
			size.height,
			channel_type,
			mln_plugin.COLOR_TRANSPARENT,
		) or_return
		if is_new {
			append(&instance.scratch, Image_Process_Instance_Scratch{target, channel_type})
		} else {
			mln_plugin.target_destroy(instance.scratch[index].target)
			instance.scratch[index] = {target, channel_type}
		}
	}
	target := instance.scratch[index].target
	mln_plugin.target_set_size(target, res, size.width, size.height) or_return
	texture = mln_plugin.target_texture(target)
	if texture == nil {
		return nil, mln_plugin.error_native("scratch render target missing texture")
	}
	return texture, nil
}

// Makes the mesh of the pass at `index` sample `textures` with `variant`,
// blending where it `blends`: the one it has, for the same. Takes ownership of
// `textures`, on every path.
@(private = "file")
image_process_instance_ensure_mesh :: proc(
	instance: ^Image_Process_Instance,
	res: ^mln_plugin.Resources,
	index: int,
	textures: Pass_Inputs(^mln_plugin.Texture),
	variant: Pass_Variant,
	blends: bool,
) -> (
	err: mln_plugin.Error,
) {
	textures := textures
	defer pass_inputs_destroy(&textures)
	if index < len(instance.passes) {
		pass := &instance.passes[index]
		if pass_inputs_equal(&pass.textures, &textures) && pass.variant == variant && pass.blends == blends {
			return nil
		}
	}
	corners := [4][2]i16{{0, 0}, {1, 0}, {0, 1}, {1, 1}}
	vertices := mln_plugin.resources_create_vertices(
		res,
		slice.to_bytes(corners[:]),
		len(corners),
		size_of([2]i16),
	) or_return
	defer mln_plugin.vertex_buffer_destroy(vertices)
	indexes := mln_plugin.resources_create_indexes(res, {0, 1, 2, 1, 2, 3}) or_return
	defer mln_plugin.index_buffer_destroy(indexes)
	attrs := [?]mln_plugin.Vertex_Attribute{{"pos", .Short2, 0}}
	bindings := [?]mln_plugin.Vertex_Binding{{buffer = vertices, stride = size_of([2]i16), attributes = attrs[:]}}
	bound: [dynamic; 3]mln_plugin.Mesh_Desc_Texture
	append(&bound, mln_plugin.Mesh_Desc_Texture{instance.slots.image, textures.image})
	if textures.other != nil {
		append(&bound, mln_plugin.Mesh_Desc_Texture{instance.slots.other, textures.other})
	}
	if textures.original != nil {
		append(&bound, mln_plugin.Mesh_Desc_Texture{instance.slots.original, textures.original})
	}
	color_mode := mln_plugin.Color_Mode.Alpha_Blended if blends else .Unblended
	ranges := [?]mln_plugin.Draw_Range{mln_plugin.draw_range_indexes(6)}
	desc := mln_plugin.Mesh_Desc {
		program            = instance.program,
		projection_variant = .Mercator,
		extra_defines      = pass_variant_defines(variant),
		color_mode         = color_mode,
		cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
		draw_mode          = mln_plugin.Draw_Mode_Triangles{},
		vertex_bindings    = bindings[:],
		vertex_count       = len(corners),
		indexes            = indexes,
		ranges             = ranges[:],
		textures           = bound[:],
	}
	mesh := mln_plugin.resources_create_mesh(res, &desc) or_return
	pass := Pass_Mesh {
		textures = textures,
		variant  = variant,
		blends   = blends,
		mesh     = mesh,
	}
	textures = {}
	if index == len(instance.passes) {
		append(&instance.passes, pass)
	} else {
		pass_mesh_destroy(&instance.passes[index])
		instance.passes[index] = pass
	}
	return nil
}
