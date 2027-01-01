#+test
#+private file
package mln_ffi_c

@(require) import "core:fmt" // feature: plugins
@(require) import "core:math" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import "core:testing" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_gfx "mln:gfx" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins
@(require) import "mln:support/testkit" // feature: plugins
@(require) import geo_types "mln:third_party/geo_types" // feature: plugins

when FEATURE_PLUGINS {
	@(test)
	plugin_host__resources__tests__draw_options_reject_a_sub_layer_beyond_the_layers_depth_steps :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		options :: proc(sub_layer: u8) -> mln_plugin_abi.Wire_Draw_Options {
			return mln_plugin_abi.Wire_Draw_Options {
				order = 0,
				opaque = false,
				depth = mln_plugin_abi.Wire_Depth_Mode_Layer{sub_layer = sub_layer, write = false},
				clip = false,
			}
		}
		for sub_layer in ([2]u8{3, 255}) {
			_, error := to_draw_options(options(sub_layer))
			expected := error_invalid_argument("depth sub_layer must be below 3")
			testing.expectf(t, error_equal(error, expected), "sub_layer %d", sub_layer)
		}
		for sub_layer in ([3]u8{0, 1, 2}) {
			_, error := to_draw_options(options(sub_layer))
			testing.expectf(t, error == nil, "sub_layer %d", sub_layer)
		}
	}
	// The owner of this file's handles, and another that must not see them.
	OWNER :: Handle_Owner(0x7E57)
	STRANGER :: Handle_Owner(0x7E58)

	// `value` as a request, in temp memory.
	wire_bytes :: proc(t: ^testing.T, value: $T, loc := #caller_location) -> []u8 {
		value := value
		bytes_, err := mln_plugin_abi.encode_wire(&value, context.temp_allocator)
		testing.expectf(t, err == nil, "encode: %v", err, loc = loc)
		return bytes_[:]
	}

	message_of :: proc(err: Error) -> string {
		return err.message if err != nil else ""
	}

	// The reply and the payload of a call that must succeed, in temp memory.
	expect_reply :: proc(
		t: ^testing.T,
		$T: typeid,
		reply: Host_Reply,
		err: Error,
		loc := #caller_location,
	) -> (
		value: T,
		payload: []u8,
	) {
		reply := reply
		defer host_reply_destroy(&reply)
		if err != nil {
			testing.expect(t, false, err.message, loc = loc)
			return
		}
		abi_err: mln_plugin_abi.Abi_Error
		value, abi_err = mln_plugin_abi.decode_wire(
			T,
			mln_plugin_abi.reply_bytes_as_slice(&reply.reply),
			context.temp_allocator,
		)
		testing.expectf(t, abi_err == nil, "decode: %v", abi_err, loc = loc)
		return value, slice.clone(mln_plugin_abi.reply_bytes_as_slice(&reply.payload), context.temp_allocator)
	}

	expect_index :: proc(t: ^testing.T, reply: Host_Reply, err: Error, expected: u32, loc := #caller_location) {
		value, _ := expect_reply(t, mln_plugin_abi.U32_Reply, reply, err, loc)
		testing.expect_value(t, value.value, expected, loc = loc)
	}

	// A call that must succeed with nothing to say.
	expect_empty :: proc(t: ^testing.T, reply: Host_Reply, err: Error, loc := #caller_location) {
		reply := reply
		if testing.expect(t, err == nil, message_of(err), loc = loc) {
			testing.expect_value(t, len(mln_plugin_abi.reply_bytes_as_slice(&reply.reply)), 0, loc = loc)
		}
		host_reply_destroy(&reply)
	}

	// A call that must fail as an invalid argument with `expected`.
	expect_invalid :: proc(t: ^testing.T, reply: Host_Reply, err: Error, expected: string, loc := #caller_location) {
		reply := reply
		host_reply_destroy(&reply)
		if !testing.expect(t, err != nil, expected, loc = loc) {
			return
		}
		testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT, loc = loc)
		testing.expect_value(t, err.message, expected, loc = loc)
	}

	// The handle that a call that must succeed replies with.
	expect_handle :: proc(t: ^testing.T, reply: Host_Reply, err: Error, loc := #caller_location) -> u64 {
		reply := reply
		defer host_reply_destroy(&reply)
		if !testing.expect(t, err == nil, message_of(err), loc = loc) {
			return 0
		}
		value, abi_err := mln_plugin_abi.decode_u64(mln_plugin_abi.reply_bytes_as_slice(&reply.reply))
		testing.expectf(t, abi_err == nil, "decode: %v", abi_err, loc = loc)
		return value
	}

	expect_bool :: proc(t: ^testing.T, reply: Host_Reply, err: Error, expected: bool, loc := #caller_location) {
		value, _ := expect_reply(t, mln_plugin_abi.Bool_Reply, reply, err, loc)
		testing.expect_value(t, value.value, expected, loc = loc)
	}

	@(test)
	port__plugin_host__resources__draw_state_keeps_its_values :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, to_color_mode(.Alpha_Blended), mln_gfx.COLOR_MODE_ALPHA_BLENDED)
		testing.expect_value(t, to_color_mode(.Destination_Over), mln_gfx.COLOR_MODE_DESTINATION_OVER)
		testing.expect_value(t, to_color_mode(.Unblended), mln_gfx.COLOR_MODE_UNBLENDED)
		testing.expect_value(t, to_color_mode(.Additive), mln_gfx.COLOR_MODE_ADDITIVE)
		testing.expect_value(t, to_color_mode(.Disabled), mln_gfx.Color_Mode{})

		testing.expect_value(
			t,
			to_cull_face_mode({enabled = true, side = .Front, winding = .Cw}),
			mln_gfx.Cull_Face_Mode{enabled = true, side = .Front, winding = .Clockwise},
		)
		testing.expect_value(
			t,
			to_cull_face_mode({enabled = false, side = .Front_And_Back, winding = .Ccw}),
			mln_gfx.Cull_Face_Mode{enabled = false, side = .Front_And_Back, winding = .Counter_Clockwise},
		)
		testing.expect_value(t, to_cull_face_mode({side = .Back}).side, mln_gfx.Cull_Face_Side_Type.Back)

		Mode :: struct {
			mode:     mln_plugin_abi.Wire_Draw_Mode,
			expected: mln_gfx.Draw_Mode,
		}
		modes := [?]Mode {
			{mln_plugin_abi.Wire_Draw_Mode_Triangles{}, mln_gfx.DRAW_MODE_TRIANGLES},
			{mln_plugin_abi.Wire_Draw_Mode_Triangle_Strip{}, {kind = .Triangle_Strip, size = 0.0}},
			{mln_plugin_abi.Wire_Draw_Mode_Triangle_Fan{}, {kind = .Triangle_Fan, size = 0.0}},
			{mln_plugin_abi.Wire_Draw_Mode_Lines(2.5), {kind = .Lines, size = 2.5}},
			{mln_plugin_abi.Wire_Draw_Mode_Line_Loop(3.0), {kind = .Line_Loop, size = 3.0}},
			{mln_plugin_abi.Wire_Draw_Mode_Line_Strip(0.5), {kind = .Line_Strip, size = 0.5}},
			{mln_plugin_abi.Wire_Draw_Mode_Points(4.0), {kind = .Points, size = 4.0}},
			// A size that draws nothing is 1.
			{mln_plugin_abi.Wire_Draw_Mode_Lines(0.0), {kind = .Lines, size = 1.0}},
			{mln_plugin_abi.Wire_Draw_Mode_Points(-1.0), {kind = .Points, size = 1.0}},
			{mln_plugin_abi.Wire_Draw_Mode_Line_Strip(math.nan_f32()), {kind = .Line_Strip, size = 1.0}},
		}
		for mode in modes {
			testing.expect_value(t, to_draw_mode(mode.mode), mode.expected)
		}

		formats := [mln_plugin_abi.Wire_Texture_Format]mln_gfx.Texture_Format {
			.Rgba8_Unorm  = .Rgba8_Unorm,
			.R8_Unorm     = .R8_Unorm,
			.R16_Float    = .R16_Float,
			.R32_Float    = .R32_Float,
			.Rgba16_Float = .Rgba16_Float,
			.Rgba32_Float = .Rgba32_Float,
		}
		for expected, format in formats {
			testing.expect_value(t, to_texture_format(format), expected)
		}
		channels := [mln_plugin_abi.Wire_Texture_Channel_Type]mln_gfx.Texture_Channel_Data_Type {
			.Unsigned_Byte = .Unsigned_Byte,
			.Half_Float    = .Half_Float,
			.Float         = .Float,
		}
		for expected, channel in channels {
			testing.expect_value(t, to_channel_type(channel), expected)
			testing.expect_value(t, from_channel_type(expected), channel)
		}

		testing.expect_value(
			t,
			to_sampler({filter = .Linear, wrap_u = .Repeat, wrap_v = .Clamp, max_anisotropy = 0, mipmapped = true}),
			mln_gfx.Sampler_State {
				filter = .Linear,
				wrap_u = .Repeat,
				wrap_v = .Clamp,
				max_anisotropy = 1,
				mipmapped = true,
			},
		)
		testing.expect_value(
			t,
			to_sampler({filter = .Nearest, wrap_u = .Clamp, wrap_v = .Repeat, max_anisotropy = 8}),
			mln_gfx.Sampler_State{filter = .Nearest, wrap_u = .Clamp, wrap_v = .Repeat, max_anisotropy = 8},
		)

		blends := [mln_plugin_abi.Wire_Layer_Blend]mln_style.Layer_Blend_Type {
			.Normal       = .Normal,
			.Multiply     = .Multiply,
			.Screen       = .Screen,
			.Overlay      = .Overlay,
			.Darken       = .Darken,
			.Lighten      = .Lighten,
			.Color_Dodge  = .Color_Dodge,
			.Color_Burn   = .Color_Burn,
			.Hard_Light   = .Hard_Light,
			.Soft_Light   = .Soft_Light,
			.Difference   = .Difference,
			.Exclusion    = .Exclusion,
			.Hue          = .Hue,
			.Saturation   = .Saturation,
			.Color        = .Color,
			.Luminosity   = .Luminosity,
			.Plus_Lighter = .Plus_Lighter,
		}
		for expected, blend in blends {
			testing.expect_value(t, to_layer_blend(blend), expected)
		}
	}

	@(test)
	port__plugin_host__resources__draw_options_keep_their_depth :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			depth:    mln_plugin_abi.Wire_Depth_Mode,
			expected: mln_engine.Depth,
		}
		cases := [?]Case {
			{
				mln_plugin_abi.Wire_Depth_Mode_Layer{sub_layer = 0, write = false},
				mln_engine.Depth_Layer{sub_layer = .L0, mask = .Read_Only},
			},
			{
				mln_plugin_abi.Wire_Depth_Mode_Layer{sub_layer = 1, write = true},
				mln_engine.Depth_Layer{sub_layer = .L1, mask = .Read_Write},
			},
			{
				mln_plugin_abi.Wire_Depth_Mode_Layer{sub_layer = 2, write = true},
				mln_engine.Depth_Layer{sub_layer = .L2, mask = .Read_Write},
			},
			{mln_plugin_abi.Wire_Depth_Mode_Off{}, mln_engine.Depth_Off{}},
			{mln_plugin_abi.Wire_Depth_Mode_Volume{write = true}, mln_engine.Depth_Volume{mask = .Read_Write}},
			{mln_plugin_abi.Wire_Depth_Mode_Volume{write = false}, mln_engine.Depth_Volume{mask = .Read_Only}},
		}
		for c, i in cases {
			options := mln_plugin_abi.Wire_Draw_Options {
				order  = i64(i) - 2,
				opaque = i % 2 == 0,
				depth  = c.depth,
				clip   = i % 2 == 1,
			}
			draw, err := to_draw_options(options)
			testing.expect(t, err == nil)
			testing.expect_value(t, draw.order, options.order)
			testing.expect_value(t, draw.opaque, options.opaque)
			testing.expect_value(t, draw.clip, options.clip)
			testing.expect_value(t, draw.depth, c.expected)
		}
	}

	// What each resource call checks before it touches the renderer, in order.
	@(test)
	port__plugin_host__resources__calls_check_their_handles_and_payloads :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		cx: mln_engine.Dynamic_Tile_Cx
		resources := call_scope_register(&scope, &cx.res)
		draws := mln_engine.draws_default()
		defer mln_engine.draws_destroy(&draws)
		draws_handle := call_scope_register(&scope, &draws)

		// A handle of another kind, or none, names no resources and no draws.
		for handle in ([?]u64{0, draws_handle}) {
			expected := fmt.tprintf("invalid resources handle %d", handle)
			reply, err := create_vertices(OWNER, handle, nil, nil)
			expect_invalid(t, reply, err, expected)
			reply, err = quad_indexes(OWNER, handle)
			expect_invalid(t, reply, err, expected)
			reply, err = ground_heights_create(OWNER, handle)
			expect_invalid(t, reply, err, expected)
		}
		reply, err := draws_lend(OWNER, resources, nil)
		expect_invalid(t, reply, err, fmt.tprintf("invalid draws handle %d", resources))

		vertices := mln_plugin_abi.Create_Vertices_Req {
			vertex_count = 2,
			stride       = 0,
		}
		reply, err = create_vertices(OWNER, resources, wire_bytes(t, vertices), nil)
		expect_invalid(t, reply, err, "stride must not be zero")
		vertices.stride = 4
		reply, err = create_vertices(OWNER, resources, wire_bytes(t, vertices), []u8{1, 2, 3})
		expect_invalid(t, reply, err, "vertex bytes length 3 does not match vertex_count (2) * stride (4)")
		reply, err = create_indexes(OWNER, resources, []u8{1})
		testing.expect(t, err != nil, "an index is two bytes")
		host_reply_destroy(&reply)

		// Unknown buffers and targets answer false; other handles are errors.
		unknown := mln_plugin_abi.Handle_Req {
			handle = 1000009,
		}
		reply, err = update_vertices(OWNER, resources, wire_bytes(t, unknown), nil)
		expect_bool(t, reply, err, false)
		reply, err = target_holds(OWNER, resources, wire_bytes(t, unknown))
		expect_bool(t, reply, err, false)
		reply, err = target_texture(OWNER, 1000009)
		texture, _ := expect_reply(t, Maybe(mln_plugin_abi.Texture_Info_Reply), reply, err)
		testing.expect_value(t, texture, nil)
		reply, err = texture_clone(OWNER, 1000009)
		expect_invalid(t, reply, err, "unknown texture handle 1000009")
		write := mln_plugin_abi.Write_Texture_Req {
			texture_handle = 1000009,
		}
		reply, err = write_texture(OWNER, resources, wire_bytes(t, write), nil)
		expect_invalid(t, reply, err, "unknown texture handle 1000009")
		resize_ := mln_plugin_abi.Target_Set_Size_Req {
			target_handle = 1000009,
		}
		reply, err = target_set_size(OWNER, resources, wire_bytes(t, resize_))
		expect_invalid(t, reply, err, "unknown target handle 1000009")

		// The slot is checked before the texture, and that before the mesh.
		set_texture := mln_plugin_abi.Mesh_Set_Texture_Req {
			mesh_handle    = 1000007,
			slot           = mln_gfx.MAX_TEXTURES,
			texture_handle = 1000009,
		}
		reply, err = mesh_set_texture(OWNER, resources, wire_bytes(t, set_texture))
		expect_invalid(t, reply, err, "texture slot 5 exceeds maximum (5)")
		set_texture.slot = mln_gfx.MAX_TEXTURES - 1
		reply, err = mesh_set_texture(OWNER, resources, wire_bytes(t, set_texture))
		expect_invalid(t, reply, err, "unknown texture handle 1000009")
		set_texture.texture_handle = nil
		reply, err = mesh_set_texture(OWNER, resources, wire_bytes(t, set_texture))
		expect_invalid(t, reply, err, "unknown mesh handle 1000007")
		set_sampler := mln_plugin_abi.Mesh_Set_Sampler_Req {
			mesh_handle = 1000007,
			slot        = max(u32),
		}
		reply, err = mesh_set_sampler(OWNER, resources, wire_bytes(t, set_sampler))
		expect_invalid(t, reply, err, "texture slot 4294967295 exceeds maximum (5)")
		set_sampler.slot = 0
		reply, err = mesh_set_sampler(OWNER, resources, wire_bytes(t, set_sampler))
		expect_invalid(t, reply, err, "unknown mesh handle 1000007")

		// Paint attributes without bindings leave even an unknown mesh be.
		set_paint := mln_plugin_abi.Mesh_Set_Paint_Req {
			mesh_handle  = 1000007,
			paint_handle = 1000009,
		}
		reply, err = mesh_set_paint(OWNER, resources, wire_bytes(t, set_paint))
		expect_invalid(t, reply, err, "unknown paint_attributes handle 1000009")
		set_paint.paint_handle = insert_render_handle(OWNER, mln_engine.Paint_Attributes{}, paint_attributes_of)
		reply, err = mesh_set_paint(OWNER, resources, wire_bytes(t, set_paint))
		testing.expect(t, err == nil)
		host_reply_destroy(&reply)
		reply, err = mesh_set_paint(STRANGER, resources, wire_bytes(t, set_paint))
		expect_invalid(t, reply, err, fmt.tprintf("unknown paint_attributes handle %d", set_paint.paint_handle))
		released := paint_attributes_release(OWNER, set_paint.paint_handle)
		host_reply_destroy(&released)
		reply, err = mesh_set_paint(OWNER, resources, wire_bytes(t, set_paint))
		expect_invalid(t, reply, err, fmt.tprintf("unknown paint_attributes handle %d", set_paint.paint_handle))

		bind := mln_plugin_abi.Mesh_Bind_Vertices_Req {
			mesh_handle = 1000007,
		}
		reply, err = mesh_bind_vertices(OWNER, resources, wire_bytes(t, bind))
		expect_invalid(t, reply, err, "unknown mesh handle 1000007")

		// The checks of a height cache, whose handle comes last.
		heights_reply, heights_err := ground_heights_create(OWNER, resources)
		heights := expect_handle(t, heights_reply, heights_err)
		testing.expect(t, heights != 0)
		apply := mln_plugin_abi.Ground_Heights_Apply_Req {
			mesh_handle      = 1000007,
			resources_handle = 1000001,
			frame_handle     = 1000002,
		}
		reply, err = ground_heights_apply(OWNER, heights, wire_bytes(t, apply), nil)
		expect_invalid(t, reply, err, "invalid resources handle 1000001")
		apply.resources_handle = resources
		reply, err = ground_heights_apply(OWNER, heights, wire_bytes(t, apply), nil)
		expect_invalid(t, reply, err, "invalid frame handle 1000002")
		layer_frame: mln_engine.Layer_Frame
		apply.frame_handle = call_scope_register(&scope, &layer_frame)
		reply, err = ground_heights_apply(OWNER, heights, wire_bytes(t, apply), nil)
		expect_invalid(t, reply, err, "unknown mesh handle 1000007")
		released = ground_heights_release(OWNER, heights)
		host_reply_destroy(&released)
	}

	// Destroys what the test's tables hold: a table's values outlive the test
	// otherwise.
	release_mesh :: proc(mesh: u64) {
		reply := mesh_release(OWNER, mesh)
		host_reply_destroy(&reply)
	}

	// What a mesh's description is checked for, in order, up to the renderer.
	@(test)
	port__plugin_host__resources__a_mesh_description_is_checked_in_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		cx: mln_engine.Dynamic_Tile_Cx
		resources := call_scope_register(&scope, &cx.res)

		attributes := [?]mln_gfx.Attribute{{name = "a_pos", format = .Float2}}
		program := mln_gfx.Program {
			name       = "test",
			attributes = attributes[:],
			defines    = {"FLAG"},
		}
		program_handle := next_handle()
		global := global_handles()
		if sync.guard(&global.mutex) {
			owned_handle_map_insert(&global.global_handle_tables.programs, OWNER, program_handle, &program)
		}

		defer if sync.guard(&global.mutex) {
			_, _ = owned_handle_map_remove(&global.global_handle_tables.programs, OWNER, program_handle)
		}

		attribute := [?]mln_plugin_abi.Wire_Vertex_Attribute{{name = "a_color", format = .Float2}}
		binding := [?]mln_plugin_abi.Wire_Vertex_Binding{{buffer_handle = 1000009, attributes = temp(attribute[:])}}
		handles := [?]Maybe(u64){nil, nil, u64(1000009), nil, nil, nil}
		desc := mln_plugin_abi.Wire_Mesh_Desc {
			program_handle          = program_handle,
			indexes_handle          = 1000008,
			vertex_bindings         = temp(binding[:]),
			instance_bindings       = temp(binding[:]),
			paint_attributes_handle = u64(1000010),
			extra_defines           = temp([]string{"", "FLAG", "SIZE=a=b", "1BAD=2"}),
			texture_handles         = temp(handles[:]),
		}
		create :: proc(
			t: ^testing.T,
			resources: u64,
			desc: ^mln_plugin_abi.Wire_Mesh_Desc,
			expected: string,
			loc := #caller_location,
		) {
			reply, err := create_mesh(OWNER, resources, wire_bytes(t, desc^))
			expect_invalid(t, reply, err, expected, loc)
		}
		reply, err := create_mesh(STRANGER, resources, wire_bytes(t, desc))
		expect_invalid(t, reply, err, fmt.tprintf("unknown program handle %d", program_handle))
		create(t, resources, &desc, "unknown index_buffer handle 1000008")
		desc.indexes_handle = insert_render_handle(OWNER, mln_engine.Index_Buffer{}, index_buffers_of)
		create(t, resources, &desc, "vertex_binding.stride must not be zero")
		desc.vertex_bindings[0].stride = 8
		create(t, resources, &desc, "unknown vertex_buffer handle 1000009")
		buffer := insert_render_handle(OWNER, mln_engine.Vertex_Buffer{}, vertex_buffers_of)
		desc.vertex_bindings[0].buffer_handle = buffer
		create(t, resources, &desc, "program 'test' has no attribute named 'a_color'")
		desc.vertex_bindings[0].attributes[0].name = "a_pos"
		// The instances' binding is a copy, which still has no stride.
		create(t, resources, &desc, "vertex_binding.stride must not be zero")
		desc.instance_bindings = nil
		create(t, resources, &desc, "unknown paint_attributes handle 1000010")
		desc.paint_attributes_handle = nil
		create(t, resources, &desc, "mesh_desc.extra_defines: invalid define \"1BAD\": not an identifier")
		pop(&desc.extra_defines)
		append(&desc.extra_defines, "FLAG=1")
		reply, err = create_mesh(OWNER, resources, wire_bytes(t, desc))
		host_reply_destroy(&reply)
		testing.expect(t, err != nil, "a declared define takes no value")
		pop(&desc.extra_defines)
		create(t, resources, &desc, "mesh_desc.texture_handles length (6) exceeds maximum (5)")
		pop(&desc.texture_handles)
		create(t, resources, &desc, "unknown texture handle 1000009")

		// A mesh that no renderer has, whose program a new binding is checked
		// against.
		mesh := insert_render_handle(
			OWNER,
			mln_engine.Objects_Mesh{program = &program},
			proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map(mln_engine.Objects_Mesh) {return &tables.meshes},
		)
		defer release_mesh(mesh)
		bind := mln_plugin_abi.Mesh_Bind_Vertices_Req {
			mesh_handle = mesh,
			binding = {buffer_handle = buffer, attributes = temp(attribute[:])},
		}
		reply, err = mesh_bind_vertices(OWNER, resources, wire_bytes(t, bind))
		expect_invalid(t, reply, err, "vertex_binding.stride must not be zero")
		bind.binding.stride = 8
		reply, err = mesh_bind_vertices(OWNER, resources, wire_bytes(t, bind))
		expect_invalid(t, reply, err, "program 'test' has no attribute named 'a_color'")

		// Without ground, or with centers cut short, a height cache does
		// nothing.
		layer_frame: mln_engine.Layer_Frame
		apply := mln_plugin_abi.Ground_Heights_Apply_Req {
			mesh_handle      = mesh,
			resources_handle = resources,
			frame_handle     = call_scope_register(&scope, &layer_frame),
			attribute_name   = "a_height",
		}
		reply, err = ground_heights_apply(OWNER, 1000009, wire_bytes(t, apply), nil)
		expect_invalid(t, reply, err, "program 'test' has no attribute named 'a_height'")
		apply.attribute_name = "a_pos"
		reply, err = ground_heights_apply(OWNER, 1000009, wire_bytes(t, apply), []u8{1, 2, 3})
		testing.expect(t, err == nil)
		host_reply_destroy(&reply)

		for buffer_reply in ([?]Host_Reply{vertex_buffer_release(OWNER, buffer), index_buffer_release(OWNER, desc.indexes_handle)}) {
			buffer_reply := buffer_reply
			host_reply_destroy(&buffer_reply)
		}
	}

	temp :: proc(items: []$T) -> [dynamic]T {
		return slice.clone_to_dynamic(items, context.temp_allocator)
	}

	@(test)
	port__plugin_host__resources__draw_groups_take_composites_and_lends :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		draws := mln_engine.draws_default()
		defer mln_engine.draws_destroy(&draws)
		handle := call_scope_register(&scope, &draws)

		composite := mln_plugin_abi.Draws_Set_Composite_Req {
			composite = mln_plugin_abi.Wire_Composite{opacity = 0.5, blend = .Multiply, frame_depth = true},
		}
		reply, err := draws_set_composite(OWNER, handle, wire_bytes(t, composite))
		testing.expect(t, err == nil)
		host_reply_destroy(&reply)
		testing.expect_value(
			t,
			draws.main.composite,
			mln_engine.Composite{opacity = 0.5, blend = .Multiply, frame_depth = true},
		)
		composite.target_handle = mln_plugin_abi.SHADOW_DRAW_GROUP
		reply, err = draws_set_composite(OWNER, handle, wire_bytes(t, composite))
		expect_invalid(t, reply, err, "shadow draw group cannot be composited")
		testing.expect(t, draws.shadow == nil)
		composite.target_handle = u64(1000009)
		reply, err = draws_set_composite(OWNER, handle, wire_bytes(t, composite))
		expect_invalid(t, reply, err, "unknown target handle 1000009")
		composite = {}
		reply, err = draws_set_composite(OWNER, handle, wire_bytes(t, composite))
		testing.expect(t, err == nil)
		host_reply_destroy(&reply)
		testing.expect_value(t, draws.main.composite, nil)

		// The options are checked before the target, and that before the mesh.
		options := mln_plugin_abi.Wire_Draw_Options {
			depth = mln_plugin_abi.Wire_Depth_Mode_Layer{sub_layer = 3},
		}
		push :: proc(
			handle: u64,
			target: Maybe(u64),
			options: mln_plugin_abi.Wire_Draw_Options,
		) -> (
			reply: Host_Reply,
			err: Error,
		) {
			req := make([dynamic]u8, context.temp_allocator)
			abi_error(mln_plugin_abi.encode_draws_push_req_into(&req, target, 1000007, nil, options, nil)) or_return
			return draws_push(OWNER, handle, req[:], nil)
		}
		reply, err = push(handle, u64(1000009), options)
		expect_invalid(t, reply, err, "depth sub_layer must be below 3")
		options.depth = mln_plugin_abi.Wire_Depth_Mode_Off{}
		reply, err = push(handle, u64(1000009), options)
		expect_invalid(t, reply, err, "unknown target handle 1000009")
		reply, err = push(handle, mln_plugin_abi.SHADOW_DRAW_GROUP, options)
		expect_invalid(t, reply, err, "unknown mesh handle 1000007")
		testing.expect(t, draws.shadow == nil, "an unknown mesh makes no group")

		at := mln_plugin_abi.lend_at_pod_to_bytes(.Pass)
		reply, err = draws_lend(OWNER, handle, at[:])
		testing.expect(t, err == nil)
		host_reply_destroy(&reply)
		testing.expect_value(t, draws.lends, [mln_engine.Lend_At]bool{.Before_Passes = false, .Pass = true})
		at = mln_plugin_abi.lend_at_pod_to_bytes(.Before_Passes)
		reply, err = draws_lend(OWNER, handle, at[:])
		testing.expect(t, err == nil)
		host_reply_destroy(&reply)
		testing.expect_value(t, draws.lends, [mln_engine.Lend_At]bool{.Before_Passes = true, .Pass = true})
		reply, err = draws_lend(OWNER, handle, []u8{9, 0, 0, 0})
		testing.expect(t, err != nil, "an unknown lend")
		host_reply_destroy(&reply)
	}

	// What a guest saw of its work's end.
	Guest_Log :: struct {
		calls:    int,
		op:       u32,
		handle:   u64,
		end:      mln_plugin_abi.Gpu_End_Pod,
		releases: int,
	}

	guest_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		handle: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		_: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		log_ := (^Guest_Log)(plugin_data)
		log_.calls += 1
		log_.op = opcode
		log_.handle = handle
		log_.end, _ = mln_plugin_abi.gpu_end_pod_from_bytes(([^]u8)(request.data)[:request.size])
		return .Ok
	}

	guest_release :: proc "c" (user_data: rawptr) {
		(^Guest_Log)(user_data).releases += 1
	}

	// Work pushed once the renderer went runs at once, as lost, and only when
	// the call commits; the host takes the guest's data then, and releases it
	// after the work.
	@(test)
	port__plugin_host__resources__work_after_a_lost_renderer_ends_as_lost :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		after_gpu: mln_engine.After_Gpu
		borrowed := call_scope_register(&scope, &after_gpu)
		reply, err := after_gpu_clone(OWNER, borrowed)
		kept := expect_handle(t, reply, err)
		reply, err = after_gpu_clone(OWNER, kept)
		again := expect_handle(t, reply, err)
		testing.expect(t, kept != borrowed && again != kept)
		reply, err = after_gpu_clone(STRANGER, kept)
		expect_invalid(t, reply, err, fmt.tprintf("unknown after_gpu handle %d", kept))

		log_: Guest_Log
		callbacks := mln_plugin_abi.Registration_Callbacks {
			size              = size_of(mln_plugin_abi.Registration_Callbacks),
			invoke            = guest_invoke,
			user_data         = &log_,
			release_user_data = guest_release,
		}
		payload := slice.bytes_from_ptr(&callbacks, size_of(callbacks))
		callback_id := mln_plugin_abi.encode_u64(77)
		reply, err = after_gpu_push(OWNER, kept, []u8{1}, payload)
		testing.expect(t, err != nil, "a callback's id is eight bytes")
		host_reply_destroy(&reply)
		reply, err = after_gpu_push(OWNER, kept, callback_id[:], nil)
		testing.expect(t, err != nil, "a native guest names its callbacks")
		host_reply_destroy(&reply)

		// A reply that never commits leaves the data with the guest.
		reply, err = after_gpu_push(OWNER, kept, callback_id[:], payload)
		testing.expect(t, err == nil && reply.on_commit != nil)
		host_reply_destroy(&reply)
		testing.expect_value(t, log_, Guest_Log{})

		reply, err = after_gpu_push(OWNER, again, callback_id[:], payload)
		commit, ok := reply.on_commit.?
		if testing.expect(t, err == nil && ok) {
			reply.on_commit = nil
			commit_err: Error
			support.task_run(&commit, &commit_err)
			testing.expect(t, commit_err == nil)
			testing.expect_value(
				t,
				log_,
				Guest_Log {
					calls = 1,
					op = u32(mln_plugin_abi.Guest_Op.Gpu_End),
					handle = 77,
					end = .Context_Lost,
					releases = 1,
				},
			)
		}
		host_reply_destroy(&reply)

		for handle in ([?]u64{kept, again}) {
			released := after_gpu_release(OWNER, handle)
			host_reply_destroy(&released)
			reply, err = after_gpu_clone(OWNER, handle)
			expect_invalid(t, reply, err, fmt.tprintf("unknown after_gpu handle %d", handle))
		}
	}

	// The calls of the contexts and of the query.

	@(test)
	port__plugin_host__context__a_built_tile_reads_back :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		bucket := mln_engine.dynamic_bucket_default()
		defer mln_engine.dynamic_bucket_destroy(&bucket)
		builder := call_scope_register(&scope, Borrowed_Entry_Tile_Geometry_Builder(&bucket))
		geometry := call_scope_register(&scope, Borrowed_Entry_Tile_Geometry(&bucket))

		add := wire_bytes(t, mln_plugin_abi.Add_Vertices_Req{vertex_count = 3, stride = 2})
		reply, err := tile_geom_builder_add_vertices(builder, add, []u8{1, 2, 3, 4, 5, 6})
		expect_index(t, reply, err, 0)
		add = wire_bytes(t, mln_plugin_abi.Add_Vertices_Req{vertex_count = 1, stride = 4})
		reply, err = tile_geom_builder_add_vertices(builder, add, []u8{7, 8, 9, 10})
		expect_index(t, reply, err, 1)
		reply, err = tile_geom_builder_add_vertices(builder, add, []u8{7, 8, 9})
		testing.expect(t, err != nil, "a vertex is cut short")
		host_reply_destroy(&reply)
		testing.expect_value(t, len(bucket.vertices), 2)
		testing.expect(
			t,
			slice.equal(mln_engine.geometry_list_data(&bucket.vertices[0].bytes), []u8{1, 2, 3, 4, 5, 6}),
		)

		reply, err = tile_geom_builder_add_indexes(builder, []u8{1, 0, 2, 1, 255, 255})
		expect_index(t, reply, err, 0)
		reply, err = tile_geom_builder_add_indexes(builder, nil)
		expect_index(t, reply, err, 1)
		reply, err = tile_geom_builder_add_indexes(builder, []u8{1, 0, 2})
		testing.expect(t, err != nil, "an index is cut short")
		host_reply_destroy(&reply)
		testing.expect(
			t,
			slice.equal(mln_engine.geometry_list_data(&bucket.indexes[0]), []u16{1, 258, 65535}),
			"little-endian indexes",
		)

		range := mln_plugin_abi.Wire_Draw_Range {
			first_index    = 1,
			index_count    = 2,
			base_vertex    = -3,
			first_instance = 4,
			instance_count = 5,
		}
		reply, err = tile_geom_builder_add_draw_range(builder, wire_bytes(t, range))
		expect_empty(t, reply, err)
		// The last metadata wins.
		reply, err = tile_geom_builder_set_metadata(builder, []u8{1})
		expect_empty(t, reply, err)
		reply, err = tile_geom_builder_set_metadata(builder, []u8{2, 3})
		expect_empty(t, reply, err)
		max_elevation := mln_plugin_abi.encode_f32(12.5)
		reply, err = tile_geom_builder_set_max_elevation(builder, max_elevation[:])
		expect_empty(t, reply, err)

		reply, err = tile_geometry_info(geometry)
		info, metadata := expect_reply(t, mln_plugin_abi.Tile_Geometry_Info_Reply, reply, err)
		testing.expect(
			t,
			slice.equal(
				info.vertex_streams[:],
				[]mln_plugin_abi.Vertex_Stream_Info{{count = 3, stride = 2}, {count = 1, stride = 4}},
			),
		)
		testing.expect(t, slice.equal(info.index_counts[:], []u32{3, 0}))
		testing.expect(t, slice.equal(info.draw_ranges[:], []mln_plugin_abi.Wire_Draw_Range{range}))
		testing.expect_value(t, info.max_elevation, 12.5)
		testing.expect(t, slice.equal(metadata, []u8{2, 3}))

		// A finished tile isn't built on, and one being built isn't drawn.
		reply, err = tile_geometry_info(builder)
		expect_invalid(t, reply, err, fmt.tprintf("invalid tile_geometry handle %d", builder))
		reply, err = tile_geom_builder_set_metadata(geometry, nil)
		expect_invalid(t, reply, err, fmt.tprintf("invalid tile_geometry_builder handle %d", geometry))

		item := mln_plugin_abi.Wire_Collision_Item {
			anchor         = {1, 2},
			elevation      = 3,
			base_box_px    = {4, 5, 6, 7},
			sort_key       = 8,
			cross_tile_key = 9,
			feature_index  = 10,
		}
		reply, err = tile_geom_builder_add_collision_item(builder, wire_bytes(t, item))
		expect_index(t, reply, err, 0)
		reply, err = tile_geom_builder_add_collision_item(builder, wire_bytes(t, mln_plugin_abi.Wire_Collision_Item{}))
		expect_index(t, reply, err, 1)
		testing.expect_value(
			t,
			bucket.collision_items[0],
			mln_engine.Dynamic_Collision_Item {
				anchor = {1, 2},
				elevation = 3,
				base_box_px = {4, 5, 6, 7},
				sort_key = 8,
				cross_tile_key = 9,
				feature_index = 10,
			},
		)
	}

	// A layer or a slot that the bucket has no binders of draws its constant.
	@(test)
	port__plugin_host__context__absent_binders_have_no_statistics :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		bucket := mln_engine.dynamic_bucket_default()
		defer mln_engine.dynamic_bucket_destroy(&bucket)
		geometry := call_scope_register(&scope, Borrowed_Entry_Tile_Geometry(&bucket))

		key := wire_bytes(t, "part")
		for slot in ([?]u32{0, 65536}) {
			for payload in ([?][]u8{nil, key}) {
				req := make([dynamic]u8, context.temp_allocator)
				abi_err := mln_plugin_abi.encode_binder_interp_req_into(&req, "missing", slot, 3.5)
				testing.expect(t, abi_err == nil)
				reply, err := tile_geometry_binder_interpolation_factor(geometry, req[:], payload)
				factor, _ := expect_reply(t, f32, reply, err)
				testing.expect_value(t, factor, 0.0)
			}
		}
		stats := mln_plugin_abi.Binder_Stats_Req {
			layer_id   = "missing",
			paint_slot = 65535,
		}
		reply, err := tile_geometry_binder_statistics_max_f32(geometry, wire_bytes(t, stats))
		max_f32, _ := expect_reply(t, Maybe(f32), reply, err)
		testing.expect_value(t, max_f32, nil)
		stats.paint_slot = 65536
		reply, err = tile_geometry_binder_statistics_max_f32(geometry, wire_bytes(t, stats))
		expect_invalid(t, reply, err, "paint_slot out of range")
	}

	@(test)
	port__plugin_host__context__a_decoder_fills_its_resource :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		builder: mln_engine.Resource_Decode_Builder
		defer mln_engine.resource_decode_builder_destroy(&builder)
		handle := call_scope_register(&scope, &builder)
		reply, err := resource_builder_set_layout(handle, []u8{1, 2, 3})
		expect_empty(t, reply, err)
		reply, err = resource_builder_set_layout(handle, []u8{4})
		expect_empty(t, reply, err)
		testing.expect(t, slice.equal(builder.layout[:], []u8{4}))
		reply, err = resource_builder_add_buffer(handle, []u8{5, 6})
		expect_index(t, reply, err, 0)
		reply, err = resource_builder_add_buffer(handle, nil)
		expect_index(t, reply, err, 1)
		testing.expect(t, slice.equal(builder.buffers[0].bytes[:], []u8{5, 6}))
		straight := wire_bytes(t, mln_plugin_abi.Wire_Image_Alpha.Straight)
		reply, err = resource_builder_add_encoded_image(handle, straight, []u8{7})
		expect_index(t, reply, err, 0)
		premultiplied := wire_bytes(t, mln_plugin_abi.Wire_Image_Alpha.Premultiplied)
		reply, err = resource_builder_add_encoded_image(handle, premultiplied, []u8{8})
		expect_index(t, reply, err, 1)
		testing.expect_value(t, builder.pending_images[0].premultiplied, false)
		testing.expect_value(t, builder.pending_images[1].premultiplied, true)
		testing.expect(t, slice.equal(builder.pending_images[1].bytes[:], []u8{8}))
		reply, err = resource_builder_add_buffer(0, nil)
		expect_invalid(t, reply, err, "invalid resource_builder handle 0")
	}

	@(test)
	port__plugin_host__context__a_loaded_resource_outlives_the_call_that_found_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)

		decoded: mln_engine.Decoded_Resource
		append(&decoded.buffers, mln_engine.Decoded_Buffer{bytes = slice.clone_to_dynamic([]u8{1, 2, 3})})
		append(
			&decoded.images,
			mln_engine.Decoded_Image {
				width = 1,
				height = 2,
				premultiplied = true,
				pixels = slice.clone_to_dynamic([]u8{1, 2, 3, 4, 5, 6, 7, 8}),
			},
			mln_engine.Decoded_Image{width = 3, height = 4},
		)
		loaded := support.arc_create(
			mln_engine.Layer_Resource {
				state = mln_engine.Resource_State_Loaded {
					id = 77,
					value = support.arc_create(decoded, mln_engine.decoded_resource_destroy),
				},
			},
			mln_engine.layer_resource_destroy,
		)
		loading := support.arc_create(mln_engine.Layer_Resource{}, mln_engine.layer_resource_destroy)
		paint: mln_engine.Paint_Resources
		append(&paint.slots, 9, 4)
		append(&paint.paint_held, loading, loaded)
		tile_cx := Host_Tile_Cx {
			paint_resources = &paint,
		}
		prepare_cx := Host_Prepare_Cx {
			paint_resources = &paint,
		}
		handle := call_scope_register(&scope, &tile_cx)
		prepare := call_scope_register(&scope, &prepare_cx)

		// The slot that has not loaded, and one that names no file.
		for slot in ([?]u32{9, 0}) {
			reply, err := paint_resource(OWNER, handle, wire_bytes(t, mln_plugin_abi.U32_Req{value = slot}))
			meta, _ := expect_reply(t, Maybe(mln_plugin_abi.Loaded_Resource_Meta), reply, err)
			testing.expect_value(t, meta, nil)
		}
		slot := wire_bytes(t, mln_plugin_abi.U32_Req{value = 4})
		reply, err := paint_resource(OWNER, 0, slot)
		expect_invalid(t, reply, err, "invalid tile_cx/prepare_cx handle 0")
		reply, err = paint_resource(OWNER, prepare, slot)
		meta, _ := expect_reply(t, Maybe(mln_plugin_abi.Loaded_Resource_Meta), reply, err)
		resource, ok := meta.?
		if !testing.expect(t, ok) {
			return
		}
		testing.expect_value(
			t,
			resource,
			mln_plugin_abi.Loaded_Resource_Meta{handle = resource.handle, id = 77, buffer_count = 1, image_count = 2},
		)
		released := loaded_resource_release(OWNER, resource.handle)
		host_reply_destroy(&released)
		reply, err = paint_resource(OWNER, handle, slot)
		meta, _ = expect_reply(t, Maybe(mln_plugin_abi.Loaded_Resource_Meta), reply, err)
		resource, _ = meta.?
		reply, err = loaded_resource_downgrade(OWNER, resource.handle)
		weak := expect_handle(t, reply, err)

		first := wire_bytes(t, mln_plugin_abi.U32_Req{value = 0})
		second := wire_bytes(t, mln_plugin_abi.U32_Req{value = 1})
		third := wire_bytes(t, mln_plugin_abi.U32_Req{value = 2})
		reply, err = loaded_resource_buffer(STRANGER, resource.handle, first)
		expect_invalid(t, reply, err, fmt.tprintf("unknown loaded_resource handle %d", resource.handle))
		expect_alive(t, OWNER, weak, true)
		expect_alive(t, STRANGER, weak, false)

		// The layer lets go of its files, but what the guest keeps stays.
		mln_engine.paint_resources_destroy(&paint)
		expect_alive(t, OWNER, weak, false)
		reply, err = loaded_resource_buffer(OWNER, resource.handle, first)
		present, bytes_ := expect_reply(t, mln_plugin_abi.Bool_Reply, reply, err)
		testing.expect_value(t, present.value, true)
		testing.expect(t, slice.equal(bytes_, []u8{1, 2, 3}))
		reply, err = loaded_resource_buffer(OWNER, resource.handle, second)
		present, bytes_ = expect_reply(t, mln_plugin_abi.Bool_Reply, reply, err)
		testing.expect_value(t, present.value, false)
		testing.expect_value(t, len(bytes_), 0)

		reply, err = loaded_resource_image(OWNER, resource.handle, first)
		image, pixels := expect_reply(t, Maybe(mln_plugin_abi.Decoded_Image_Meta), reply, err)
		testing.expect_value(
			t,
			image,
			mln_plugin_abi.Decoded_Image_Meta{width = 1, height = 2, alpha = .Premultiplied},
		)
		testing.expect(t, slice.equal(pixels, []u8{1, 2, 3, 4, 5, 6, 7, 8}))
		reply, err = loaded_resource_image(OWNER, resource.handle, second)
		image, _ = expect_reply(t, Maybe(mln_plugin_abi.Decoded_Image_Meta), reply, err)
		testing.expect_value(t, image, mln_plugin_abi.Decoded_Image_Meta{width = 3, height = 4, alpha = .Straight})
		reply, err = loaded_resource_image(OWNER, resource.handle, third)
		image, _ = expect_reply(t, Maybe(mln_plugin_abi.Decoded_Image_Meta), reply, err)
		testing.expect_value(t, image, nil)

		released = loaded_resource_release(OWNER, resource.handle)
		host_reply_destroy(&released)
		reply, err = loaded_resource_image(OWNER, resource.handle, first)
		expect_invalid(t, reply, err, fmt.tprintf("unknown loaded_resource handle %d", resource.handle))
		released = weak_resource_release(OWNER, weak)
		host_reply_destroy(&released)
	}

	expect_alive :: proc(t: ^testing.T, owner: Handle_Owner, handle: u64, expected: bool, loc := #caller_location) {
		reply, err := weak_resource_is_alive(owner, handle)
		alive, _ := expect_reply(t, mln_plugin_abi.Bool_Reply, reply, err, loc)
		testing.expect_value(t, alive.value, expected, loc = loc)
	}

	@(test)
	port__plugin_host__context__an_update_picks_tiles_and_bounds :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		picked: [dynamic]mln_engine.Overscaled_Tile_ID
		defer delete(picked)
		bounds: [2]f32
		raw := mln_engine.Dynamic_Update_Cx {
			picked           = &picked,
			picks_tiles      = true,
			elevation_bounds = &bounds,
		}
		cx := Host_Update_Cx {
			source_max_zoom = u8(14),
			raw_cx          = &raw,
		}
		handle := call_scope_register(&scope, &cx)
		reply, err := update_cx_info(handle)
		info, _ := expect_reply(t, mln_plugin_abi.Update_Cx_Info_Reply, reply, err)
		testing.expect_value(t, info.source_max_zoom, u8(14))
		testing.expect_value(t, len(info.tile_handles), 0)

		a := mln_plugin_abi.Wire_Tile_Id {
			overscaled_z = 2,
			canonical_z  = 2,
			canonical_x  = 1,
			canonical_y  = 3,
		}
		b := a
		b.wrap = -1
		tiles := slice.clone_to_dynamic([]mln_plugin_abi.Wire_Tile_Id{a, b, a}, context.temp_allocator)
		reply, err = update_cx_pick_tiles(handle, wire_bytes(t, tiles))
		expect_empty(t, reply, err)
		if testing.expect_value(t, len(picked), 2) {
			testing.expect_value(t, from_overscaled_tile_id(picked[0]), b)
			testing.expect_value(t, from_overscaled_tile_id(picked[1]), a)
		}
		// One tile that isn't, and the picks stay.
		tiles[1].wrap = 40000
		reply, err = update_cx_pick_tiles(handle, wire_bytes(t, tiles))
		expect_invalid(t, reply, err, "tile_id.wrap out of range")
		testing.expect_value(t, len(picked), 2)

		pair := mln_plugin_abi.encode_f32_pair(-1.5, 200)
		reply, err = update_cx_set_elevation_bounds(handle, pair[:])
		expect_empty(t, reply, err)
		testing.expect_value(t, bounds, [2]f32{-1.5, 200})
		reply, err = update_cx_set_elevation_bounds(handle, pair[:4])
		testing.expect(t, err != nil, "the bounds are cut short")
		host_reply_destroy(&reply)
	}

	@(test)
	port__plugin_host__query__a_query_takes_the_features_it_is_given :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		hits: [dynamic]mln_engine.Tile_Feature
		defer {
			support.destroy_list(&hits, mln_engine.tile_feature_destroy)
		}
		cx := Host_Frame_Query_Cx {
			hits = &hits,
		}
		handle := call_scope_register(&scope, &cx)
		reply, err := frame_query_cx_push_point_feature(
			handle,
			wire_bytes(t, mln_plugin_abi.Wire_Lat_Lng{latitude = 10.5, longitude = -20.25}),
		)
		expect_empty(t, reply, err)
		if testing.expect_value(t, len(hits), 1) {
			// GeoJSON's order: the longitude first.
			point, is_point := hits[0].geometry.?.(geo_types.Point(f64))
			testing.expect(t, is_point)
			testing.expect_value(t, point, geo_types.point_make(-20.25, 10.5))
		}
		_, geo_err := mln_style.lat_lng_make(91, 0)
		reply, err = frame_query_cx_push_point_feature(
			handle,
			wire_bytes(t, mln_plugin_abi.Wire_Lat_Lng{latitude = 91}),
		)
		if testing.expect(t, geo_err != nil) {
			expect_invalid(t, reply, err, geo_err.message)
		}

		json := `{"type":"Feature","geometry":{"type":"Point","coordinates":[1,2]},"properties":{"a":3}}`
		reply, err = frame_query_cx_push_feature_json(handle, transmute([]u8)json)
		expect_empty(t, reply, err)
		if testing.expect_value(t, len(hits), 2) {
			point, is_point := hits[1].geometry.?.(geo_types.Point(f64))
			testing.expect(t, is_point)
			testing.expect_value(t, point, geo_types.point_make(1.0, 2.0))
		}
		reply, err = frame_query_cx_push_feature_json(handle, []u8{0xFF})
		expect_invalid(t, reply, err, "geojson_feature must be valid UTF-8")
		json = `{"type":"Point","coordinates":[1,2]}`
		reply, err = frame_query_cx_push_feature_json(handle, transmute([]u8)json)
		if testing.expect(t, err != nil) {
			testing.expect(
				t,
				strings.contains(err.message, "geojson_feature must be a GeoJSON Feature object"),
				err.message,
			)
		}
		host_reply_destroy(&reply)
		testing.expect_value(t, len(hits), 2)
	}
}
