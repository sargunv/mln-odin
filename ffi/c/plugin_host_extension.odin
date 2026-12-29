package mln_ffi_c

@(require) import "base:intrinsics" // feature: plugins
@(require) import "base:runtime" // feature: plugins
@(require) import "core:fmt" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins
@(require) import serde_json "mln:third_party/serde_json" // feature: plugins

// Style extension members, compiled camera/zoom expressions, and feature transforms.

when FEATURE_PLUGINS {
	// Compiled expressions

	// Built on the stack for one call, and must not move while a handle names it.
	@(private)
	Host_Expr_Compile_Cx :: struct {
		functions:    ^mln_style.Functions, // Borrowed: valid until the call returns.
		dependencies: mln_style.Dependencies,
	}

	// Borrowed until the enclosing synchronous `Member_Parse` call returns.
	@(private = "file")
	borrow_compile_cx :: proc(handle: u64) -> (cx: ^Host_Expr_Compile_Cx, err: Error) {
		return borrow_entry(^Host_Expr_Compile_Cx, handle, "expr_compile_cx")
	}

	@(private)
	expr_compile :: proc(
		owner: Handle_Owner,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		cx := borrow_compile_cx(handle) or_return
		compile_req := decode_req(mln_plugin_abi.Expr_Compile_Req, req) or_return
		if _, ok := support.utf8_validate(payload); !ok {
			return {}, error_invalid_argument("expression JSON must be valid UTF-8")
		}
		json_str := string(payload)
		// The table that keeps it outlives `context.allocator`, and any thread
		// may release it.
		allocator := support.process_allocator()
		compiled := mln_engine.Engine_Compiled_Expr {
			allocator = allocator,
		}
		deps: mln_style.Dependencies
		switch compile_req.kind {
		case .F32:
			prop, compile_err := mln_engine.compile_property_value(f32, json_str, cx.functions, allocator)
			plugin_error(compile_err) or_return
			compiled.variant = mln_engine.Engine_Compiled_Expr_F32{prop.property}
			deps = prop.dependencies
		case .Color:
			prop, compile_err := mln_engine.compile_property_value(mln_style.Color, json_str, cx.functions, allocator)
			plugin_error(compile_err) or_return
			compiled.variant = mln_engine.Engine_Compiled_Expr_Color{prop.property}
			deps = prop.dependencies
		case .Vec2:
			prop, compile_err := mln_engine.compile_property_value([2]f32, json_str, cx.functions, allocator)
			plugin_error(compile_err) or_return
			compiled.variant = mln_engine.Engine_Compiled_Expr_Vec2{prop.property}
			deps = prop.dependencies
		}
		cx.dependencies |= deps
		id := next_handle()
		shared := support.arc_create(
			mln_engine.Shared_Engine_Compiled_Expr{engine_compiled_expr = compiled},
			proc(self: ^mln_engine.Shared_Engine_Compiled_Expr) {
				mln_engine.engine_compiled_expr_destroy(&self.engine_compiled_expr)
			},
			allocator,
		)
		global := global_handles()
		if sync.guard(&global.mutex) {
			owned_handle_map_insert(&global.global_handle_tables.compiled_exprs, owner, id, shared)
		}
		return u64_reply(id), nil
	}

	@(private, require_results)
	compiled_expr_release :: proc(owner: Handle_Owner, handle: u64) -> Host_Reply {
		return release_global_handle(
			owner,
			handle,
			proc(t: ^Global_Handle_Tables) -> ^Owned_Handle_Map(^mln_engine.Shared_Engine_Compiled_Expr) {
				return &t.compiled_exprs
			},
		)
	}

	@(private)
	evaluate_cx_eval_expr :: proc(owner: Handle_Owner, handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		parameters := borrow_evaluate_cx(handle) or_return
		eval_req := decode_req(mln_plugin_abi.Eval_Compiled_Expr_Req, req) or_return
		expr: ^mln_engine.Shared_Engine_Compiled_Expr // Strong. nil: an unknown handle, which gives the fallback.
		global := global_handles()
		if sync.guard(&global.mutex) {
			compiled_exprs := &global.global_handle_tables.compiled_exprs
			if found := owned_handle_map_get(compiled_exprs, owner, eval_req.expr_handle); found != nil {
				expr = support.arc_clone(found^)
			}
		}
		defer support.arc_release(expr)
		result := eval_req.fallback
		if expr != nil {
			switch &compiled in expr.engine_compiled_expr.variant {
			case mln_engine.Engine_Compiled_Expr_F32:
				if fb, ok := eval_req.fallback.(f32); ok {
					result = mln_engine.eval_property_value(&compiled.property, parameters, fb)
				}
			case mln_engine.Engine_Compiled_Expr_Color:
				if fb, ok := eval_req.fallback.(mln_plugin_abi.Wire_Color); ok {
					fallback_color := to_color(fb) or_return
					result = from_color(mln_engine.eval_property_value(&compiled.property, parameters, fallback_color))
				}
			case mln_engine.Engine_Compiled_Expr_Vec2:
				if fb, ok := eval_req.fallback.(mln_plugin_abi.Wire_Vec2); ok {
					result = wire_vec2_from_plugin(
						mln_engine.eval_property_value(&compiled.property, parameters, [2]f32{fb.x, fb.y}),
					)
				}
			}
		}
		return host_reply_wire(&result)
	}

	// Style extension members

	// Behind an `^support.Arc_Erased`. Crosses threads.
	@(private)
	Host_Member_Value :: struct {
		registration_id: u64,
		value_handle:    u64, // 0: none
		target:          ^Shared_Guest_Target, // Strong.
	}

	// Has the guest destroy its value, unless the process is exiting, then lets
	// go of the target.
	@(private)
	host_member_value_destroy :: proc(self: ^Host_Member_Value) {
		value_handle := self.value_handle
		self.value_handle = 0
		target := self.target
		self.target = nil
		defer support.arc_release(target)
		if exiting() || value_handle == 0 {
			return
		}
		install_logger()
		reply, _ := guest_target_invoke_isolated(&target.guest_target, .Member_Destroy_Value, value_handle, nil, nil)
		guest_reply_destroy(&reply)
	}

	// Always behind a reference, which the registry holds as
	// `&member.erased_member`. Read-only. Crosses threads.
	@(private = "file")
	Plugin_Style_Member :: struct {
		using arc:       support.Arc,
		erased_member:   mln_style.Erased_Member,
		registration_id: u64,
		name:            string, // Owned: from the block's allocator.
		place:           mln_style.Place,
		target:          ^Shared_Guest_Target, // Strong.
	}

	@(private = "file", rodata)
	plugin_style_member_vtable := mln_style.Erased_Member_VTable {
		name                    = plugin_style_member_name,
		place                   = plugin_style_member_place,
		parse                   = plugin_style_member_parse,
		parse_with_dependencies = plugin_style_member_parse_with_dependencies,
	}

	@(private = "file")
	plugin_style_member_destroy :: proc(self: ^Plugin_Style_Member) {
		delete(self.name, self.arc.allocator)
		support.arc_release(self.target)
	}

	@(private = "file")
	plugin_style_member_name :: proc(m: ^mln_style.Erased_Member) -> string {
		return container_of(m, Plugin_Style_Member, "erased_member").name
	}

	@(private = "file")
	plugin_style_member_place :: proc(m: ^mln_style.Erased_Member) -> mln_style.Place {
		return container_of(m, Plugin_Style_Member, "erased_member").place
	}

	@(private = "file")
	plugin_style_member_parse :: proc(
		m: ^mln_style.Erased_Member,
		value: ^mln_style.Convertible,
		functions: ^mln_style.Functions,
	) -> (
		parsed: ^support.Arc_Erased,
		err: Maybe(mln_style.Convertible_Error),
	) {
		parsed, _, err = plugin_style_member_parse_with_dependencies(m, value, functions)
		return parsed, err
	}

	@(private = "file")
	plugin_style_member_parse_with_dependencies :: proc(
		m: ^mln_style.Erased_Member,
		value: ^mln_style.Convertible,
		functions: ^mln_style.Functions,
	) -> (
		parsed: ^support.Arc_Erased,
		dependencies: mln_style.Dependencies,
		err: Maybe(mln_style.Convertible_Error),
	) {
		self := container_of(m, Plugin_Style_Member, "erased_member")
		owned := mln_style.convertible_clone_value(value, context.temp_allocator)
		json_ := serde_json.to_string(mln_style.value_to_json(&owned, context.temp_allocator), context.temp_allocator)
		cx := Host_Expr_Compile_Cx {
			functions = functions,
		}
		reply: Guest_Reply
		defer guest_reply_destroy(&reply)
		invoke_err: Error
		{
			scope := call_scope_enter()
			defer call_scope_destroy(&scope)
			compile_cx := call_scope_register(&scope, &cx)
			req := mln_plugin_abi.member_parse_req_pod_to_bytes({compile_cx = compile_cx})
			reply, invoke_err = guest_target_invoke_scoped(
				&self.target.guest_target,
				&scope,
				.Member_Parse,
				self.registration_id,
				req[:],
				transmute([]u8)json_,
			)
		}
		if invoke_err != nil {
			return nil, {}, mln_style.convertible_error_make(invoke_err.message, context.temp_allocator)
		}
		value_handle, decode_err := mln_plugin_abi.decode_u64(reply.reply[:])
		if decode_err != nil {
			message := fmt.tprintf("invalid member handle: %s", abi_error(decode_err).message)
			return nil, {}, mln_style.convertible_error_make(message, context.temp_allocator)
		}
		boxed := support.erased_make(
			Host_Member_Value {
				registration_id = self.registration_id,
				value_handle = value_handle,
				target = support.arc_clone(self.target),
			},
			host_member_value_destroy,
		)
		return support.arc_erased_create(boxed), cx.dependencies, nil
	}

	@(private)
	register_member :: proc(owner: Handle_Owner, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		Commit_Env :: struct {
			registration_id: u64,
			name:            string, // Owned, until the commit stages it.
			place:           mln_style.Place,
			target:          ^Shared_Guest_Target, // Strong, until the commit stages it.
			allocator:       runtime.Allocator, // `name`'s, and the member's
		}
		commit_env_destroy :: proc(self: ^Commit_Env) {
			delete(self.name, self.allocator)
			support.arc_release(self.target)
		}
		check :: proc(builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load, captures: ^Commit_Env) -> Error {
			place, name := captures.place, captures.name
			if mln_engine.registry_builder_has_member(builder, place, name) ||
			   staged_load_has_member(staged, place, name) {
				place_str := "layer" if place == .Layer else "root"
				return error_makef(.Already_Exists, "%s member %s is already registered", place_str, name)
			}
			return nil
		}
		stage :: proc(captures: ^Commit_Env) -> Error {
			builder, staged := registration_scope() or_return
			check(builder, staged, captures) or_return
			member := support.arc_create(
				Plugin_Style_Member {
					registration_id = captures.registration_id,
					name = captures.name,
					place = captures.place,
					target = support.arc_clone(captures.target),
				},
				plugin_style_member_destroy,
				captures.allocator,
			)
			member.erased_member = {
				owner  = &member.arc,
				vtable = &plugin_style_member_vtable,
			}
			guest_target_accept(&captures.target.guest_target)
			staged_load_stage_member(staged, &member.erased_member, captures.target)
			captures^ = {}
			return nil
		}

		allocator := context.allocator
		desc, abi_err := mln_plugin_abi.decode_json(mln_plugin_abi.Member_Desc_Json, req, allocator)
		defer mln_plugin_abi.member_desc_json_destroy(&desc, allocator)
		abi_error(abi_err) or_return
		if !mln_style.is_extension_member(desc.name) {
			return {}, error_invalid_argumentf("extension member name '%s' must have the form `<namespace>:<name>`", desc.name)
		}
		registration_id := next_handle()
		captures := Commit_Env {
			registration_id = registration_id,
			place           = .Layer if desc.place == .Layer else .Root,
			target          = parse_registration_target(owner, payload, registration_id, true, allocator) or_return,
			allocator       = allocator,
		}
		captures.name = desc.name
		desc.name = ""
		defer if err != nil {
			commit_env_destroy(&captures)
		}
		builder, staged := registration_scope() or_return
		check(builder, staged, &captures) or_return

		commit := support.task_make(captures, proc(captures: ^Commit_Env, out: ^Error) {
				out^ = stage(captures)
			}, commit_env_destroy, allocator)
		id_bytes := mln_plugin_abi.encode_u64(registration_id)
		return {reply = slice.clone_to_dynamic(id_bytes[:], allocator), on_commit = commit}, nil
	}

	// The reply that names the guest's value of the member `name` of `members`, if
	// there is one. nil `members` have none.
	@(private = "file")
	member_value_reply :: proc(members: ^mln_style.Members, name: string) -> (reply: Host_Reply, err: Error) {
		value: mln_plugin_abi.Optional_Member_Value_Reply
		if members != nil {
			if v := mln_style.members_get_by_name(members, Host_Member_Value, name); v != nil {
				value.value = mln_plugin_abi.Member_Value_Ref {
					registration_id = v.registration_id,
					value_handle    = v.value_handle,
				}
			}
		}
		return host_reply_wire(&value)
	}

	@(private)
	evaluated_layer_member :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		layer := borrow_evaluated_layer(handle) or_return
		name_req := decode_req(mln_plugin_abi.Name_Req, req) or_return
		return member_value_reply(&layer.style.base.members, name_req.name)
	}

	// Borrowed until the enclosing synchronous feature transform planning call
	// returns.
	@(private = "file")
	borrow_style_view :: proc(handle: u64) -> (style: ^mln_style.Style, err: Error) {
		return borrow_entry(^mln_style.Style, handle, "style_view")
	}

	@(private)
	style_view_layers :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		style := borrow_style_view(handle) or_return
		ids := make([dynamic]string, context.temp_allocator)
		layers := mln_style.style_layers(style)
		for layer in mln_style.style_layers_next(&layers) {
			append(&ids, mln_style.layer_id(layer))
		}
		return host_reply_wire(&ids)
	}

	@(private)
	style_view_layer_infos :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		style := borrow_style_view(handle) or_return
		// The strings are lent: only the wire bytes copy them.
		infos := make([dynamic]mln_plugin_abi.Style_View_Layer_Info, context.temp_allocator)
		layers := mln_style.style_layers(style)
		for layer in mln_style.style_layers_next(&layers) {
			layer_style := layer.style
			base := mln_style.erased_layer_style_base(layer_style)
			info := mln_plugin_abi.Style_View_Layer_Info {
				id         = mln_style.layer_id(layer),
				layer_type = mln_style.erased_layer_style_type_name(layer_style),
				visible    = base.visibility != .None,
				min_zoom   = f32(base.min_zoom),
				max_zoom   = f32(base.max_zoom),
			}
			if base.source != "" {
				info.source = base.source
			}
			if base.source_layer != "" {
				info.source_layer = base.source_layer
			}
			append(&infos, info)
		}
		return host_reply_wire(&infos)
	}

	@(private)
	style_view_root_member :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		style := borrow_style_view(handle) or_return
		name_req := decode_req(mln_plugin_abi.Name_Req, req) or_return
		return member_value_reply(style.members, name_req.name)
	}

	@(private)
	style_view_layer_member :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		style := borrow_style_view(handle) or_return
		member_req := decode_req(mln_plugin_abi.Style_View_Layer_Member_Req, req) or_return
		members: ^mln_style.Members
		layers := mln_style.style_layers(style)
		index := 0
		for layer in mln_style.style_layers_next(&layers) {
			if index == int(member_req.layer_index) {
				members = mln_style.layer_members(layer)
				break
			}
			index += 1
		}
		return member_value_reply(members, member_req.name)
	}

	// Feature transforms

	// Always behind a reference, which the registry holds as
	// `&transform.feature_transformer`. Read-only. Crosses threads.
	@(private = "file")
	Plugin_Feature_Transform :: struct {
		using arc:           support.Arc,
		feature_transformer: mln_engine.Feature_Transformer,
		registration_id:     u64,
		name:                string, // Owned: from the block's allocator.
		target:              ^Shared_Guest_Target, // Strong.
	}

	@(private = "file", rodata)
	plugin_feature_transform_vtable := mln_engine.Feature_Transformer_VTable {
		name      = plugin_feature_transform_name,
		plan      = plugin_feature_transform_plan,
		transform = plugin_feature_transform_transform,
	}

	@(private = "file")
	plugin_feature_transform_destroy :: proc(self: ^Plugin_Feature_Transform) {
		delete(self.name, self.arc.allocator)
		support.arc_release(self.target)
	}

	@(private = "file")
	plugin_feature_transform_name :: proc(self: ^mln_engine.Feature_Transformer) -> string {
		return container_of(self, Plugin_Feature_Transform, "feature_transformer").name
	}

	@(private = "file")
	plugin_feature_transform_plan :: proc(
		self: ^mln_engine.Feature_Transformer,
		style: ^mln_style.Style,
		plan: ^mln_engine.Transform_Planner,
	) {
		self := container_of(self, Plugin_Feature_Transform, "feature_transformer")
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		style_view := call_scope_register(&scope, style)
		plan_handle := call_scope_register(&scope, plan)
		req := mln_plugin_abi.feature_transform_plan_req_pod_to_bytes({style_view = style_view, plan = plan_handle})
		reply, _ := guest_target_invoke_scoped(
			&self.target.guest_target,
			&scope,
			.Feature_Transform_Plan,
			self.registration_id,
			req[:],
			nil,
		)
		guest_reply_destroy(&reply)
	}

	@(private = "file")
	plugin_feature_transform_transform :: proc(
		self: ^mln_engine.Feature_Transformer,
		cx: ^mln_engine.Transform_Context,
		out: ^mln_engine.Transform_Edits,
	) -> mln_style.Error {
		self := container_of(self, Plugin_Feature_Transform, "feature_transformer")
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		cx_handle := call_scope_register(&scope, cx)
		builder_handle := call_scope_register(&scope, out)
		req := mln_plugin_abi.feature_transform_run_req_pod_to_bytes({cx = cx_handle, builder = builder_handle})
		reply, err := guest_target_invoke_scoped(
			&self.target.guest_target,
			&scope,
			.Feature_Transform_Run,
			self.registration_id,
			req[:],
			nil,
		)
		guest_reply_destroy(&reply)
		if err != nil {
			return mln_style.error_failed(err.message)
		}
		return nil
	}

	@(private)
	register_feature_transform :: proc(
		owner: Handle_Owner,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		Commit_Env :: struct {
			registration_id: u64,
			name:            string, // Owned, until the commit stages it.
			target:          ^Shared_Guest_Target, // Strong, until the commit stages it.
			allocator:       runtime.Allocator, // `name`'s, and the transform's
		}
		commit_env_destroy :: proc(self: ^Commit_Env) {
			delete(self.name, self.allocator)
			support.arc_release(self.target)
		}
		check :: proc(builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load, captures: ^Commit_Env) -> Error {
			name := captures.name
			if mln_engine.registry_builder_has_feature_transform(builder, name) ||
			   staged_load_has_feature_transform(staged, name) {
				return error_makef(.Already_Exists, "feature transform '%s' is already registered", name)
			}
			return nil
		}
		stage :: proc(captures: ^Commit_Env) -> Error {
			builder, staged := registration_scope() or_return
			check(builder, staged, captures) or_return
			transform := support.arc_create(
				Plugin_Feature_Transform {
					registration_id = captures.registration_id,
					name = captures.name,
					target = support.arc_clone(captures.target),
				},
				plugin_feature_transform_destroy,
				captures.allocator,
			)
			transform.feature_transformer = {
				owner  = &transform.arc,
				vtable = &plugin_feature_transform_vtable,
			}
			guest_target_accept(&captures.target.guest_target)
			staged_load_stage_feature_transform(staged, &transform.feature_transformer, captures.target)
			captures^ = {}
			return nil
		}

		allocator := context.allocator
		desc, abi_err := mln_plugin_abi.decode_json(mln_plugin_abi.Feature_Transform_Desc_Json, req, allocator)
		defer mln_plugin_abi.feature_transform_desc_json_destroy(&desc, allocator)
		abi_error(abi_err) or_return
		if desc.name == "" {
			return {}, error_invalid_argument("feature transform name must not be empty")
		}
		registration_id := next_handle()
		captures := Commit_Env {
			registration_id = registration_id,
			target          = parse_registration_target(owner, payload, registration_id, true, allocator) or_return,
			allocator       = allocator,
		}
		captures.name = desc.name
		desc.name = ""
		defer if err != nil {
			commit_env_destroy(&captures)
		}
		builder, staged := registration_scope() or_return
		check(builder, staged, &captures) or_return

		commit := support.task_make(captures, proc(captures: ^Commit_Env, out: ^Error) {
				out^ = stage(captures)
			}, commit_env_destroy, allocator)
		id_bytes := mln_plugin_abi.encode_u64(registration_id)
		return {reply = slice.clone_to_dynamic(id_bytes[:], allocator), on_commit = commit}, nil
	}

	// Borrowed until the enclosing synchronous callback returns, as the two below.
	@(private = "file")
	borrow_transform_planner :: proc(handle: u64) -> (planner: ^mln_engine.Transform_Planner, err: Error) {
		return borrow_entry(^mln_engine.Transform_Planner, handle, "transform_plan")
	}

	@(private = "file")
	borrow_transform_cx :: proc(handle: u64) -> (cx: ^mln_engine.Transform_Context, err: Error) {
		return borrow_entry(^mln_engine.Transform_Context, handle, "transform_cx")
	}

	@(private = "file")
	borrow_transform_edits :: proc(handle: u64) -> (edits: ^mln_engine.Transform_Edits, err: Error) {
		return borrow_entry(^mln_engine.Transform_Edits, handle, "transform_builder")
	}

	@(private)
	transform_plan_attach :: proc(handle: u64, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		plan := borrow_transform_planner(handle) or_return
		attach_req := decode_req(mln_plugin_abi.Transform_Plan_Attach_Req, req) or_return
		aux_ref: mln_engine.Aux_Ref
		switch aux in attach_req.aux {
		case mln_plugin_abi.Wire_Transform_Aux_None:
			aux_ref = mln_engine.Aux_Ref_None{}
		case string:
			aux_ref = aux
		case mln_plugin_abi.Wire_Transform_Aux_Source:
			aux_ref = mln_engine.Aux_Ref_Source {
				source       = aux.source,
				source_layer = aux.source_layer,
			}
		}
		empty_aux: mln_engine.Empty_Aux_Behavior = .Run if attach_req.empty_aux == .Run else .Pass_Through
		mln_engine.transform_planner_attach(plan, attach_req.target_layer, aux_ref, payload, empty_aux)
		return {}, nil
	}

	@(private = "file", require_results)
	from_wire_feature_type :: proc(ft: mln_plugin_abi.Wire_Feature_Type) -> mln_style.Feature_Type {
		switch ft {
		case .Unknown:
			return .Unknown
		case .Point:
			return .Point
		case .Line_String:
			return .Line_String
		case .Polygon:
			return .Polygon
		}
		return {}
	}

	// `count`, or `max(u32)` when it is more.
	@(private = "file", require_results)
	u32_or_max :: proc(count: int) -> u32 {
		return support.try_int_cast(u32, count) or_else max(u32)
	}

	@(private)
	transform_cx_info :: proc(handle: u64) -> (reply: Host_Reply, err: Error) {
		cx := borrow_transform_cx(handle) or_return
		value := mln_plugin_abi.Transform_Cx_Info_Reply {
			tile_id           = from_overscaled_tile_id(cx.tile_id),
			zoom              = mln_engine.transform_context_zoom(cx),
			feature_count     = u32_or_max(mln_engine.transform_context_feature_count(cx)),
			aux_feature_count = u32_or_max(mln_engine.transform_context_aux_feature_count(cx)),
		}
		return host_reply_wire_with_payload(&value, slice.clone_to_dynamic(cx.config))
	}

	@(private = "file")
	transform_feature_reply :: proc(meta: mln_engine.Transform_Feature_Meta) -> (reply: Host_Reply, err: Error) {
		value := mln_plugin_abi.Wire_Transform_Feature_Info {
			feature_index = u32_or_max(meta.feature_index),
			feature_type  = wire_feature_type_from_plugin(mln_engine.from_feature_type(meta.feature_type)),
			ring_count    = u32_or_max(meta.ring_count),
			bounds        = meta.bounds,
		}
		if id, ok := mln_engine.from_identifier(meta.id, context.temp_allocator).?; ok {
			value.id = wire_feature_id_from_plugin(id)
		}
		return host_reply_wire(&value)
	}

	@(private)
	transform_cx_load_feature :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_transform_cx(handle) or_return
		index := decode_req(mln_plugin_abi.U32_Req, req) or_return
		meta, load_err := mln_engine.transform_context_load_feature(cx, int(index.value), context.temp_allocator)
		if load_err != nil {
			return {}, error_invalid_argument(load_err.message)
		}
		return transform_feature_reply(meta)
	}

	@(private)
	transform_cx_feature_ring :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_transform_cx(handle) or_return
		index := decode_req(mln_plugin_abi.U32_Req, req) or_return
		ring, ok := mln_engine.transform_context_feature_ring(cx, int(index.value))
		if !ok {
			return {}, error_makef(.Not_Found, "feature ring %d out of range", index.value)
		}
		return {payload = mln_plugin_abi.encode_i16_pairs(ring)}, nil
	}

	@(private)
	transform_cx_load_aux_feature :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_transform_cx(handle) or_return
		index := decode_req(mln_plugin_abi.U32_Req, req) or_return
		meta, load_err := mln_engine.transform_context_load_aux_feature(cx, int(index.value), context.temp_allocator)
		if load_err != nil {
			return {}, error_invalid_argument(load_err.message)
		}
		return transform_feature_reply(meta)
	}

	@(private)
	transform_cx_aux_feature_ring :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		cx := borrow_transform_cx(handle) or_return
		index := decode_req(mln_plugin_abi.U32_Req, req) or_return
		ring, ok := mln_engine.transform_context_aux_feature_ring(cx, int(index.value))
		if !ok {
			return {}, error_makef(.Not_Found, "aux feature ring %d out of range", index.value)
		}
		return {payload = mln_plugin_abi.encode_i16_pairs(ring)}, nil
	}

	@(private)
	transform_builder_drop_feature :: proc(handle: u64, req: []u8) -> (reply: Host_Reply, err: Error) {
		out := borrow_transform_edits(handle) or_return
		index := decode_req(mln_plugin_abi.U32_Req, req) or_return
		if drop_err := mln_engine.transform_edits_drop_feature(out, int(index.value)); drop_err != nil {
			return {}, error_invalid_argument(drop_err.message)
		}
		return {}, nil
	}

	@(private)
	transform_builder_replace_geometry :: proc(
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		out := borrow_transform_edits(handle) or_return
		replace_req := decode_req(mln_plugin_abi.Transform_Builder_Replace_Geometry_Req, req) or_return
		pairs, pairs_err := mln_plugin_abi.decode_i16_pairs(payload, context.temp_allocator)
		abi_error(pairs_err) or_return
		rings := make([dynamic]mln_style.Geometry_Coordinates, 0, len(replace_req.ring_lengths))
		defer {
			for ring in rings {
				delete(ring)
			}
			delete(rings)
		}
		offset := 0
		for ring_length in replace_req.ring_lengths {
			len_ := int(ring_length)
			end, overflow := intrinsics.overflow_add(offset, len_)
			if overflow {
				return {}, error_invalid_argument("ring point count overflow")
			}
			if end > len(pairs) {
				return {}, error_invalid_argument("replace_geometry payload shorter than ring_lengths")
			}
			ring := make(mln_style.Geometry_Coordinates, 0, len_)
			append(&ring, ..pairs[offset:end])
			append(&rings, ring)
			offset = end
		}
		if offset != len(pairs) {
			return {}, error_invalid_argument("replace_geometry payload has trailing points")
		}
		geometry := mln_style.Tile_Feature_Geometry_Collection {
			rings = rings,
		}
		rings = nil
		replace_err := mln_engine.transform_edits_replace_geometry(
			out,
			int(replace_req.feature_index),
			from_wire_feature_type(replace_req.feature_type),
			geometry,
		)
		if replace_err != nil {
			return {}, error_invalid_argument(replace_err.message)
		}
		return {}, nil
	}
}
