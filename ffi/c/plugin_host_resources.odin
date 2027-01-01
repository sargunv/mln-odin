package mln_ffi_c

@(require) import "core:slice" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_gfx "mln:gfx" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins

// Renderer-thread GPU resources, meshes, ground heights, draw submission, and
// `mln_engine.After_Gpu` lifecycle host calls (`0x0105..0x0107`,
// `0x0700..0x0812`).

when FEATURE_PLUGINS {
	// Scoped resources & draws wrappers

	// Borrowed until the enclosing synchronous callback returns.
	@(private)
	borrow_resources :: proc(handle: u64) -> (res: ^mln_engine.Resources, err: Error) {
		return borrow_entry(^mln_engine.Resources, handle, "resources")
	}

	// Borrowed until the enclosing synchronous `prepare` callback returns.
	@(private = "file")
	borrow_draws :: proc(handle: u64) -> (draws: ^mln_engine.Draws, err: Error) {
		return borrow_entry(^mln_engine.Draws, handle, "draws")
	}

	// Conversion helpers

	@(private, require_results)
	to_channel_type :: proc(ty: mln_plugin_abi.Wire_Texture_Channel_Type) -> mln_gfx.Texture_Channel_Data_Type {
		switch ty {
		case .Unsigned_Byte:
			return .Unsigned_Byte
		case .Half_Float:
			return .Half_Float
		case .Float:
			return .Float
		}
		return .Unsigned_Byte
	}

	@(private, require_results)
	from_channel_type :: proc(ty: mln_gfx.Texture_Channel_Data_Type) -> mln_plugin_abi.Wire_Texture_Channel_Type {
		switch ty {
		case .Unsigned_Byte:
			return .Unsigned_Byte
		case .Half_Float:
			return .Half_Float
		case .Float:
			return .Float
		}
		return .Unsigned_Byte
	}

	@(private, require_results)
	to_color_mode :: proc(mode: mln_plugin_abi.Wire_Color_Mode) -> mln_gfx.Color_Mode {
		switch mode {
		case .Alpha_Blended:
			return mln_gfx.COLOR_MODE_ALPHA_BLENDED
		case .Destination_Over:
			return mln_gfx.COLOR_MODE_DESTINATION_OVER
		case .Unblended:
			return mln_gfx.COLOR_MODE_UNBLENDED
		case .Additive:
			return mln_gfx.COLOR_MODE_ADDITIVE
		case .Disabled:
			return {}
		}
		return mln_gfx.COLOR_MODE_ALPHA_BLENDED
	}

	@(private, require_results)
	to_cull_face_mode :: proc(mode: mln_plugin_abi.Wire_Cull_Face_Mode) -> mln_gfx.Cull_Face_Mode {
		to_side :: proc(side: mln_plugin_abi.Wire_Cull_Face_Side) -> mln_gfx.Cull_Face_Side_Type {
			switch side {
			case .Back:
				return .Back
			case .Front:
				return .Front
			case .Front_And_Back:
				return .Front_And_Back
			}
			return {}
		}
		return {
			enabled = mode.enabled,
			side = to_side(mode.side),
			winding = .Counter_Clockwise if mode.winding == .Ccw else .Clockwise,
		}
	}

	@(private, require_results)
	to_draw_mode :: proc(mode: mln_plugin_abi.Wire_Draw_Mode) -> mln_gfx.Draw_Mode {
		clamped :: proc(s: f32) -> f32 {
			return s if s > 0.0 else 1.0
		}
		switch s in mode {
		case mln_plugin_abi.Wire_Draw_Mode_Triangles:
			return mln_gfx.DRAW_MODE_TRIANGLES
		case mln_plugin_abi.Wire_Draw_Mode_Triangle_Strip:
			return {kind = .Triangle_Strip, size = 0.0}
		case mln_plugin_abi.Wire_Draw_Mode_Triangle_Fan:
			return {kind = .Triangle_Fan, size = 0.0}
		case mln_plugin_abi.Wire_Draw_Mode_Lines:
			return {kind = .Lines, size = clamped(f32(s))}
		case mln_plugin_abi.Wire_Draw_Mode_Line_Loop:
			return {kind = .Line_Loop, size = clamped(f32(s))}
		case mln_plugin_abi.Wire_Draw_Mode_Line_Strip:
			return {kind = .Line_Strip, size = clamped(f32(s))}
		case mln_plugin_abi.Wire_Draw_Mode_Points:
			return {kind = .Points, size = clamped(f32(s))}
		}
		return mln_gfx.DRAW_MODE_TRIANGLES
	}

	@(private, require_results)
	to_texture_format :: proc(fmt_: mln_plugin_abi.Wire_Texture_Format) -> mln_gfx.Texture_Format {
		switch fmt_ {
		case .Rgba8_Unorm:
			return .Rgba8_Unorm
		case .R8_Unorm:
			return .R8_Unorm
		case .R16_Float:
			return .R16_Float
		case .R32_Float:
			return .R32_Float
		case .Rgba16_Float:
			return .Rgba16_Float
		case .Rgba32_Float:
			return .Rgba32_Float
		}
		return .Rgba8_Unorm
	}

	@(private, require_results)
	to_sampler :: proc(s: mln_plugin_abi.Wire_Sampler_State) -> mln_gfx.Sampler_State {
		wrap :: proc(w: mln_plugin_abi.Wire_Texture_Wrap) -> mln_gfx.Texture_Wrap_Type {
			return .Repeat if w == .Repeat else .Clamp
		}
		return {
			filter = .Linear if s.filter == .Linear else .Nearest,
			wrap_u = wrap(s.wrap_u),
			wrap_v = wrap(s.wrap_v),
			max_anisotropy = max(s.max_anisotropy, 1),
			mipmapped = s.mipmapped,
		}
	}

	@(private, require_results)
	to_layer_blend :: proc(blend: mln_plugin_abi.Wire_Layer_Blend) -> mln_style.Layer_Blend_Type {
		switch blend {
		case .Normal:
			return .Normal
		case .Multiply:
			return .Multiply
		case .Screen:
			return .Screen
		case .Overlay:
			return .Overlay
		case .Darken:
			return .Darken
		case .Lighten:
			return .Lighten
		case .Color_Dodge:
			return .Color_Dodge
		case .Color_Burn:
			return .Color_Burn
		case .Hard_Light:
			return .Hard_Light
		case .Soft_Light:
			return .Soft_Light
		case .Difference:
			return .Difference
		case .Exclusion:
			return .Exclusion
		case .Hue:
			return .Hue
		case .Saturation:
			return .Saturation
		case .Color:
			return .Color
		case .Luminosity:
			return .Luminosity
		case .Plus_Lighter:
			return .Plus_Lighter
		}
		return .Normal
	}

	@(private)
	to_draw_options :: proc(opts: mln_plugin_abi.Wire_Draw_Options) -> (value: mln_engine.Draw, err: Error) {
		depth: mln_engine.Depth
		switch d in opts.depth {
		case mln_plugin_abi.Wire_Depth_Mode_Layer:
			mask: mln_gfx.Depth_Mask_Type = .Read_Write if d.write else .Read_Only
			sub_layer: mln_engine.Sub_Layer
			switch d.sub_layer {
			case 0:
				sub_layer = .L0
			case 1:
				sub_layer = .L1
			case 2:
				sub_layer = .L2
			case:
				return {}, error_invalid_argument("depth sub_layer must be below 3")
			}
			depth = mln_engine.Depth_Layer {
				sub_layer = sub_layer,
				mask      = mask,
			}
		case mln_plugin_abi.Wire_Depth_Mode_Off:
			depth = mln_engine.Depth_Off{}
		case mln_plugin_abi.Wire_Depth_Mode_Volume:
			depth = mln_engine.Depth_Volume {
				mask = .Read_Write if d.write else .Read_Only,
			}
		}
		return {order = opts.order, opaque = opts.opaque, depth = depth, clip = opts.clip}, nil
	}

	// Returns memory from `allocator`; free it with
	// `mln_engine.vertex_binding_destroy`.
	@(private = "file")
	convert_vertex_binding :: proc(
		owner: Handle_Owner,
		program: ^mln_gfx.Program,
		binding: ^mln_plugin_abi.Wire_Vertex_Binding,
		allocator := context.allocator,
	) -> (
		value: mln_engine.Vertex_Binding,
		err: Error,
	) {
		if binding.stride == 0 {
			return {}, error_invalid_argument("vertex_binding.stride must not be zero")
		}
		buf := render_handle_required(
			owner,
			binding.buffer_handle,
			vertex_buffers_of,
			mln_engine.vertex_buffer_clone,
			"vertex_buffer",
		) or_return
		defer mln_engine.vertex_buffer_destroy(&buf)
		attrs := make([dynamic]mln_engine.Vertex_Attribute, 0, len(binding.attributes), allocator)
		defer if err != nil {
			delete(attrs)
		}
		for raw in binding.attributes {
			static_name := resolve_attribute_name(program, raw.name) or_return
			format := wire_to_attribute_format(raw.format)
			append(&attrs, mln_engine.Vertex_Attribute{name = static_name, format = format, offset = raw.offset})
		}
		made := mln_engine.vertex_binding_make(&buf, binding.stride, attrs)
		return mln_engine.vertex_binding_starting_at(made, binding.first_vertex), nil
	}

	// 0x0700: GPU resources

	// A reply of one handle or number.
	@(private, require_results)
	u64_reply :: proc(value: u64) -> Host_Reply {
		bytes_ := mln_plugin_abi.encode_u64(value)
		return {reply = slice.clone_to_dynamic(bytes_[:])}
	}

	// The maps of the render thread's tables, for `insert_render_handle`,
	// `render_handle_cloned` and `release_render_handle`.

	@(private, require_results)
	vertex_buffers_of :: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Vertex_Buffer) {
		return &tables.vertex_buffers
	}

	@(private, require_results)
	index_buffers_of :: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Index_Buffer) {
		return &tables.index_buffers
	}

	@(private, require_results)
	textures_of :: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Texture) {
		return &tables.textures
	}

	@(private = "file", require_results)
	targets_of :: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Target) {
		return &tables.targets
	}

	@(private, require_results)
	paint_attributes_of :: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Paint_Attributes) {
		return &tables.paint_attributes
	}

	@(private = "file", require_results)
	meshes_of :: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Objects_Mesh) {
		return &tables.meshes
	}

	@(private = "file", require_results)
	ground_heights_of :: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Ground_Heights) {
		return &tables.ground_heights
	}

	// Puts `value` in the calling thread's render handle tables and returns its new
	// handle. Takes ownership of `value`.
	@(private, require_results)
	insert_render_handle :: proc(
		owner: Handle_Owner,
		value: $T,
		map_: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(T),
	) -> u64 {
		id := next_handle()
		owned_handle_map_insert(map_(render_handles()), owner, id, value)
		return id
	}

	// A clone of what `handle` names in the calling thread's render handle tables.
	@(private = "file")
	render_handle_cloned :: proc(
		owner: Handle_Owner,
		handle: u64,
		map_: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map($T),
		clone: proc(value: ^T) -> T,
	) -> (
		value: T,
		ok: bool,
	) {
		entry := owned_handle_map_get(map_(render_handles()), owner, handle)
		if entry == nil {
			return {}, false
		}
		return clone(entry), true
	}

	// `render_handle_cloned` that fails for a handle that names nothing, which the
	// message calls an unknown `name` handle.
	@(private = "file")
	render_handle_required :: proc(
		owner: Handle_Owner,
		handle: u64,
		map_: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map($T),
		clone: proc(value: ^T) -> T,
		name: string,
	) -> (
		value: T,
		err: Error,
	) {
		cloned, ok := render_handle_cloned(owner, handle, map_, clone)
		if !ok {
			return {}, error_invalid_argumentf("unknown %s handle %d", name, handle)
		}
		return cloned, nil
	}

	// Borrowed: valid until the calling thread's meshes change.
	@(private = "file")
	borrow_mesh :: proc(owner: Handle_Owner, handle: u64) -> (mesh: ^mln_engine.Objects_Mesh, err: Error) {
		mesh = owned_handle_map_get(&render_handles().meshes, owner, handle)
		if mesh == nil {
			return nil, error_invalid_argumentf("unknown mesh handle %d", handle)
		}
		return mesh, nil
	}

	// The program that the mesh `mesh_handle` draws with.
	@(private = "file")
	mesh_program :: proc(owner: Handle_Owner, mesh_handle: u64) -> (program: ^mln_gfx.Program, err: Error) {
		mesh := borrow_mesh(owner, mesh_handle) or_return
		return mesh.program, nil
	}

	// What `mesh_desc` and `mesh_set_paint` read of the paint attributes
	// `paint_handle`: their uniforms, and clones of their bindings from `allocator`,
	// each of which, and the list, the caller owns.
	@(private = "file")
	paint_attributes_parts :: proc(
		owner: Handle_Owner,
		paint_handle: u64,
		allocator := context.allocator,
	) -> (
		uniforms: mln_engine.Uniforms,
		bindings: []mln_engine.Vertex_Binding,
		err: Error,
	) {
		p := owned_handle_map_get(&render_handles().paint_attributes, owner, paint_handle)
		if p == nil {
			return {}, nil, error_invalid_argumentf("unknown paint_attributes handle %d", paint_handle)
		}
		clones := make([dynamic]mln_engine.Vertex_Binding, allocator)
		it := mln_engine.paint_attributes_bindings(p)
		for binding in mln_engine.paint_attributes_bindings_next(&it) {
			append(&clones, mln_engine.vertex_binding_clone(binding, allocator))
		}
		return p.uniforms, clones[:], nil
	}

	// A failure with the text of `error` after `prefix`. nil maps to nil.
	@(private = "file", require_results)
	gpu_failure :: proc(prefix: string, error: mln_gfx.Gpu_Error) -> Error {
		if error == nil {
			return nil
		}
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, prefix)
		strings.write_string(&message, ": ")
		mln_gfx.gpu_error_format(&message, error)
		return error_failed(strings.to_string(message))
	}

	@(private = "file")
	to_texture_slot :: proc(slot: u32) -> (value: mln_gfx.Texture_Slot, err: Error) {
		texture_slot, slot_err := mln_gfx.texture_slot_try_from_u32(slot)
		if out_of_range, failed := slot_err.?; failed {
			message := strings.builder_make(context.temp_allocator)
			mln_gfx.texture_slot_out_of_range_format(&message, out_of_range)
			return {}, error_invalid_argument(strings.to_string(message))
		}
		return texture_slot, nil
	}

	@(private)
	create_vertices :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Create_Vertices_Req, req) or_return
		plugin_error(mln_engine.validate_vertex_bytes(payload, int(decoded.vertex_count), decoded.stride)) or_return
		buf: mln_engine.Vertex_Buffer
		if decoded.dynamic_ {
			buf = mln_engine.resources_dynamic_vertices(res, payload)
		} else {
			buf = mln_engine.resources_vertices(res, payload)
		}
		return u64_reply(insert_render_handle(owner, buf, vertex_buffers_of)), nil
	}

	@(private)
	update_vertices :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Handle_Req, req) or_return
		vb, known := render_handle_cloned(owner, decoded.handle, vertex_buffers_of, mln_engine.vertex_buffer_clone)
		if !known {
			return host_reply_wire(&mln_plugin_abi.Bool_Reply{value = false})
		}
		defer mln_engine.vertex_buffer_destroy(&vb)
		value := mln_plugin_abi.Bool_Reply {
			value = mln_engine.resources_update_vertices(res, &vb, payload),
		}
		return host_reply_wire(&value)
	}

	@(private)
	create_indexes :: proc(owner: Handle_Owner, handle: u64, payload: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		indexes, indexes_err := mln_plugin_abi.decode_u16_slice(payload, context.temp_allocator)
		abi_error(indexes_err) or_return
		buf := mln_engine.resources_indexes(res, indexes[:])
		return u64_reply(insert_render_handle(owner, buf, index_buffers_of)), nil
	}

	@(private)
	quad_indexes :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		return u64_reply(insert_render_handle(owner, mln_engine.resources_quad_indexes(res), index_buffers_of)), nil
	}

	@(private)
	create_texture :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Create_Texture_Req, req) or_return
		tex := mln_engine.resources_texture(res, to_texture_format(decoded.format), to_sampler(decoded.sampler))
		info := insert_texture_handle(owner, tex)
		return host_reply_wire(&info)
	}

	@(private = "file", require_results)
	texture_handle_clone :: proc(tex: ^mln_engine.Texture) -> mln_engine.Texture {
		return mln_engine.store_shared_clone(tex)
	}

	@(private = "file", require_results)
	index_buffer_clone :: proc(buf: ^mln_engine.Index_Buffer) -> mln_engine.Index_Buffer {
		return mln_engine.store_shared_clone(buf)
	}

	@(private)
	write_texture :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Write_Texture_Req, req) or_return
		tex := render_handle_required(
			owner,
			decoded.texture_handle,
			textures_of,
			texture_handle_clone,
			"texture",
		) or_return
		defer mln_engine.store_shared_destroy(&tex)
		size := mln_gfx.Size{decoded.width, decoded.height}
		if decoded.is_region {
			gpu_failure(
				"write_texture_region failed",
				mln_engine.resources_write_texture_region(res, &tex, payload, decoded.x, decoded.y, size),
			) or_return
		} else {
			gpu_failure("write_texture failed", mln_engine.resources_write_texture(res, &tex, payload, size)) or_return
		}
		return {}, nil
	}

	@(private)
	create_target :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Create_Target_Req, req) or_return
		clear_ := mln_gfx.Rgba {
			decoded.clear_color.r,
			decoded.clear_color.g,
			decoded.clear_color.b,
			decoded.clear_color.a,
		}
		size := mln_gfx.Size{decoded.width, decoded.height}
		target := mln_engine.resources_target(res, size, to_channel_type(decoded.channel_type), clear_)
		return u64_reply(insert_render_handle(owner, target, targets_of)), nil
	}

	@(private)
	target_set_size :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Target_Set_Size_Req, req) or_return
		target := render_handle_required(
			owner,
			decoded.target_handle,
			targets_of,
			mln_engine.target_clone,
			"target",
		) or_return
		defer mln_engine.target_destroy(&target)
		mln_engine.target_set_size(&target, res, {decoded.width, decoded.height})
		return {}, nil
	}

	@(private)
	target_holds :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Handle_Req, req) or_return
		target, known := render_handle_cloned(owner, decoded.handle, targets_of, mln_engine.target_clone)
		if !known {
			return host_reply_wire(&mln_plugin_abi.Bool_Reply{value = false})
		}
		defer mln_engine.target_destroy(&target)
		value := mln_plugin_abi.Bool_Reply {
			value = mln_engine.target_holds(&target, res),
		}
		return host_reply_wire(&value)
	}

	@(private)
	target_texture :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		tex: Maybe(mln_engine.Texture)
		if target := owned_handle_map_get(&render_handles().targets, owner, handle); target != nil {
			tex = mln_engine.store_shared_clone(&target.texture)
		}
		return optional_texture_reply(owner, tex)
	}

	@(private)
	create_mesh :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		desc := decode_req(mln_plugin_abi.Wire_Mesh_Desc, req) or_return
		made: mln_engine.Mesh_Desc
		// `resources_mesh` takes it over, which leaves nothing here to destroy.
		defer mln_engine.mesh_desc_destroy(&made)
		program := program_resolve(owner, desc.program_handle) or_return
		variant := to_projection_variant_wire(desc.projection_variant)
		made.color_mode = to_color_mode(desc.color_mode)
		made.cull_face_mode = to_cull_face_mode(desc.cull_face_mode)
		made.mode = to_draw_mode(desc.draw_mode)

		made.indexes = render_handle_required(
			owner,
			desc.indexes_handle,
			index_buffers_of,
			index_buffer_clone,
			"index_buffer",
		) or_return

		made.vertices = make([dynamic]mln_engine.Vertex_Binding, 0, len(desc.vertex_bindings) + 1)
		for &b in desc.vertex_bindings {
			append(&made.vertices, convert_vertex_binding(owner, program, &b) or_return)
		}

		if len(desc.instance_bindings) != 0 {
			made.instances = make([dynamic]mln_engine.Vertex_Binding, 0, len(desc.instance_bindings) + 1)
		}
		instances, instanced := &made.instances.?
		for &b in desc.instance_bindings {
			append(instances, convert_vertex_binding(owner, program, &b) or_return)
		}

		uniforms: mln_engine.Uniforms
		if paint_handle, ok := desc.paint_attributes_handle.?; ok {
			paint_bindings: []mln_engine.Vertex_Binding
			uniforms, paint_bindings = paint_attributes_parts(owner, paint_handle) or_return
			append(instances if instanced else &made.vertices, ..paint_bindings)
			delete(paint_bindings, context.allocator)
		}

		made.shader = mln_engine.resources_shader_key(res, program, uniforms, variant)
		for define in desc.extra_defines {
			if define == "" {
				continue
			}
			name, define_value, _ := support.split_once(define, "=")
			invalid: mln_gfx.Invalid_Define
			made.shader, invalid = mln_gfx.shader_key_with_named_define(made.shader, name, define_value)
			if invalid != nil {
				message := strings.builder_make(context.temp_allocator)
				strings.write_string(&message, "mesh_desc.extra_defines: ")
				mln_gfx.invalid_define_format(&message, invalid)
				return {}, error_invalid_argument(strings.to_string(message))
			}
		}

		made.ranges = make([dynamic]mln_engine.Draw_Range, 0, len(desc.ranges))
		for r in desc.ranges {
			append(
				&made.ranges,
				mln_engine.Draw_Range {
					first_index = r.first_index,
					index_count = r.index_count,
					base_vertex = r.base_vertex,
					first_instance = r.first_instance,
					instance_count = r.instance_count,
				},
			)
		}

		if len(desc.texture_handles) > mln_gfx.MAX_TEXTURES {
			return {}, error_invalid_argumentf("mesh_desc.texture_handles length (%d) exceeds maximum (%d)", len(desc.texture_handles), mln_gfx.MAX_TEXTURES)
		}
		for maybe_handle, slot in desc.texture_handles {
			tex_handle := maybe_handle.? or_continue
			made.textures[slot] = render_handle_required(
				owner,
				tex_handle,
				textures_of,
				texture_handle_clone,
				"texture",
			) or_return
		}

		made.vertex_count = int(desc.vertex_count)
		mesh := mln_engine.resources_mesh(res, made)
		made = {}
		seq := mln_engine.objects_mesh_seq(&mesh)
		info := mln_plugin_abi.Mesh_Info_Reply {
			handle = insert_render_handle(owner, mesh, meshes_of),
			seq    = seq,
		}
		return host_reply_wire(&info)
	}

	@(private)
	mesh_set_texture :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Mesh_Set_Texture_Req, req) or_return
		slot := to_texture_slot(decoded.slot) or_return
		tex: mln_engine.Texture
		defer mln_engine.store_shared_destroy(&tex)
		tex_handle, textured := decoded.texture_handle.?
		if textured {
			tex = render_handle_required(owner, tex_handle, textures_of, texture_handle_clone, "texture") or_return
		}
		mesh := borrow_mesh(owner, decoded.mesh_handle) or_return
		mln_engine.objects_mesh_set_texture(mesh, res, slot, &tex if textured else nil)
		return {}, nil
	}

	@(private)
	mesh_set_sampler :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Mesh_Set_Sampler_Req, req) or_return
		slot := to_texture_slot(decoded.slot) or_return
		mesh := borrow_mesh(owner, decoded.mesh_handle) or_return
		mln_engine.objects_mesh_set_sampler(mesh, res, slot, to_sampler(decoded.sampler))
		return {}, nil
	}

	@(private)
	mesh_set_paint :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Mesh_Set_Paint_Req, req) or_return
		_, bindings := paint_attributes_parts(owner, decoded.paint_handle) or_return
		defer {
			support.destroy_all(bindings[:], mln_engine.vertex_binding_destroy)
			delete(bindings, context.allocator)
		}
		if len(bindings) == 0 {
			return {}, nil
		}
		mesh := borrow_mesh(owner, decoded.mesh_handle) or_return
		for &binding in bindings {
			mln_engine.objects_mesh_set_paint(mesh, res, &binding)
		}
		return {}, nil
	}

	@(private)
	mesh_bind_vertices :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		res := borrow_resources(handle) or_return
		decoded := decode_req(mln_plugin_abi.Mesh_Bind_Vertices_Req, req) or_return
		program := mesh_program(owner, decoded.mesh_handle) or_return
		vb := convert_vertex_binding(owner, program, &decoded.binding) or_return
		defer mln_engine.vertex_binding_destroy(&vb)
		mesh := borrow_mesh(owner, decoded.mesh_handle) or_return
		mln_engine.objects_mesh_bind_vertices(mesh, res, &vb)
		return {}, nil
	}

	@(private)
	texture_clone :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		tex := render_handle_required(owner, handle, textures_of, texture_handle_clone, "texture") or_return
		info := insert_texture_handle(owner, tex)
		return host_reply_wire(&info)
	}

	@(private, require_results)
	vertex_buffer_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_render_handle(owner, handle, vertex_buffers_of)
	}

	@(private, require_results)
	index_buffer_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_render_handle(owner, handle, index_buffers_of)
	}

	@(private, require_results)
	texture_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_render_handle(owner, handle, textures_of)
	}

	@(private, require_results)
	target_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_render_handle(owner, handle, targets_of)
	}

	@(private, require_results)
	paint_attributes_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_render_handle(owner, handle, paint_attributes_of)
	}

	@(private, require_results)
	mesh_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_render_handle(owner, handle, meshes_of)
	}

	// 0x0105..0x0107: Ground heights

	// Creates a ground-heights cache in the render thread's handle table. `handle`
	// must be the borrowed `Resources` of a tile or prepare call: that pins
	// creation to the thread whose `GroundHeightsApply` calls find the cache.
	@(private)
	ground_heights_create :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		_ = borrow_resources(handle) or_return
		return u64_reply(insert_render_handle(owner, mln_engine.Ground_Heights{}, ground_heights_of)), nil
	}

	@(private, require_results)
	ground_heights_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_render_handle(owner, handle, ground_heights_of)
	}

	@(private)
	ground_heights_apply :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		decoded := decode_req(mln_plugin_abi.Ground_Heights_Apply_Req, req) or_return
		res := borrow_resources(decoded.resources_handle) or_return
		frame := borrow_frame(decoded.frame_handle) or_return
		tile := unwrapped_tile_id(decoded.tile_id) or_return
		program := mesh_program(owner, decoded.mesh_handle) or_return
		static_attr := resolve_attribute_name(program, decoded.attribute_name) or_return
		ground := frame.ground
		if ground == nil {
			return {}, nil
		}
		if len(payload) % 4 != 0 {
			return {}, error_invalid_argument("invalid ground_heights centers payload stride")
		}
		heights := owned_handle_map_get(&render_handles().ground_heights, owner, handle)
		if heights == nil {
			return {}, error_invalid_argumentf("unknown ground_heights handle %d", handle)
		}
		// Heights that are still valid need no centers.
		centers: [dynamic][2]i16
		if !mln_engine.ground_heights_is_valid_for(heights, ground, tile) {
			centers_err: mln_plugin_abi.Abi_Error
			centers, centers_err = mln_plugin_abi.decode_i16_pairs(payload, context.temp_allocator)
			abi_error(centers_err) or_return
		}
		// The table that keeps the heights outlives `context.allocator`.
		if vb, stood := mln_engine.ground_heights_stand(
			heights,
			res,
			ground,
			tile,
			centers[:],
			support.heap_allocator(),
		); stood {
			defer mln_engine.vertex_buffer_destroy(&vb)
			mesh := borrow_mesh(owner, decoded.mesh_handle) or_return
			binding := mln_engine.height_binding(&vb, static_attr)
			defer mln_engine.vertex_binding_destroy(&binding)
			mln_engine.objects_mesh_set_paint(mesh, res, &binding)
		}
		return {}, nil
	}

	// 0x0800: Draws & after GPU

	@(private = "file")
	Resolved_Group :: union #no_nil {
		Resolved_Group_Main,
		Resolved_Group_Shadow,
		Resolved_Group_Target,
	}

	@(private = "file")
	Resolved_Group_Main :: struct {}

	@(private = "file")
	Resolved_Group_Shadow :: struct {}

	@(private = "file")
	Resolved_Group_Target :: distinct mln_engine.Target // Owned.

	@(private = "file")
	resolved_group_destroy :: proc(self: ^Resolved_Group) {
		if target, ok := &self.(Resolved_Group_Target); ok {
			mln_engine.target_destroy((^mln_engine.Target)(target))
		}
		self^ = {}
	}

	// Free the group with `resolved_group_destroy`.
	@(private = "file")
	resolve_draw_group :: proc(owner: Handle_Owner, target_handle: Maybe(u64)) -> (group: Resolved_Group, err: Error) {
		handle, ok := target_handle.?
		if !ok {
			return Resolved_Group_Main{}, nil
		}
		if handle == mln_plugin_abi.SHADOW_DRAW_GROUP {
			return Resolved_Group_Shadow{}, nil
		}
		target := render_handle_required(owner, handle, targets_of, mln_engine.target_clone, "target") or_return
		return Resolved_Group_Target(target), nil
	}

	// Borrowed: valid until the next target's group is taken from `draws`.
	@(private = "file", require_results)
	select_group :: proc(draws: ^mln_engine.Draws, target: ^Resolved_Group) -> ^mln_engine.Group {
		switch &t in target {
		case Resolved_Group_Target:
			return mln_engine.draws_target(draws, (^mln_engine.Target)(&t))
		case Resolved_Group_Shadow:
			return mln_engine.draws_shadow(draws)
		case Resolved_Group_Main:
			return &draws.main
		}
		return &draws.main
	}

	@(private)
	draws_push :: proc(owner: Handle_Owner, handle: u64, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		push: mln_plugin_abi.Draws_Push_Ref
		defer mln_plugin_abi.draws_push_ref_destroy(&push)
		borrowed, _ := lookup_borrowed(handle)
		if sprite, ok := borrowed.(^mln_engine.Group); ok {
			abi_error(mln_plugin_abi.decode_draws_push_borrowed(req, payload, &push)) or_return
			if push.target_handle != nil || push.tile != nil {
				return {}, error_invalid_argument("sprite draws cannot target a layer or tile")
			}
			mesh := owned_handle_map_get(&render_handles().meshes, owner, push.mesh_handle)
			if mesh == nil {
				return {}, error_invalid_argument("unknown sprite mesh")
			}
			draw := mln_engine.Draw {
				depth = mln_engine.Depth_Off{},
			}
			error_from_error(mln_engine.group_push_raw(sprite, mesh, draw, push.blocks)) or_return
			return {}, nil
		}
		draws := borrow_draws(handle) or_return
		abi_error(mln_plugin_abi.decode_draws_push_borrowed(req, payload, &push)) or_return
		draw := to_draw_options(push.options) or_return
		target := resolve_draw_group(owner, push.target_handle) or_return
		defer resolved_group_destroy(&target)
		mesh := borrow_mesh(owner, push.mesh_handle) or_return
		group := select_group(draws, &target)
		if tile_at, ok := push.tile.?; ok {
			tile_id := overscaled_tile_id(tile_at.tile_id) or_return
			ubo := projection_ubo_from_wire(tile_at.projection)
			error_from_error(mln_engine.group_push_at_raw(group, mesh, tile_id, &ubo, draw, push.blocks)) or_return
		} else {
			error_from_error(mln_engine.group_push_raw(group, mesh, draw, push.blocks)) or_return
		}
		return {}, nil
	}

	@(private)
	draws_set_block :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		draws := borrow_draws(handle) or_return
		target_handle, program_handle, buffer_name, abi_err := mln_plugin_abi.decode_draws_set_block_req_borrowed(req)
		abi_error(abi_err) or_return
		program := program_resolve(owner, program_handle) or_return
		block := resolve_uniform_block(program, buffer_name) or_return
		target := resolve_draw_group(owner, target_handle) or_return
		defer resolved_group_destroy(&target)
		error_from_error(mln_engine.group_block_raw(select_group(draws, &target), block, payload)) or_return
		return {}, nil
	}

	@(private)
	draws_set_composite :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		draws := borrow_draws(handle) or_return
		decoded := decode_req(mln_plugin_abi.Draws_Set_Composite_Req, req) or_return
		target := resolve_draw_group(owner, decoded.target_handle) or_return
		defer resolved_group_destroy(&target)
		group: ^mln_engine.Group
		switch &t in target {
		case Resolved_Group_Target:
			group = mln_engine.draws_target(draws, (^mln_engine.Target)(&t))
		case Resolved_Group_Main:
			group = &draws.main
		case Resolved_Group_Shadow:
			return {}, error_invalid_argument("shadow draw group cannot be composited")
		}
		composite: Maybe(mln_engine.Composite)
		if c, ok := decoded.composite.?; ok {
			composite = mln_engine.Composite {
				opacity     = c.opacity,
				blend       = to_layer_blend(c.blend),
				frame_depth = c.frame_depth,
			}
		}
		mln_engine.group_composite(group, composite)
		return {}, nil
	}

	@(private)
	draws_lend :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		draws := borrow_draws(handle) or_return
		pod, abi_err := mln_plugin_abi.lend_at_pod_from_bytes(req)
		abi_error(abi_err) or_return
		mln_engine.draws_lend(draws, .Pass if pod == .Pass else .Before_Passes)
		return {}, nil
	}

	// A handle of the caller's own; free it with
	// `mln_engine.send_after_gpu_destroy`.
	@(private = "file")
	resolve_after_gpu :: proc(owner: Handle_Owner, handle: u64) -> (after_gpu: mln_engine.Send_After_Gpu, err: Error) {
		if entry, found := lookup_borrowed(handle); found {
			if ptr, ok := entry.(^mln_engine.After_Gpu); ok {
				return mln_engine.after_gpu_send_handle(ptr), nil
			}
		}
		global := global_handles()
		if sync.guard(&global.mutex) {
			if sent := owned_handle_map_get(&global.global_handle_tables.after_gpus, owner, handle); sent != nil {
				return mln_engine.send_after_gpu_clone(sent), nil
			}
		}
		return {}, error_invalid_argumentf("unknown after_gpu handle %d", handle)
	}

	@(private)
	after_gpu_clone :: proc(owner: Handle_Owner, handle: u64) -> (reply: Host_Reply, err: Error) {
		cloned := resolve_after_gpu(owner, handle) or_return
		id := next_handle()
		global := global_handles()
		if sync.guard(&global.mutex) {
			owned_handle_map_insert(&global.global_handle_tables.after_gpus, owner, id, cloned)
		}
		return u64_reply(id), nil
	}

	@(private, require_results)
	after_gpu_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_global_handle(
			owner,
			handle,
			proc(tables: ^Global_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Send_After_Gpu) {return(
					&tables.after_gpus \
				)},
		)
	}

	@(private)
	after_gpu_push :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		Gpu_End_Env :: struct {
			target:      ^Shared_Guest_Target, // Strong.
			callback_id: u64,
		}
		Push_Env :: struct {
			target:      ^Shared_Guest_Target, // Strong.
			after_gpu:   mln_engine.Send_After_Gpu, // Owned.
			callback_id: u64,
		}
		after_gpu := resolve_after_gpu(owner, handle) or_return
		defer if err != nil {
			mln_engine.send_after_gpu_destroy(&after_gpu)
		}
		callback_id, abi_err := mln_plugin_abi.decode_u64(req)
		abi_error(abi_err) or_return
		// The renderer's thread frees both, or whichever drops its queue.
		allocator := support.process_allocator()
		target := parse_registration_target(owner, payload, callback_id, false, allocator) or_return
		commit := support.task_make(
			Push_Env{target, after_gpu, callback_id},
			proc(captures: ^Push_Env, out: ^Error) {
				out^ = nil
				guest_target_accept(&captures.target.guest_target)
				work := support.task_make(
					Gpu_End_Env{captures.target, captures.callback_id},
					proc(captures: ^Gpu_End_Env, end: mln_engine.Gpu_End) {
						if exiting() {
							return
						}
						bytes_ := mln_plugin_abi.gpu_end_pod_to_bytes(.Context_Lost if end == .Lost else .Completed)
						reply, _ := guest_target_invoke_isolated(
							&captures.target.guest_target,
							.Gpu_End,
							captures.callback_id,
							bytes_[:],
							nil,
						)
						guest_reply_destroy(&reply)
					},
					proc(captures: ^Gpu_End_Env) {support.arc_release(captures.target)},
					support.process_allocator(),
				)
				// The work owns the target now.
				captures.target = nil
				mln_engine.send_after_gpu_push(&captures.after_gpu, work)
			},
			proc(captures: ^Push_Env) {
				support.arc_release(captures.target)
				mln_engine.send_after_gpu_destroy(&captures.after_gpu)
			},
			allocator,
		)
		return {on_commit = commit}, nil
	}
}
