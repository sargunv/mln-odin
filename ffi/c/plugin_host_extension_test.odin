#+test
#+private file
package mln_ffi_c

@(require) import "core:fmt" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import "core:testing" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins
@(require) import "mln:support/testkit" // feature: plugins
@(require) import geo_types "mln:third_party/geo_types" // feature: plugins

// What the host's side of compiled expressions and feature transforms answers a
// guest, called without one. The plugins of ffi/plugin-c/tests/plugin_c reach
// it from the guest's side.

when FEATURE_PLUGINS {
	// The owner of this file's handles, and another that must not see them.
	OWNER :: Handle_Owner(0x7E59)
	STRANGER :: Handle_Owner(0x7E5A)

	// `value` as a request, in temp memory.
	wire_bytes :: proc(t: ^testing.T, value: $T, loc := #caller_location) -> []u8 {
		value := value
		bytes_, err := mln_plugin_abi.encode_wire(&value, context.temp_allocator)
		testing.expectf(t, err == nil, "encode: %v", err, loc = loc)
		return bytes_[:]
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

	// A call that must succeed with nothing to say.
	expect_empty :: proc(t: ^testing.T, reply: Host_Reply, err: Error, loc := #caller_location) {
		reply := reply
		if testing.expect(t, err == nil, err.message if err != nil else "", loc = loc) {
			testing.expect_value(t, len(mln_plugin_abi.reply_bytes_as_slice(&reply.reply)), 0, loc = loc)
			testing.expect_value(t, len(mln_plugin_abi.reply_bytes_as_slice(&reply.payload)), 0, loc = loc)
		}
		host_reply_destroy(&reply)
	}

	// A call that must fail with `expected`.
	expect_failure :: proc(
		t: ^testing.T,
		reply: Host_Reply,
		err: Error,
		status_: mln_status,
		expected: string,
		loc := #caller_location,
	) {
		reply := reply
		host_reply_destroy(&reply)
		if !testing.expect(t, err != nil, expected, loc = loc) {
			return
		}
		testing.expect_value(t, error_status(err), status_, loc = loc)
		testing.expect_value(t, err.message, expected, loc = loc)
	}

	expect_invalid :: proc(t: ^testing.T, reply: Host_Reply, err: Error, expected: string, loc := #caller_location) {
		expect_failure(t, reply, err, .INVALID_ARGUMENT, expected, loc)
	}

	// An expression compiles for its kind, tells its context what it depends on, and
	// evaluates for its kind's fallback, until its owner releases it.
	@(test)
	port__plugin_host__extension__an_expression_evaluates_for_its_own_kind :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		functions := mln_style.functions_with_builtins()
		defer support.arc_release(functions)
		compile_cx := Host_Expr_Compile_Cx {
			functions    = functions,
			dependencies = {},
		}
		compile_handle := call_scope_register(&scope, &compile_cx)
		parameters := mln_style.property_evaluation_parameters_make(4.0)
		defer mln_style.property_evaluation_parameters_destroy(&parameters)
		evaluate_handle := call_scope_register(&scope, &parameters)

		compile :: proc(
			t: ^testing.T,
			cx: u64,
			kind: mln_plugin_abi.Compiled_Expr_Kind,
			json_: string,
			loc := #caller_location,
		) -> u64 {
			req := wire_bytes(t, mln_plugin_abi.Expr_Compile_Req{kind = kind}, loc)
			reply, err := expr_compile(OWNER, cx, req, transmute([]u8)json_)
			defer host_reply_destroy(&reply)
			if !testing.expect(t, err == nil, err.message if err != nil else "", loc = loc) {
				return 0
			}
			handle, decode_err := mln_plugin_abi.decode_u64(mln_plugin_abi.reply_bytes_as_slice(&reply.reply))
			testing.expect(t, decode_err == nil, loc = loc)
			return handle
		}
		evaluate :: proc(
			t: ^testing.T,
			owner: Handle_Owner,
			cx, expr: u64,
			fallback: mln_plugin_abi.Compiled_Expr_Value,
			loc := #caller_location,
		) -> mln_plugin_abi.Compiled_Expr_Value {
			req := wire_bytes(t, mln_plugin_abi.Eval_Compiled_Expr_Req{expr_handle = expr, fallback = fallback}, loc)
			reply, err := evaluate_cx_eval_expr(owner, cx, req)
			value, _ := expect_reply(t, mln_plugin_abi.Compiled_Expr_Value, reply, err, loc)
			return value
		}

		vec2 := compile(t, compile_handle, .Vec2, `[1, 2]`)
		color_ := compile(t, compile_handle, .Color, `"#ff0000"`)
		testing.expect(t, compile_cx.dependencies == {})
		number := compile(t, compile_handle, .F32, `["interpolate", ["linear"], ["zoom"], 0, 0, 8, 16]`)
		testing.expect(t, compile_cx.dependencies == {.Zoom})
		compile(t, compile_handle, .F32, `3`)
		testing.expect(t, compile_cx.dependencies == {.Zoom}, "dependencies add up")

		BLUE :: mln_plugin_abi.Wire_Color {
			r = 0,
			g = 0,
			b = 1,
			a = 1,
		}
		RED :: mln_plugin_abi.Wire_Color {
			r = 1,
			g = 0,
			b = 0,
			a = 1,
		}
		ORIGIN :: mln_plugin_abi.Wire_Vec2 {
			x = 7,
			y = 8,
		}
		testing.expect_value(t, evaluate(t, OWNER, evaluate_handle, number, f32(1)), f32(8))
		testing.expect_value(t, evaluate(t, OWNER, evaluate_handle, color_, BLUE), RED)
		testing.expect_value(
			t,
			evaluate(t, OWNER, evaluate_handle, vec2, ORIGIN),
			mln_plugin_abi.Wire_Vec2{x = 1, y = 2},
		)
		// A fallback of another kind, another owner and an unknown handle.
		testing.expect_value(t, evaluate(t, OWNER, evaluate_handle, number, BLUE), BLUE)
		testing.expect_value(t, evaluate(t, OWNER, evaluate_handle, color_, f32(1)), f32(1))
		testing.expect_value(t, evaluate(t, OWNER, evaluate_handle, vec2, f32(1)), f32(1))
		testing.expect_value(t, evaluate(t, STRANGER, evaluate_handle, number, f32(1)), f32(1))
		testing.expect_value(t, evaluate(t, OWNER, evaluate_handle, 1000009, ORIGIN), ORIGIN)

		req := wire_bytes(t, mln_plugin_abi.Expr_Compile_Req{kind = .F32})
		reply, err := expr_compile(OWNER, compile_handle, req, []u8{'"', 0xFF, '"'})
		expect_invalid(t, reply, err, "expression JSON must be valid UTF-8")
		reply, err = expr_compile(OWNER, evaluate_handle, req, nil)
		expect_invalid(t, reply, err, fmt.tprintf("invalid expr_compile_cx handle %d", evaluate_handle))
		reply, err = expr_compile(OWNER, compile_handle, req, transmute([]u8)string(`{`))
		host_reply_destroy(&reply)
		if testing.expect(t, err != nil, "the JSON ends early") {
			testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
			testing.expect(t, strings.has_prefix(err.message, "invalid JSON: "), err.message)
		}

		released := compiled_expr_release(OWNER, number)
		host_reply_destroy(&released)
		testing.expect_value(t, evaluate(t, OWNER, evaluate_handle, number, f32(1)), f32(1))
		for handle in ([2]u64{vec2, color_}) {
			released = compiled_expr_release(OWNER, handle)
			host_reply_destroy(&released)
		}
		drain_owner_handles(OWNER)
	}

	// A builder takes the rings that its payload holds, whole, for a feature that the
	// target has; a refused call edits nothing.
	@(test)
	port__plugin_host__extension__a_transform_builder_takes_whole_rings :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		edits := mln_engine.Transform_Edits {
			feature_count = 3,
		}
		edits.edits.allocator = context.allocator
		defer mln_engine.transform_edits_destroy(&edits)
		builder := call_scope_register(&scope, &edits)

		replace :: proc(
			t: ^testing.T,
			builder: u64,
			feature_index: u32,
			feature_type: mln_plugin_abi.Wire_Feature_Type,
			ring_lengths: []u32,
			points: [][2]i16,
		) -> (
			reply: Host_Reply,
			err: Error,
		) {
			req := mln_plugin_abi.Transform_Builder_Replace_Geometry_Req {
				feature_index = feature_index,
				feature_type  = feature_type,
				ring_lengths  = slice.clone_to_dynamic(ring_lengths, context.temp_allocator),
			}
			payload := mln_plugin_abi.encode_i16_pairs(points, context.temp_allocator)
			return transform_builder_replace_geometry(builder, wire_bytes(t, req), payload[:])
		}

		points := [][2]i16{{1, 2}, {3, 4}, {-5, 6}, {7, -8}, {9, 10}}
		reply, err := replace(t, builder, 0, .Polygon, {3, 3}, points)
		expect_invalid(t, reply, err, "replace_geometry payload shorter than ring_lengths")
		reply, err = replace(t, builder, 0, .Polygon, {3, 1}, points)
		expect_invalid(t, reply, err, "replace_geometry payload has trailing points")
		reply, err = replace(t, builder, 3, .Polygon, {3, 2}, points)
		expect_invalid(t, reply, err, "feature index 3 out of range (count 3)")
		reply, err = replace(t, builder + 1, 0, .Polygon, {3, 2}, points)
		expect_invalid(t, reply, err, fmt.tprintf("invalid transform_builder handle %d", builder + 1))
		drop_req :: proc(t: ^testing.T, index: u32) -> []u8 {
			return wire_bytes(t, mln_plugin_abi.U32_Req{value = index})
		}
		reply, err = transform_builder_drop_feature(builder, drop_req(t, 3))
		expect_invalid(t, reply, err, "feature index 3 out of range (count 3)")
		testing.expect_value(t, len(edits.edits), 0)

		reply, err = replace(t, builder, 2, .Polygon, {3, 2}, points)
		expect_empty(t, reply, err)
		reply, err = replace(t, builder, 0, .Line_String, {5}, points)
		expect_empty(t, reply, err)
		reply, err = replace(t, builder, 1, .Point, {}, nil)
		expect_empty(t, reply, err)
		reply, err = transform_builder_drop_feature(builder, drop_req(t, 2))
		expect_empty(t, reply, err)
		if !testing.expect_value(t, len(edits.edits), 4) {
			return
		}
		expect_rings :: proc(
			t: ^testing.T,
			edits: ^mln_engine.Transform_Edits,
			at: int,
			index: u32,
			feature_type: mln_style.Feature_Type,
			ring_lengths: []int,
			points: [][2]i16,
			loc := #caller_location,
		) {
			edit := &edits.edits[at]
			testing.expect_value(t, edit.feature_index, index, loc = loc)
			geometry, is_geometry := &edit.edit.(mln_engine.Feature_Edit_Geometry)
			if !testing.expect(t, is_geometry, loc = loc) {
				return
			}
			testing.expect_value(t, geometry.feature_type, feature_type, loc = loc)
			if !testing.expect_value(t, len(geometry.rings.rings), len(ring_lengths), loc = loc) {
				return
			}
			offset := 0
			for ring, i in geometry.rings.rings {
				testing.expect_value(t, len(ring), ring_lengths[i], loc = loc)
				for p, j in ring {
					testing.expect_value(t, p, points[offset + j], loc = loc)
				}
				offset += len(ring)
			}
		}
		expect_rings(t, &edits, 0, 2, .Polygon, {3, 2}, points)
		expect_rings(t, &edits, 1, 0, .Line_String, {5}, points)
		testing.expect_value(t, edits.edits[2].feature_index, 1)
		_, dropped := edits.edits[2].edit.(mln_engine.Feature_Edit_Dropped)
		testing.expect(t, dropped, "a geometry without rings drops its feature")
		testing.expect_value(t, edits.edits[3].feature_index, 2)
		_, dropped = edits.edits[3].edit.(mln_engine.Feature_Edit_Dropped)
		testing.expect(t, dropped)
	}

	// A context tells its tile and config, and lends the rings of the features that a
	// guest loaded last, the target's and the auxiliary layer's apart.
	@(test)
	port__plugin_host__extension__a_transform_context_reads_its_features :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		feature :: proc(geometry: geo_types.Geometry(i16), id: mln_style.Identifier) -> mln_engine.Geo_Json_Feature {
			result := mln_engine.geo_json_feature_default()
			result.geometry = geometry
			result.id = id
			return result
		}
		line := make([dynamic][2]i16)
		append(&line, [2]i16{1, -2}, [2]i16{-5, 6})
		targets := [2]mln_engine.Geo_Json_Feature {
			feature(geo_types.Point(i16){{3, 4}}, mln_style.Identifier_Null{}),
			feature(geo_types.Line_String(i16){line}, u64(7)),
		}
		auxes := [2]mln_engine.Geo_Json_Feature {
			feature(geo_types.Point(i16){{10, 11}}, u64(1)),
			feature(geo_types.Point(i16){{8, 9}}, strings.clone("aux")),
		}
		defer {
			support.destroy_all(targets[:], mln_engine.geo_json_feature_destroy)
			support.destroy_all(auxes[:], mln_engine.geo_json_feature_destroy)
		}
		target_layer := mln_engine.Tile_Layer(mln_engine.Tile_Layer_Features{features = targets[:]})
		aux_layer := mln_engine.Tile_Layer(mln_engine.Tile_Layer_Features{features = auxes[:]})
		cx := mln_engine.Transform_Context {
			tile_id      = mln_engine.overscaled_tile_id_make(5, -1, {z = 4, x = 2, y = 3}),
			config       = {1, 2, 3},
			target_layer = &target_layer,
			aux_layer    = &aux_layer,
			aux_indices  = {1},
			allocator    = context.allocator,
		}
		defer mln_engine.transform_context_destroy(&cx)
		handle := call_scope_register(&scope, &cx)
		index :: proc(t: ^testing.T, value: u32) -> []u8 {
			return wire_bytes(t, mln_plugin_abi.U32_Req{value = value})
		}

		reply, err := transform_cx_info(handle)
		info, config := expect_reply(t, mln_plugin_abi.Transform_Cx_Info_Reply, reply, err)
		testing.expect_value(
			t,
			info,
			mln_plugin_abi.Transform_Cx_Info_Reply {
				tile_id = {overscaled_z = 5, wrap = -1, canonical_z = 4, canonical_x = 2, canonical_y = 3},
				zoom = 5.0,
				feature_count = 2,
				aux_feature_count = 1,
			},
		)
		testing.expect(t, slice.equal(config, []u8{1, 2, 3}))

		reply, err = transform_cx_feature_ring(handle, index(t, 0))
		expect_failure(t, reply, err, .NOT_FOUND, "feature ring 0 out of range")
		reply, err = transform_cx_load_feature(handle, index(t, 2))
		expect_invalid(t, reply, err, "target feature index 2 out of range (count 2)")
		reply, err = transform_cx_load_aux_feature(handle, index(t, 1))
		expect_invalid(t, reply, err, "auxiliary feature index 1 out of range (count 1)")

		reply, err = transform_cx_load_feature(handle, index(t, 0))
		point, _ := expect_reply(t, mln_plugin_abi.Wire_Transform_Feature_Info, reply, err)
		testing.expect_value(t, point.feature_type, mln_plugin_abi.Wire_Feature_Type.Point)
		testing.expect(t, point.id == nil)
		reply, err = transform_cx_load_feature(handle, index(t, 1))
		loaded, _ := expect_reply(t, mln_plugin_abi.Wire_Transform_Feature_Info, reply, err)
		testing.expect_value(t, loaded.feature_index, 1)
		testing.expect_value(t, loaded.feature_type, mln_plugin_abi.Wire_Feature_Type.Line_String)
		testing.expect_value(t, loaded.ring_count, 1)
		testing.expect(t, loaded.id == mln_plugin_abi.Wire_Feature_Id(u64(7)))
		testing.expect_value(t, loaded.bounds, [4]i16{-5, -2, 1, 6})
		reply, err = transform_cx_load_aux_feature(handle, index(t, 0))
		aux, _ := expect_reply(t, mln_plugin_abi.Wire_Transform_Feature_Info, reply, err)
		testing.expect_value(t, aux.feature_type, mln_plugin_abi.Wire_Feature_Type.Point)
		testing.expect_value(t, aux.ring_count, 1)
		testing.expect(t, aux.id == mln_plugin_abi.Wire_Feature_Id("aux"))
		testing.expect_value(t, aux.bounds, [4]i16{8, 9, 8, 9})

		expect_pairs :: proc(
			t: ^testing.T,
			reply: Host_Reply,
			err: Error,
			expected: [][2]i16,
			loc := #caller_location,
		) {
			reply := reply
			defer host_reply_destroy(&reply)
			if !testing.expect(t, err == nil, err.message if err != nil else "", loc = loc) {
				return
			}
			testing.expect_value(t, len(mln_plugin_abi.reply_bytes_as_slice(&reply.reply)), 0, loc = loc)
			pairs, pairs_err := mln_plugin_abi.decode_i16_pairs(
				mln_plugin_abi.reply_bytes_as_slice(&reply.payload),
				context.temp_allocator,
			)
			testing.expect(t, pairs_err == nil, loc = loc)
			testing.expectf(t, slice.equal(pairs[:], expected), "%v", pairs, loc = loc)
		}
		reply, err = transform_cx_feature_ring(handle, index(t, 0))
		expect_pairs(t, reply, err, {{1, -2}, {-5, 6}})
		reply, err = transform_cx_aux_feature_ring(handle, index(t, 0))
		expect_pairs(t, reply, err, {{8, 9}})
		reply, err = transform_cx_aux_feature_ring(handle, index(t, 1))
		expect_failure(t, reply, err, .NOT_FOUND, "aux feature ring 1 out of range")
	}

	// A plan attaches what the guest says: the layer, the auxiliary features it names,
	// the config, and what an empty auxiliary layer means.
	@(test)
	port__plugin_host__extension__a_transform_plan_keeps_its_attachments :: proc(t: ^testing.T) {
		testkit.begin(t)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		plan := mln_engine.Transform_Planner {
			allocator = context.allocator,
		}
		plan.attachments.allocator = context.allocator
		defer mln_engine.transform_planner_destroy(&plan)
		handle := call_scope_register(&scope, &plan)

		requests := [3]mln_plugin_abi.Transform_Plan_Attach_Req {
			{target_layer = "roads", aux = mln_plugin_abi.Wire_Transform_Aux_None{}, empty_aux = .Run},
			{target_layer = "water", aux = "clip-layer", empty_aux = .Pass_Through},
			{
				target_layer = "parks",
				aux = mln_plugin_abi.Wire_Transform_Aux_Source{source = "tiles", source_layer = "clip"},
				empty_aux = .Run,
			},
		}
		configs := [3][]u8{{1}, nil, {2, 3}}
		for request, i in requests {
			reply, err := transform_plan_attach(handle, wire_bytes(t, request), configs[i])
			expect_empty(t, reply, err)
		}
		reply, err := transform_plan_attach(handle + 1, wire_bytes(t, requests[0]), nil)
		expect_invalid(t, reply, err, fmt.tprintf("invalid transform_plan handle %d", handle + 1))
		if !testing.expect_value(t, len(plan.attachments), 3) {
			return
		}
		for &attachment, i in plan.attachments {
			testing.expect_value(t, attachment.target_layer, requests[i].target_layer)
			testing.expect(t, slice.equal(support.shared_slice_items(attachment.config), configs[i]))
			expected := mln_engine.Empty_Aux_Behavior.Pass_Through if i == 1 else .Run
			testing.expect_value(t, attachment.empty_aux, expected)
		}
		testing.expect_value(t, fmt.tprint(plan.attachments[0].aux), "Owned_Aux_None{}")
		layer, is_layer := plan.attachments[1].aux.(string)
		testing.expect(t, is_layer)
		testing.expect_value(t, layer, "clip-layer")
		testing.expect_value(
			t,
			fmt.tprint(plan.attachments[2].aux),
			`Owned_Aux_Source{source = "tiles", source_layer = "clip"}`,
		)
	}
}
