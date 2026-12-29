package mln_ffi_c

@(require) import "base:runtime" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins
@(require) import mln_wire "mln:wire" // feature: plugins

// Expression function plugin registration and evaluation
// (`HOST_OP_REGISTER_EXPRESSION`, `GUEST_OP_EXPR_EVAL`).

when FEATURE_PLUGINS {
	@(private = "file")
	MAX_OVERLOADS :: 256

	// The error lives in temp memory.
	@(private = "file", require_results)
	eval_and_write_arg :: proc(
		expr: ^mln_style.Expr,
		cx: ^mln_style.Evaluation_Context,
		w: ^mln_wire.Writer,
	) -> mln_style.Evaluation_Error {
		evaluated := mln_engine.eval_expr_arg(expr, cx, context.temp_allocator) or_return
		ref: mln_plugin_abi.Wire_Expr_Arg_Ref
		switch arg in mln_engine.evaluated_expr_arg_as_expr_arg(&evaluated) {
		case mln_plugin.Expr_Arg_Null:
			ref = mln_plugin_abi.Wire_Expr_Arg_Ref_Null{}
		case bool:
			ref = arg
		case f64:
			ref = arg
		case mln_plugin.Expr_Arg_String:
			ref = mln_plugin_abi.Wire_Expr_Arg_Ref_String(arg)
		case mln_plugin.Color:
			ref = wire_color_from_plugin(arg)
		case mln_plugin.Expr_Arg_Array_Json:
			ref = mln_plugin_abi.Wire_Expr_Arg_Ref_Array_Json(arg)
		case mln_plugin.Expr_Arg_Object_Json:
			ref = mln_plugin_abi.Wire_Expr_Arg_Ref_Object_Json(arg)
		}
		mln_plugin_abi.wire_expr_arg_ref_write(&ref, w)
		return nil
	}

	// Returns memory from `allocator`; free it with `mln_style.type_destroy`.
	@(private = "file")
	convert_type :: proc(
		ty: ^mln_plugin_abi.Expr_Type_Json,
		field: string,
		allocator := context.allocator,
	) -> (
		value: mln_style.Type,
		err: Error,
	) {
		switch t in ty {
		case mln_plugin_abi.Expr_Type_Json_Null:
			return mln_style.Type_Null{}, nil
		case mln_plugin_abi.Expr_Type_Json_Boolean:
			return mln_style.Type_Boolean{}, nil
		case mln_plugin_abi.Expr_Type_Json_Number:
			return mln_style.Type_Number{}, nil
		case mln_plugin_abi.Expr_Type_Json_String:
			return mln_style.Type_String{}, nil
		case mln_plugin_abi.Expr_Type_Json_Color:
			return mln_style.Type_Color{}, nil
		case mln_plugin_abi.Expr_Type_Json_Object:
			return mln_style.Type_Object{}, nil
		case mln_plugin_abi.Expr_Type_Json_Value:
			return mln_style.Type_Value{}, nil
		case mln_plugin_abi.Expr_Type_Json_Array:
			if _, ok := t.item.(mln_plugin_abi.Expr_Type_Json_Array); ok {
				return {}, error_invalid_argumentf("%s: nested arrays are not supported", field)
			}
			item_ty := convert_type(t.item, field, allocator) or_return
			if count := t.len.? or_else 0; count != 0 {
				return mln_style.type_array_n(item_ty, int(count), allocator), nil
			}
			return mln_style.type_array(item_ty, allocator), nil
		}
		return {}, nil
	}

	@(private = "file", require_results)
	convert_capabilities :: proc(caps: []mln_plugin_abi.Expr_Capability_Json) -> mln_style.Dependencies {
		deps: mln_style.Dependencies
		for cap_ in caps {
			switch cap_ {
			case .Camera:
				deps |= {.Camera}
			case .Host:
				deps |= {.Host}
			case .Tile:
				deps |= {.Tile}
			case .Feature:
				deps |= {.Feature}
			}
		}
		return deps
	}

	// Always behind a reference, which the style holds as
	// `&evaluator.dynamic_evaluator`. Read-only. Crosses threads.
	@(private = "file")
	Plugin_Evaluator :: struct {
		using arc:          support.Arc,
		dynamic_evaluator:  mln_style.Dynamic_Evaluator,
		registration_id:    u64,
		target:             ^Shared_Guest_Target, // Strong.
		overload_index:     u32,
		result_type:        mln_style.Type, // Owned.
		dependencies:       mln_style.Dependencies,
		contents_allocator: runtime.Allocator, // `result_type`'s
	}

	@(private = "file", rodata)
	plugin_evaluator_vtable := mln_style.Dynamic_Evaluator_VTable {
		evaluate = plugin_evaluator_evaluate,
	}

	@(private = "file")
	plugin_evaluator_destroy :: proc(self: ^Plugin_Evaluator) {
		support.arc_release(self.target)
		mln_style.type_destroy(&self.result_type, self.contents_allocator)
	}

	@(private = "file")
	plugin_evaluator_evaluate :: proc(
		de: ^mln_style.Dynamic_Evaluator,
		args: []mln_style.Expr,
		cx: ^mln_style.Evaluation_Context,
		allocator: runtime.Allocator,
	) -> (
		value: mln_style.Expression_Value,
		err: mln_style.Evaluation_Error,
	) {
		Args :: struct {
			args: []mln_style.Expr,
			cx:   ^mln_style.Evaluation_Context,
		}
		self := container_of(de, Plugin_Evaluator, "dynamic_evaluator")
		if exiting() {
			return {}, mln_style.evaluation_error_make("process is exiting")
		}
		camera: Maybe(mln_plugin_abi.Wire_Expr_Camera)
		if .Camera in self.dependencies {
			if given, ok := cx.camera.?; ok {
				camera = wire_expr_camera(given)
			}
		}
		tile: Maybe(mln_plugin_abi.Wire_Canonical_Tile_Id)
		if .Tile in self.dependencies && cx.canonical != nil {
			id := cx.canonical^
			tile = mln_plugin_abi.Wire_Canonical_Tile_Id {
				z = u32(id.z),
				x = id.x,
				y = id.y,
			}
		}
		req_buf := mln_plugin_abi.scratch_buf_take()
		defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
		args_err, encode_err := mln_plugin_abi.encode_expr_eval_req_into(
			(^[dynamic]u8)(&req_buf),
			self.overload_index,
			len(args),
			camera,
			tile,
			proc(w: ^mln_wire.Writer, given: Args) -> mln_style.Evaluation_Error {
				for &expr in given.args {
					eval_and_write_arg(&expr, given.cx, w) or_return
				}
				return nil
			},
			Args{args, cx},
		)
		if encode_err != nil {
			return {}, mln_style.evaluation_error_make(abi_error(encode_err).message)
		}
		args_err or_return
		// `allocator` may be temp memory, which the guest's callback ends: the value
		// leaves it in the process's memory. An evaluation's error leaves as the
		// invocation's, whose message is all that is kept of either.
		Decoded :: struct {
			result_type: ^mln_style.Type, // Borrowed.
			value:       mln_style.Expression_Value, // Owned.
		}
		returned := Decoded {
			result_type = &self.result_type,
		}
		invoke_err := guest_target_invoke_isolated_with(
			&self.target.guest_target,
			.Expr_Eval,
			self.registration_id,
			req_buf[:],
			nil,
			proc(reply, _: []u8, out: ^Decoded) -> Error {
				allocator := support.process_allocator()
				if len(reply) == 0 {
					out.value = mln_style.Expression_Value_Null{}
					return nil
				}
				decoded, decode_err := mln_plugin_abi.decode_wire(mln_plugin_abi.Expr_Eval_Reply, reply, allocator)
				defer mln_plugin_abi.expr_eval_reply_destroy(&decoded, allocator)
				abi_error(decode_err) or_return
				expr_val: mln_plugin.Expr_Value
				switch &outcome in decoded {
				case string:
					return error_invalid_argument(outcome)
				case mln_plugin_abi.Expr_Eval_Reply_Ok:
					switch val in outcome {
					case mln_plugin_abi.Wire_Expr_Value_Null:
						expr_val = mln_plugin.Expr_Value_Null{}
					case bool:
						expr_val = val
					case f64:
						expr_val = val
					case mln_plugin_abi.Wire_Expr_Value_String:
						expr_val = mln_plugin.Expr_Value_String(val)
					case mln_plugin_abi.Wire_Color:
						expr_val = mln_plugin.Color{val.r, val.g, val.b, val.a}
					case mln_plugin_abi.Wire_Expr_Value_Json:
						expr_val = mln_plugin.Expr_Value_Json(val)
					}
					outcome = mln_plugin_abi.Wire_Expr_Value_Null{}
				}
				eval_err: mln_style.Evaluation_Error
				out.value, eval_err = mln_engine.convert_expr_result(expr_val, out.result_type, allocator)
				if eval_err != nil {
					return error_invalid_argument(eval_err.message)
				}
				return nil
			},
			&returned,
		)
		defer mln_style.expression_value_destroy(&returned.value, support.process_allocator())
		if invoke_err != nil {
			return {}, mln_style.evaluation_error_make(invoke_err.message)
		}
		return mln_style.expression_value_clone(&returned.value, allocator), nil
	}

	@(private)
	register_expression :: proc(owner: Handle_Owner, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		Commit_Env :: struct {
			name:      string, // Owned, until the commit stages it.
			overloads: [dynamic]mln_style.Dynamic_Overload, // Owned, until the commit stages them.
			target:    ^Shared_Guest_Target, // Strong, until the commit stages it.
			allocator: runtime.Allocator, // `name`'s and `overloads`'
		}
		commit_env_destroy :: proc(self: ^Commit_Env) {
			delete(self.name, self.allocator)
			support.destroy_list(&self.overloads, mln_style.dynamic_overload_destroy, self.allocator)
			support.arc_release(self.target)
		}
		check :: proc(builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load, captures: ^Commit_Env) -> Error {
			if staged_load_has_function(staged, captures.name) {
				return error_makef(.Already_Exists, "expression function '%s' is already registered", captures.name)
			}
			return expression_register_error(
				mln_style.functions_validate_dynamic(&builder.functions, captures.name, captures.overloads[:]),
			)
		}
		stage :: proc(captures: ^Commit_Env) -> Error {
			builder, staged := registration_scope() or_return
			check(builder, staged, captures) or_return
			guest_target_accept(&captures.target.guest_target)
			staged_load_stage_expression(staged, captures.name, captures.overloads, captures.target)
			captures^ = {}
			return nil
		}

		// Also the load's, which takes the name and the overloads.
		allocator := context.allocator
		desc, abi_err := mln_plugin_abi.decode_json(mln_plugin_abi.Expr_Function_Desc_Json, req, allocator)
		defer mln_plugin_abi.expr_function_desc_json_destroy(&desc, allocator)
		abi_error(abi_err) or_return
		if desc.name == "" {
			return {}, error_invalid_argument("expression function name must not be empty")
		}
		if len(desc.overloads) == 0 || len(desc.overloads) > MAX_OVERLOADS {
			return {}, error_invalid_argumentf("expression function '%s' must declare between 1 and %d overloads", desc.name, MAX_OVERLOADS)
		}

		registration_id := next_handle()
		captures := Commit_Env {
			target    = parse_registration_target(owner, payload, registration_id, true, allocator) or_return,
			allocator = allocator,
		}
		defer if err != nil {
			commit_env_destroy(&captures)
		}

		captures.overloads = make([dynamic]mln_style.Dynamic_Overload, 0, len(desc.overloads), allocator)
		for &raw, index in desc.overloads {
			overload: mln_style.Dynamic_Overload
			defer if err != nil {
				mln_style.dynamic_overload_destroy(&overload, allocator)
			}
			overload.result = convert_type(&raw.result, "overload.result", allocator) or_return
			overload.dependencies = convert_capabilities(raw.capabilities[:])
			switch &params in raw.params {
			case [dynamic]mln_plugin_abi.Expr_Type_Json:
				overload.params = make([dynamic]mln_style.Type, 0, len(params), allocator)
				fixed, _ := &overload.params.([dynamic]mln_style.Type)
				for &item in params {
					append(fixed, convert_type(&item, "overload.params", allocator) or_return)
				}
			case mln_plugin_abi.Expr_Params_Json_Varargs:
				overload.params = mln_style.Params_Varargs {
					convert_type((^mln_plugin_abi.Expr_Type_Json)(&params), "overload.params", allocator) or_return,
				}
			}
			evaluator := support.arc_create(
				Plugin_Evaluator {
					registration_id = registration_id,
					target = support.arc_clone(captures.target),
					overload_index = u32(index),
					result_type = mln_style.type_clone(&overload.result, allocator),
					dependencies = overload.dependencies,
					contents_allocator = allocator,
				},
				plugin_evaluator_destroy,
				allocator,
			)
			evaluator.dynamic_evaluator = {
				owner  = &evaluator.arc,
				vtable = &plugin_evaluator_vtable,
			}
			overload.eval = &evaluator.dynamic_evaluator
			append(&captures.overloads, overload)
		}

		captures.name = desc.name
		desc.name = ""
		builder, staged := registration_scope() or_return
		check(builder, staged, &captures) or_return

		commit := support.task_make(captures, proc(captures: ^Commit_Env, out: ^Error) {
				out^ = stage(captures)
			}, commit_env_destroy, allocator)
		id_bytes := mln_plugin_abi.encode_u64(registration_id)
		return {reply = slice.clone_to_dynamic(id_bytes[:], allocator), on_commit = commit}, nil
	}

	@(private = "file", require_results)
	wire_expr_camera :: proc(camera: mln_style.Camera_Context) -> mln_plugin_abi.Wire_Expr_Camera {
		return {
			zoom = camera.zoom,
			bearing = camera.bearing,
			pitch = camera.pitch,
			roll = camera.roll,
			field_of_view = camera.field_of_view,
			center = {latitude = camera.center.lat, longitude = camera.center.lon},
			center_altitude = camera.center_altitude,
			viewport_width = camera.viewport_width,
			viewport_height = camera.viewport_height,
			meters_per_pixel = camera.meters_per_pixel,
			is_globe = camera.is_globe,
		}
	}

	// `map_register_error`, with a text of its own for a name that is taken.
	@(private = "file", require_results)
	expression_register_error :: proc(err: mln_style.Register_Error) -> Error {
		if name, ok := err.(mln_style.Register_Error_Duplicate); ok {
			return error_makef(.Already_Exists, "expression function '%s' is already registered", string(name))
		}
		return map_register_error(err)
	}
}
