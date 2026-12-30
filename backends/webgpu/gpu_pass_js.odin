package mln_backends_webgpu

// The passes of a `Web_Gpu`: its draws become commands, which reach the browser
// together. A run of draws that frames repeat becomes a render bundle.

import "core:fmt"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// A `GPURenderBundle` in the list that `executeBundles` takes.
@(private)
Bundle :: struct {
	using arc: support.Arc,
	object:    Object, // Owned.
}

@(private = "file")
bundle_destroy :: proc(self: ^Bundle) {
	web.object_destroy(&self.object)
}

@(private)
bundle_release :: proc(self: ^^Bundle) {
	support.arc_release(self^)
}

// The buffers and bind groups that a pass or bundle has set, which geometry and
// bindings of others may share. Make one with `bound_make`; free it with
// `bound_destroy`.
@(private)
Bound :: struct {
	vertex_buffers: [dynamic]Vertex_Buffer, // Owned.
	index_buffer:   Object, // Borrowed: compared alone.
	// The set groups; the zero object where none is. Borrowed: compared alone, and
	// forgotten once bindings go, since another group may get the number.
	groups:         [BIND_GROUPS]Object,
	// The layouts of the bindings that set them. Borrowed: compared alone.
	layouts:        [BIND_GROUPS]Object,
}

@(private, require_results)
bound_make :: proc(allocator := context.allocator) -> Bound {
	return {vertex_buffers = make([dynamic]Vertex_Buffer, allocator)}
}

@(private)
bound_destroy :: proc(self: ^Bound) {
	delete(self.vertex_buffers)
	self^ = {}
}

@(private = "file")
bound_clear :: proc(self: ^Bound) {
	clear(&self.vertex_buffers)
	self.index_buffer = {}
	self.groups = {}
	self.layouts = {}
}

// The format and the samples of an attachment, which a render bundle is compatible with.
@(private)
Attachment_Code :: distinct u32

@(private = "file")
attachment_code :: proc(format: Maybe(mln_gfx.Texture_Format), sample_count: u8) -> Maybe(Attachment_Code) {
	known, ok := format.?
	return Attachment_Code(u32(known) << 8 | u32(sample_count)) if ok else nil
}

// The dynamic state that the pending draws share. nil is what none of their
// pipelines reads.
@(private = "file")
Pending_Dynamic :: struct {
	depth_range:       mln_gfx.Depth_Range,
	scissor:           mln_gfx.Scissor,
	stencil_reference: Maybe(u8),
	blend_constant:    Maybe(mln_gfx.Rgba),
}

// Whether draws that read `a` and `b` of a dynamic state can share it: nil is that
// of draws that read none.
@(private = "file", require_results)
dynamic_agrees :: proc(a, b: Maybe($T)) -> bool {
	return a == nil || b == nil || a == b
}

// The pass between a `begin_pass` and its `end_pass`.
@(private)
Open_Pass :: struct {
	pass:                 Object, // Owned.
	state:                mln_gfx.Pass_State(mln_gfx.Geometry_Id),
	color_format:         Maybe(mln_gfx.Texture_Format),
	depth_stencil_format: Maybe(mln_gfx.Texture_Format),
	sample_count:         u8,
	// The dynamic state of `Web_Gpu.pending_draws`, nil once it is set.
	pending_dynamic:      Maybe(Pending_Dynamic),
	// The greatest index of the pending draws that read it from the index table.
	max_index:            Maybe(u32),
}

// Appends a command. Its operands are `u32`s, objects, or floats' bits.
@(private = "file")
emit :: proc(commands: ^[dynamic]u32, command: Command, operands: ..u32) {
	append(commands, u32(command))
	append(commands, ..operands)
}

// Sends the pass's commands to the browser.
@(private = "file")
web_gpu_run_commands :: proc(self: ^Web_Gpu, pass: Object) {
	if len(self.commands) == 0 {
		return
	}
	pass_run(pass, raw_data(self.commands), i32(len(self.commands)))
	clear(&self.commands)
	for bundle in self.recorded {
		support.arc_release(bundle)
	}
	clear(&self.recorded)
}

// Sends the open pass's draws so far to the browser. Nothing without a pass.
@(private)
web_gpu_flush_pass :: proc(self: ^Web_Gpu) -> mln_gfx.Gpu_Error {
	open, has_pass := &self.pass.?
	if !has_pass {
		return nil
	}
	web_gpu_flush_pending_draws(self, open) or_return
	web_gpu_run_commands(self, open.pass)
	return nil
}

@(private = "file")
web_gpu_set_dynamic :: proc(self: ^Web_Gpu, open: ^Open_Pass, pending: Pending_Dynamic) {
	commands := &self.commands
	// What the draws don't read stays as it is.
	last := open.state.dynamic_.? or_else {}
	dynamic_ := mln_gfx.Dynamic_State {
		depth_range       = pending.depth_range,
		scissor           = pending.scissor,
		stencil_reference = pending.stencil_reference.? or_else last.stencil_reference,
		blend_constant    = pending.blend_constant.? or_else last.blend_constant,
		// WebGPU draws every line one pixel wide.
		line_width        = 1,
	}
	changes := mln_gfx.pass_state_update_dynamic(&open.state, dynamic_)
	if range, ok := changes.depth_range.?; ok {
		size := open.state.target.size
		emit(commands, .Set_Viewport, size.width, size.height, transmute(u32)range.near, transmute(u32)range.far)
	}
	if s, ok := changes.scissor.?; ok {
		emit(commands, .Set_Scissor, s.x, s.y, s.width, s.height)
	}
	if reference, ok := changes.stencil_reference.?; ok {
		emit(commands, .Set_Stencil_Reference, u32(reference))
	}
	if c, ok := changes.blend_constant.?; ok {
		words := transmute([4]u32)c
		emit(commands, .Set_Blend_Constant, ..words[:])
	}
}

// Turns the pending draws into commands: of their own, or of the bundle that has
// them.
@(private = "file")
web_gpu_flush_pending_draws :: proc(self: ^Web_Gpu, open: ^Open_Pass) -> mln_gfx.Gpu_Error {
	draws := self.pending_draws[:]
	if len(draws) == 0 {
		return nil
	}
	defer clear(&self.pending_draws)
	if pending, ok := open.pending_dynamic.?; ok {
		open.pending_dynamic = nil
		web_gpu_set_dynamic(self, open, pending)
	}
	if index, ok := open.max_index.?; ok {
		open.max_index = nil
		if table, has_table := &self.index_table.?; has_table && !index_table_contains(table, index) {
			// The commands so far may name the table's bind group.
			web_gpu_run_commands(self, open.pass)
			index_table_reserve(table, &self.device, index, &self.deferred)
			mln_gfx.webgpu_bundle_cache_clear(&self.bundles)
		}
	}

	bundle: ^Bundle
	if len(draws) >= mln_gfx.WEBGPU_MIN_BUNDLE_DRAWS {
		formats := mln_gfx.Webgpu_Bundle_Formats(Attachment_Code) {
			color         = attachment_code(open.color_format, open.sample_count),
			depth_stencil = attachment_code(open.depth_stencil_format, open.sample_count),
		}
		found, cached, hash_ := mln_gfx.webgpu_bundle_cache_lookup(&self.bundles, formats, draws)
		switch found {
		case .First_Sight:
		case .Hit:
			bundle = cached^
		case .Promote:
			commands := make([dynamic]u32, context.temp_allocator)
			bound := bound_make(context.temp_allocator)
			set: Draw_Ids
			web_gpu_encode_draws(self, &commands, &set, &bound, draws) or_return
			object := bundle_record(
				device_object(&self.device),
				format_code(open.color_format),
				format_code(open.depth_stencil_format),
				u32(open.sample_count),
				raw_data(commands),
				i32(len(commands)),
			)
			bundle = mln_gfx.webgpu_bundle_cache_insert(
				&self.bundles,
				hash_,
				formats,
				draws,
				support.arc_create(Bundle{object = object}, bundle_destroy, self.allocator),
			)^
		}
	}
	if bundle != nil {
		append(&self.recorded, support.arc_clone(bundle))
		emit(&self.commands, .Execute_Bundle, u32(bundle.object))
		// A bundle leaves a pass without all it sets but its dynamic state.
		open.state.pipeline = nil
		open.state.bindings = nil
		open.state.global_index = nil
		open.state.geometry = nil
		bound_clear(&self.bound)
		return nil
	}
	set := Draw_Ids {
		pipeline     = open.state.pipeline,
		bindings     = open.state.bindings,
		global_index = open.state.global_index,
		geometry     = open.state.geometry,
	}
	err := web_gpu_encode_draws(self, &self.commands, &set, &self.bound, draws)
	open.state.pipeline = set.pipeline
	open.state.bindings = set.bindings
	open.state.global_index = set.global_index
	open.state.geometry = set.geometry
	return err
}

// What the last draw of a pass or bundle set, nil where nothing is.
@(private = "file")
Draw_Ids :: struct {
	pipeline:     Maybe(mln_gfx.Pipeline_Id),
	bindings:     Maybe(mln_gfx.Bindings_Id),
	global_index: Maybe(u32),
	geometry:     Maybe(mln_gfx.Geometry_Id),
}

// Appends the commands of `draws` to `commands`, but what `set` and `bound` say
// is set already, and has them say what is now.
@(private = "file")
web_gpu_encode_draws :: proc(
	self: ^Web_Gpu,
	commands: ^[dynamic]u32,
	set: ^Draw_Ids,
	bound: ^Bound,
	draws: []mln_gfx.Webgpu_Bundle_Draw,
) -> mln_gfx.Gpu_Error {
	for draw in draws {
		pipeline := mln_gfx.slot_map_require(&self.pipelines, draw.pipeline) or_return
		bindings := mln_gfx.slot_map_require(&self.bindings, draw.bindings) or_return
		geometry := mln_gfx.slot_map_require(&self.geometries, draw.geometry) or_return
		if set.pipeline != draw.pipeline {
			set.pipeline = draw.pipeline
			emit(commands, .Set_Pipeline, u32(pipeline.pipeline))
		}
		if set.bindings != draw.bindings {
			set.bindings = draw.bindings
			// The groups are set again from the first whose layout differs, since
			// graphics APIs below WebGPU forget them there.
			for layout, slot in bindings.layouts {
				if bound.layouts[slot] != layout {
					for other in slot ..< BIND_GROUPS {
						bound.groups[other] = {}
						bound.layouts[other] = bindings.layouts[other]
					}
					break
				}
			}
			for group, slot in bindings.groups {
				if group != nil && bound.groups[slot] != group.object {
					bound.groups[slot] = group.object
					emit(commands, .Set_Bind_Group, u32(slot), u32(group.object))
				}
			}
		}
		switch index in bindings.index {
		case mln_gfx.Webgpu_Draw_Index_Immediate:
			if set.global_index != draw.global_index {
				set.global_index = draw.global_index
				emit(commands, .Set_Draw_Index, draw.global_index)
			}
		case mln_gfx.Webgpu_Draw_Index_Uniform:
			// Set also where a draw repeats the last one's index, as the ranges
			// of one mesh do. A dynamic offset lasts until the next
			// `setBindGroup`, but in the render bundles of Safari versions
			// without the fix below, only until the next draw, and the one after
			// it reads index 0.
			// Spec: https://gpuweb.github.io/gpuweb/#dom-gpubindingcommandsmixin-setbindgroup
			// Fix: https://commits.webkit.org/326480@main
			table, has_table := &self.index_table.?
			if !has_table || !index_table_contains(table, draw.global_index) {
				return mln_gfx.Gpu_Error_Invalid("missing draw index")
			}
			offset := draw.global_index * table.stride
			emit(commands, .Set_Bind_Group_Dynamic, u32(index), u32(table.bind_group), offset)
			if int(index) < len(bound.groups) {
				bound.groups[index] = {}
			}
		}
		if set.geometry != draw.geometry {
			set.geometry = draw.geometry
			for vertex_buffer, slot in geometry.vertex_buffers {
				if slot < len(bound.vertex_buffers) && bound.vertex_buffers[slot] == vertex_buffer {
					continue
				}
				emit(
					commands,
					.Set_Vertex_Buffer,
					u32(slot),
					u32(vertex_buffer.buffer),
					vertex_buffer.offset,
					vertex_buffer.size,
				)
				// The slots before are set, so this one is at most the next.
				_, _ = assign_at(&bound.vertex_buffers, slot, vertex_buffer)
			}
			if bound.index_buffer != geometry.index_buffer {
				bound.index_buffer = geometry.index_buffer
				emit(commands, .Set_Index_Buffer, u32(geometry.index_buffer))
			}
		}
		emit(
			commands,
			.Draw_Indexed,
			draw.index_count,
			draw.instance_count,
			geometry.first_index + draw.first_index,
			draw.base_vertex,
			draw.first_instance,
		)
	}
	return nil
}

// Has the open pass set the groups of its next draw again, since the number of a
// group that is about to go may become that of another. Nothing without a pass.
@(private)
web_gpu_forget_groups :: proc(self: ^Web_Gpu) {
	if open, has_pass := &self.pass.?; has_pass {
		open.state.bindings = nil
		self.bound.groups = {}
	}
}

@(private)
web_gpu_begin_pass :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a pass")
	}
	target := mln_gfx.check_pass(desc, web_gpu_texture_info, rawptr(self)) or_return
	clears := [6]f32 {
		4 = 1,
	}
	color, resolve, depth: Object
	clear_color, store_color: bool
	ops: Depth_Ops
	color_format, depth_stencil_format: Maybe(mln_gfx.Texture_Format)
	sample_count := u8(1)
	if attachment, ok := desc.color.?; ok {
		texture := mln_gfx.slot_map_require(&self.textures, attachment.texture) or_return
		color, color_format = texture_attachment(texture), texture.format
		sample_count = texture.sample_count
		store_color = attachment.store == .Store
		if id, resolves := attachment.resolve_target.?; resolves {
			target_texture := mln_gfx.slot_map_require(&self.textures, id) or_return
			resolve = texture_attachment(target_texture)
		}
		if c, clears_color := attachment.load.(mln_gfx.Rgba); clears_color {
			clears[0], clears[1], clears[2], clears[3] = c.r, c.g, c.b, c.a
			clear_color = true
		}
	}
	if attachment, ok := &desc.depth_stencil.?; ok {
		texture := mln_gfx.slot_map_require(&self.textures, attachment.texture) or_return
		stencil := false
		if format, known := texture.format.?; known {
			stencil = mln_gfx.texture_format_has_stencil(format)
		}
		if depth_clear, clears_depth := attachment.depth.(f32); clears_depth {
			ops += {.Clear_Depth}
			clears[4] = depth_clear
		}
		if attachment.depth_store == .Store {
			ops += {.Store_Depth}
		}
		if stencil {
			ops += {.Has_Stencil}
			if value, clears_stencil := attachment.stencil.(u32); clears_stencil {
				ops += {.Clear_Stencil}
				clears[5] = f32(value)
			}
			if attachment.stencil_store == .Store {
				ops += {.Store_Stencil}
			}
		}
		if texture.transient &&
		   (.Clear_Depth not_in ops ||
				   .Store_Depth in ops ||
				   (stencil && (.Clear_Stencil not_in ops || .Store_Stencil in ops))) {
			web_gpu_give_memory(self, texture)
		}
		depth, depth_stencil_format = texture_attachment(texture), texture.format
		sample_count = texture.sample_count
	}
	clear(&self.commands)
	bound_clear(&self.bound)
	self.pass = Open_Pass {
		pass                 = pass_begin(
			web_gpu_encoder(self),
			color,
			b32(clear_color),
			b32(store_color),
			resolve,
			depth,
			ops,
			&clears,
		),
		state                = mln_gfx.pass_state_with_dynamic(
			mln_gfx.Geometry_Id,
			target,
			// What WebGPU has at a pass's start.
			mln_gfx.Dynamic_State {
				depth_range = {near = 0, far = 1},
				scissor = mln_gfx.scissor_whole(target.size),
				line_width = 1,
			},
		),
		color_format         = color_format,
		depth_stencil_format = depth_stencil_format,
		sample_count         = sample_count,
	}
	return nil
}

// Replaces the transient `texture` with one that passes can store and load, as a
// composite does that suspends the main pass. The passes before discarded what
// they drew, so there is nothing to copy.
@(private)
web_gpu_give_memory :: proc(self: ^Web_Gpu, texture: ^Texture) {
	append(&self.deferred, texture.texture)
	web.object_destroy(&texture.view)
	texture.texture = texture_create(
		device_object(&self.device),
		texture.size.width,
		texture.size.height,
		1,
		u32(texture.sample_count),
		format_code(texture.format),
		{.Render_Attachment},
	)
	texture.view = texture_view_create(texture.texture, 0, 0)
	texture.transient = false
}

@(private)
web_gpu_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	open, has_pass := &self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("a draw")
	}
	pipeline := mln_gfx.slot_map_require(&self.pipelines, draw.pipeline) or_return
	bindings := mln_gfx.slot_map_require(&self.bindings, draw.bindings) or_return
	geometry := mln_gfx.slot_map_require(&self.geometries, draw.geometry) or_return
	target := &open.state.target
	mln_gfx.check_draw(draw, target.targets, &pipeline.tags, &bindings.tags, &geometry.tags) or_return
	_, indexed := bindings.index.(mln_gfx.Webgpu_Draw_Index_Uniform)
	if indexed {
		table, has_table := &self.index_table.?
		if !has_table || !index_table_supports(table, draw.global_index) {
			return mln_gfx.Gpu_Error_Invalid(
				fmt.tprintf("draw index %d exceeds the device buffer limit", draw.global_index),
			)
		}
	}
	dynamic_ := Pending_Dynamic {
		depth_range = draw.dynamic_.depth_range,
		scissor     = mln_gfx.scissor_clamp(draw.dynamic_.scissor, target.size),
	}
	if pipeline.reads_stencil_reference {
		dynamic_.stencil_reference = draw.dynamic_.stencil_reference
	}
	if pipeline.reads_blend_constant {
		dynamic_.blend_constant = draw.dynamic_.blend_constant
	}
	if pending, ok := open.pending_dynamic.?; ok {
		if pending.depth_range == dynamic_.depth_range &&
		   pending.scissor == dynamic_.scissor &&
		   dynamic_agrees(pending.stencil_reference, dynamic_.stencil_reference) &&
		   dynamic_agrees(pending.blend_constant, dynamic_.blend_constant) {
			if dynamic_.stencil_reference == nil {
				dynamic_.stencil_reference = pending.stencil_reference
			}
			if dynamic_.blend_constant == nil {
				dynamic_.blend_constant = pending.blend_constant
			}
		} else {
			web_gpu_flush_pending_draws(self, open) or_return
		}
	}
	open.pending_dynamic = dynamic_
	if indexed {
		open.max_index = max(open.max_index.? or_else 0, draw.global_index)
	}
	append(&self.pending_draws, mln_gfx.webgpu_bundle_draw_from_draw(draw))
	return nil
}

@(private)
web_gpu_lend :: proc(gpu: ^mln_gfx.Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	web_gpu_flush_pass(self) or_return
	device, queue := device_object(&self.device), device_queue(&self.device)
	open, has_pass := &self.pass.?
	if !has_pass {
		lent := Custom_Layer_Encoder{device, queue, web_gpu_encoder(self)}
		f.call(f.env, lent)
		return nil
	}
	color_format, has_color := open.color_format.?
	if !has_color {
		return mln_gfx.Gpu_Error_Unsupported("custom layer in a depth-only pass")
	}
	lent := Custom_Layer_Pass {
		device               = device,
		queue                = queue,
		pass                 = open.pass,
		color_format         = color_format,
		depth_stencil_format = open.depth_stencil_format,
		sample_count         = int(open.sample_count),
	}
	f.call(f.env, lent)
	mln_gfx.pass_state_forget(&open.state)
	bound_clear(&self.bound)
	return nil
}

@(private)
web_gpu_end_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Web_Gpu, "gpu")
	web_gpu_flush_pass(self) or_return
	open, has_pass := self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("the end of a pass")
	}
	self.pass = nil
	pass_end(open.pass)
	return nil
}
