package mln_ffi_c

@(require) import "core:sync" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_gfx "mln:gfx" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins

// Shader program validation, creation, and lookup for the Plugin ABI.

when FEATURE_PLUGINS {
	// The program lives for the process.
	@(private)
	program_resolve :: proc(owner: Handle_Owner, handle: u64) -> (program: ^mln_gfx.Program, err: Error) {
		if handle == 0 {
			return nil, error_invalid_argument("program handle must not be 0")
		}
		global := global_handles()
		sync.mutex_guard(&global.mutex)
		found := owned_handle_map_get(&global.global_handle_tables.programs, owner, handle)
		if found == nil {
			return nil, error_invalid_argumentf("unknown program handle %d", handle)
		}
		return found^, nil
	}

	// Resolves an attribute name against `program`'s declared vertex and instance
	// attributes, returning its static name without allocating or leaking.
	@(private)
	resolve_attribute_name :: proc(program: ^mln_gfx.Program, name: string) -> (attribute: string, err: Error) {
		found, find_err := mln_engine.resolve_attribute_name(program, name)
		if find_err != nil {
			return "", error_invalid_argument(find_err.message)
		}
		return found, nil
	}

	// Resolves a shared layer uniform block (`mln_gfx`'s uniform buffers) by buffer
	// name on `program`.
	@(private)
	resolve_uniform_block :: proc(
		program: ^mln_gfx.Program,
		buffer_name: string,
	) -> (
		block: ^mln_gfx.Block,
		err: Error,
	) {
		found, find_err := mln_engine.resolve_uniform_block(program, buffer_name)
		if find_err != nil {
			return nil, error_invalid_argument(find_err.message)
		}
		return found, nil
	}

	@(private, require_results)
	wire_to_attribute_format :: proc(format: mln_plugin_abi.Wire_Attribute_Format) -> mln_gfx.Attribute_Data_Type {
		switch format {
		case .Byte:
			return .Byte
		case .Byte2:
			return .Byte2
		case .Byte3:
			return .Byte3
		case .Byte4:
			return .Byte4
		case .U_Byte:
			return .U_Byte
		case .U_Byte2:
			return .U_Byte2
		case .U_Byte3:
			return .U_Byte3
		case .U_Byte4:
			return .U_Byte4
		case .Short:
			return .Short
		case .Short2:
			return .Short2
		case .Short3:
			return .Short3
		case .Short4:
			return .Short4
		case .U_Short:
			return .U_Short
		case .U_Short2:
			return .U_Short2
		case .U_Short3:
			return .U_Short3
		case .U_Short4:
			return .U_Short4
		case .Int:
			return .Int
		case .Int2:
			return .Int2
		case .Int3:
			return .Int3
		case .Int4:
			return .Int4
		case .U_Int:
			return .U_Int
		case .U_Int2:
			return .U_Int2
		case .U_Int3:
			return .U_Int3
		case .U_Int4:
			return .U_Int4
		case .Float:
			return .Float
		case .Float2:
			return .Float2
		case .Float3:
			return .Float3
		case .Float4:
			return .Float4
		case .U_Byte4_Normalized:
			return .U_Byte4_Normalized
		}
		return {}
	}

	@(private = "file", require_results)
	json_to_attribute_format :: proc(format: mln_plugin_abi.Attribute_Format_Json) -> mln_plugin.Attribute_Format {
		switch format {
		case .Byte:
			return .Byte
		case .Byte2:
			return .Byte2
		case .Byte3:
			return .Byte3
		case .Byte4:
			return .Byte4
		case .U_Byte:
			return .U_Byte
		case .U_Byte2:
			return .U_Byte2
		case .U_Byte3:
			return .U_Byte3
		case .U_Byte4:
			return .U_Byte4
		case .Short:
			return .Short
		case .Short2:
			return .Short2
		case .Short3:
			return .Short3
		case .Short4:
			return .Short4
		case .U_Short:
			return .U_Short
		case .U_Short2:
			return .U_Short2
		case .U_Short3:
			return .U_Short3
		case .U_Short4:
			return .U_Short4
		case .Int:
			return .Int
		case .Int2:
			return .Int2
		case .Int3:
			return .Int3
		case .Int4:
			return .Int4
		case .U_Int:
			return .U_Int
		case .U_Int2:
			return .U_Int2
		case .U_Int3:
			return .U_Int3
		case .U_Int4:
			return .U_Int4
		case .Float:
			return .Float
		case .Float2:
			return .Float2
		case .Float3:
			return .Float3
		case .Float4:
			return .Float4
		case .U_Byte4_Normalized:
			return .U_Byte4_Normalized
		}
		return {}
	}

	@(private = "file", require_results)
	to_stages :: proc(stages: mln_plugin_abi.Shader_Stages_Json) -> mln_plugin.Shader_Stages {
		switch stages {
		case .Vertex:
			return .Vertex
		case .Fragment:
			return .Fragment
		case .Both:
			return .Both
		}
		return {}
	}

	@(private = "file", require_results)
	to_projection :: proc(mode: mln_plugin_abi.Projection_Mode_Json) -> mln_plugin.Projection_Uniforms {
		switch mode {
		case .None:
			return .None
		case .Per_Draw:
			return .Per_Draw
		case .Own:
			return .Own
		}
		return {}
	}

	// Borrows `variants`' name.
	@(private = "file", require_results)
	to_variants :: proc(variants: ^mln_plugin_abi.Variants_Json) -> mln_plugin.Variants {
		switch name in variants {
		case mln_plugin_abi.Variants_Json_All:
			return mln_plugin.Variants_All{}
		case mln_plugin_abi.Variants_Json_Standing:
			return mln_plugin.Variants_Standing{}
		case mln_plugin_abi.Variants_Json_Per_Vertex:
			return mln_plugin.Variants_Per_Vertex{}
		case string:
			return name
		}
		return {}
	}

	@(private = "file", require_results)
	to_member_type :: proc(ty: mln_plugin_abi.Block_Member_Type_Json) -> mln_plugin.Block_Member_Type {
		switch n in ty {
		case mln_plugin_abi.Block_Member_Type_Json_Float:
			return mln_plugin.Block_Member_Type_Float{}
		case mln_plugin_abi.Block_Member_Type_Json_Int:
			return mln_plugin.Block_Member_Type_Int{}
		case mln_plugin_abi.Block_Member_Type_Json_Uint:
			return mln_plugin.Block_Member_Type_Uint{}
		case mln_plugin_abi.Block_Member_Type_Json_Vec2:
			return mln_plugin.Block_Member_Type_Vec2{}
		case mln_plugin_abi.Block_Member_Type_Json_Vec3:
			return mln_plugin.Block_Member_Type_Vec3{}
		case mln_plugin_abi.Block_Member_Type_Json_Vec4:
			return mln_plugin.Block_Member_Type_Vec4{}
		case mln_plugin_abi.Block_Member_Type_Json_Mat4:
			return mln_plugin.Block_Member_Type_Mat4{}
		case u32:
			return n
		}
		return {}
	}

	@(private = "file", require_results)
	to_buffer_kind :: proc(kind: mln_plugin_abi.Buffer_Kind_Json) -> mln_plugin.Buffer_Kind {
		switch kind {
		case .Uniform:
			return .Uniform
		case .Draw_Uniform:
			return .Draw_Uniform
		case .Storage:
			return .Storage
		case .Vertices_Uint:
			return .Vertices_Uint
		case .Vertices_Float:
			return .Vertices_Float
		}
		return {}
	}

	@(private = "file", require_results)
	to_texture_read :: proc(read: mln_plugin_abi.Texture_Read_Json) -> mln_plugin.Texture_Read {
		switch read {
		case .Filtered:
			return .Filtered
		case .Unfiltered:
			return .Unfiltered
		case .Texels:
			return .Texels
		case .Depth_Compare:
			return .Depth_Compare
		}
		return {}
	}

	@(private = "file", require_results)
	to_precision :: proc(precision: mln_plugin_abi.Glsl_Precision_Json) -> mln_plugin.Glsl_Precision {
		switch precision {
		case .Low:
			return .Low
		case .Medium:
			return .Medium
		case .High:
			return .High
		}
		return {}
	}

	// The program is interned, and lives for the process.
	@(private = "file")
	create_program_from_json :: proc(
		desc: ^mln_plugin_abi.Program_Desc_Json,
	) -> (
		program: ^mln_gfx.Program,
		err: Error,
	) {
		// The descriptor's arrays live in temp memory: the program copies what it
		// keeps.
		to_attributes :: proc(descs: []mln_plugin_abi.Attribute_Desc_Json) -> []mln_plugin.Attribute_Desc {
			attributes := make([]mln_plugin.Attribute_Desc, len(descs), context.temp_allocator)
			for &a, i in descs {
				attributes[i] = mln_plugin.Attribute_Desc {
					name     = a.name,
					format   = json_to_attribute_format(a.format),
					variants = to_variants(&a.variants),
				}
			}
			return attributes
		}

		buffers := make([]mln_plugin.Buffer_Desc, len(desc.buffers), context.temp_allocator)
		for &b, i in desc.buffers {
			block: Maybe(mln_plugin.Block_Desc)
			if blk, ok := &b.block.?; ok {
				members := make([]mln_plugin.Block_Member, len(blk.members), context.temp_allocator)
				for m, j in blk.members {
					members[j] = mln_plugin.Block_Member {
						name   = m.name,
						ty     = to_member_type(m.ty),
						offset = m.offset,
					}
				}
				block = mln_plugin.Block_Desc {
					name      = blk.name,
					byte_size = blk.byte_size,
					members   = members,
				}
			}
			buffers[i] = mln_plugin.Buffer_Desc {
				name           = b.name,
				kind           = to_buffer_kind(b.kind),
				slot           = b.slot,
				stages         = to_stages(b.stages),
				variants       = to_variants(&b.variants),
				block          = block,
				storage_stride = b.storage_stride,
			}
		}

		attributes := to_attributes(desc.attributes[:])

		instance_attributes := to_attributes(desc.instance_attributes[:])

		textures := make([]mln_plugin.Texture_Desc, len(desc.textures), context.temp_allocator)
		for &t, i in desc.textures {
			textures[i] = mln_plugin.Texture_Desc {
				name     = t.name,
				read     = to_texture_read(t.read),
				stages   = to_stages(t.stages),
				variants = to_variants(&t.variants),
			}
		}

		wgsl: Maybe(mln_plugin.Wgsl_Source)
		if w, ok := &desc.wgsl.?; ok {
			wgsl = mln_plugin.Wgsl_Source {
				vertex   = w.vertex,
				fragment = w.fragment,
				prelude  = w.prelude,
			}
		}
		msl: Maybe(mln_plugin.Msl_Source)
		if m, ok := &desc.msl.?; ok {
			msl = mln_plugin.Msl_Source {
				vertex_main_function   = m.vertex_main_function,
				fragment_main_function = m.fragment_main_function,
				source                 = m.source,
				fast_math              = m.fast_math,
			}
		}

		glsl_es: Maybe(mln_plugin.Glsl_Es_Source)
		if es, ok := &desc.glsl_es.?; ok {
			es_members := make(
				[]mln_plugin.Glsl_Es_Member_Precision,
				len(es.member_precisions),
				context.temp_allocator,
			)
			for &mp, i in es.member_precisions {
				es_members[i] = mln_plugin.Glsl_Es_Member_Precision {
					block_name   = mp.block_name,
					precision    = to_precision(mp.precision),
					member_names = mp.member_names[:],
				}
			}
			es_attrs := make(
				[]mln_plugin.Glsl_Es_Attribute_Precision,
				len(es.attribute_precisions),
				context.temp_allocator,
			)
			for &ap, i in es.attribute_precisions {
				es_attrs[i] = mln_plugin.Glsl_Es_Attribute_Precision {
					precision       = to_precision(ap.precision),
					attribute_names = ap.attribute_names[:],
				}
			}
			glsl_es = mln_plugin.Glsl_Es_Source {
				vertex               = es.vertex,
				fragment             = es.fragment,
				member_precisions    = es_members,
				attribute_precisions = es_attrs,
				highp_samplers       = es.highp_samplers[:],
			}
		}

		paint_params: Maybe(mln_plugin.Shader_Stages)
		if stages, ok := desc.paint_params.?; ok {
			paint_params = to_stages(stages)
		}
		hlsl: Maybe(mln_plugin.Hlsl_Source)
		if h, ok := &desc.hlsl.?; ok {
			hlsl = mln_plugin.Hlsl_Source {
				shared   = h.shared,
				vertex   = h.vertex,
				fragment = h.fragment,
			}
		}
		spirv: []u8
		if pack, ok := &desc.spirv.?; ok {
			// An empty pack isn't nil, which means no SPIR-V.
			@(static, rodata)
			empty := [1]u8{}
			spirv = pack[:] if len(pack) > 0 else empty[:0]
		}
		sdk_desc := mln_plugin.Program_Desc {
			name                = desc.name,
			buffers             = buffers,
			paint_params        = paint_params,
			projection          = to_projection(desc.projection),
			clip_layer_depth    = desc.clip_layer_depth,
			attributes          = attributes,
			instance_attributes = instance_attributes,
			textures            = textures,
			properties          = desc.properties[:],
			wgsl                = wgsl,
			msl                 = msl,
			hlsl                = hlsl,
			spirv               = spirv,
			glsl_es             = glsl_es,
		}
		created, create_err := mln_engine.create_program_static(&sdk_desc)
		if create_err != nil {
			return nil, error_invalid_argument(create_err.message)
		}
		return created, nil
	}

	@(private)
	create_program :: proc(owner: Handle_Owner, req: []u8) -> (reply: Host_Reply, err: Error) {
		desc, desc_err := mln_plugin_abi.decode_json(mln_plugin_abi.Program_Desc_Json, req)
		defer mln_plugin_abi.program_desc_json_destroy(&desc)
		abi_error(desc_err) or_return
		program := create_program_from_json(&desc) or_return
		handle := next_handle()
		{
			global := global_handles()
			sync.mutex_guard(&global.mutex)
			owned_handle_map_insert(&global.global_handle_tables.programs, owner, handle, program)
		}
		encoded := mln_plugin_abi.encode_u64(handle)
		return host_reply_from_slice(encoded[:]), nil
	}

	@(private, require_results)
	release_program :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_global_handle(
			owner,
			handle,
			proc(t: ^Global_Handle_Tables) -> ^Owned_Handle_Map(^mln_gfx.Program) {
				return &t.programs
			},
		)
	}

	@(private)
	buffer_id :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		program := program_resolve(owner, handle) or_return
		name_req, name_err := mln_plugin_abi.decode_wire(mln_plugin_abi.Name_Req, req)
		defer mln_plugin_abi.name_req_destroy(&name_req)
		abi_error(name_err) or_return
		for buf in program.buffers {
			if buf.name == name_req.name {
				value := mln_plugin_abi.U32_Reply {
					value = u32(mln_gfx.buffer_binding_index(buf.id)),
				}
				return host_reply_wire(&value)
			}
		}
		return {}, error_makef(.Not_Found, "program '%s' has no buffer named '%s'", program.name, name_req.name)
	}

	@(private)
	texture_slot :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		program := program_resolve(owner, handle) or_return
		name_req, name_err := mln_plugin_abi.decode_wire(mln_plugin_abi.Name_Req, req)
		defer mln_plugin_abi.name_req_destroy(&name_req)
		abi_error(name_err) or_return
		for &tex, slot in program.textures {
			if !mln_gfx.program_texture_is_unused(&tex) && tex.name == name_req.name {
				value := mln_plugin_abi.U32_Reply {
					value = u32(slot),
				}
				return host_reply_wire(&value)
			}
		}
		return {}, error_makef(.Not_Found, "program '%s' has no texture named '%s'", program.name, name_req.name)
	}
}
