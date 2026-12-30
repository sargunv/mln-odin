package mln_ffi_c

@(require) import "base:intrinsics" // feature: plugins
@(require) import "base:runtime" // feature: plugins
@(require) import "core:math" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import "core:time" // feature: plugins
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins

// Layer type validation, registration, and `mln_engine.Dynamic_Layer_Handler` /
// `mln_engine.Dynamic_Layer_Instance` RPC bridge over `mln_plugin_abi`.

when FEATURE_PLUGINS {
	// What a guest made for one tile, which the engine keeps in a
	// `support.Erased` box and hands back for reuse.
	@(private)
	Plugin_Tile_State :: struct {
		handle: u64, // 0: none
		target: ^Shared_Guest_Target, // Strong.
	}

	// Has the guest destroy its resources, unless the process is exiting, then
	// lets go of the target.
	@(private)
	plugin_tile_state_destroy :: proc(self: ^Plugin_Tile_State) {
		handle := self.handle
		self.handle = 0
		target := self.target
		self.target = nil
		defer support.arc_release(target)
		if handle == 0 || exiting() {
			return
		}
		install_logger()
		reply, _ := guest_target_invoke_isolated(&target.guest_target, .Layer_Destroy_Tile_Resources, handle, nil, nil)
		guest_reply_destroy(&reply)
	}

	// Dynamic layer handler / dynamic layer instance bridge

	// Always behind a reference, which the layer type holds as
	// `&handler.dynamic_layer_handler`. Read-only. Crosses threads.
	@(private = "file")
	Plugin_Layer_Handler :: struct {
		using arc:             support.Arc,
		dynamic_layer_handler: mln_engine.Dynamic_Layer_Handler,
		name:                  ^support.Shared_String, // Strong.
		registration_id:       u64,
		target:                support.Weak(Shared_Guest_Target), // Weak.
	}

	@(private = "file", rodata)
	plugin_layer_handler_vtable := mln_engine.Dynamic_Layer_Handler_VTable {
		create_instance = plugin_layer_handler_create_instance,
		tile_fade       = plugin_layer_handler_tile_fade,
		decode_resource = plugin_layer_handler_decode_resource,
		build_bucket    = plugin_layer_handler_build_bucket,
		query_radius    = plugin_layer_handler_query_radius,
	}

	@(private = "file")
	plugin_layer_handler_destroy :: proc(self: ^Plugin_Layer_Handler) {
		support.arc_release(self.name)
		support.weak_release(&self.target)
	}

	// The registration, and a new strong reference to its target; `ok` is false when
	// the target is gone.
	@(private = "file")
	plugin_layer_handler_snapshot_binding :: proc(
		self: ^Plugin_Layer_Handler,
	) -> (
		registration_id: u64,
		target: ^Shared_Guest_Target,
		ok: bool,
	) {
		target = support.weak_upgrade(self.target)
		if target == nil {
			return 0, nil, false
		}
		return self.registration_id, target, true
	}

	// In a box that its vtable's `destroy` frees.
	@(private = "file")
	Plugin_Layer_Instance :: struct {
		dynamic_layer_instance:  mln_engine.Dynamic_Layer_Instance,
		name:                    ^support.Shared_String, // Strong.
		instance_handle:         u64,
		target:                  ^Shared_Guest_Target, // Strong.
		warned_unsupported_lend: bool,
		allocator:               runtime.Allocator, // the box's
	}

	@(private = "file", rodata)
	plugin_layer_instance_vtable := mln_engine.Dynamic_Layer_Instance_VTable {
		evaluate  = plugin_layer_instance_evaluate,
		update    = plugin_layer_instance_update,
		tile      = plugin_layer_instance_tile,
		prepare   = plugin_layer_instance_prepare,
		lend      = plugin_layer_instance_lend,
		hit       = plugin_layer_instance_hit,
		hit_frame = plugin_layer_instance_hit_frame,
		destroy   = plugin_layer_instance_destroy,
	}

	// Has the guest destroy its instance, unless the process is exiting, then
	// lets go of the name and the target, and frees the box.
	@(private = "file")
	plugin_layer_instance_destroy :: proc(instance: ^mln_engine.Dynamic_Layer_Instance) {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		if !exiting() {
			install_logger()
			reply, _ := guest_target_invoke_isolated(
				&self.target.guest_target,
				.Layer_Destroy_Instance,
				self.instance_handle,
				nil,
				nil,
			)
			guest_reply_destroy(&reply)
		}
		support.arc_release(self.name)
		support.arc_release(self.target)
		free(self, self.allocator)
	}

	// Fallback instance returned if a plugin's `Layer_Create_Instance` fails. In a
	// box that its vtable's `destroy` frees.
	@(private = "file")
	Disabled_Layer_Instance :: struct {
		dynamic_layer_instance: mln_engine.Dynamic_Layer_Instance,
		allocator:              runtime.Allocator, // the box's
	}

	@(private = "file", rodata)
	disabled_layer_instance_vtable := mln_engine.Dynamic_Layer_Instance_VTable {
		evaluate = disabled_layer_instance_evaluate,
		destroy  = disabled_layer_instance_destroy,
	}

	// Frees the box.
	@(private = "file")
	disabled_layer_instance_destroy :: proc(instance: ^mln_engine.Dynamic_Layer_Instance) {
		self := container_of(instance, Disabled_Layer_Instance, "dynamic_layer_instance")
		free(self, self.allocator)
	}

	@(private = "file")
	disabled_layer_instance_evaluate :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		cx: ^mln_engine.Dynamic_Evaluate_Cx,
	) -> mln_engine.Evaluation {
		return mln_engine.EVALUATION_NONE
	}

	@(private = "file")
	plugin_layer_handler_create_instance :: proc(
		handler: ^mln_engine.Dynamic_Layer_Handler,
		values: ^mln_engine.Dynamic_Layer_Values,
		allocator: runtime.Allocator,
	) -> ^mln_engine.Dynamic_Layer_Instance {
		disabled :: proc(allocator: runtime.Allocator) -> ^mln_engine.Dynamic_Layer_Instance {
			instance := new_clone(
				Disabled_Layer_Instance {
					dynamic_layer_instance = {vtable = &disabled_layer_instance_vtable},
					allocator = allocator,
				},
				allocator,
			)
			return &instance.dynamic_layer_instance
		}

		self := container_of(handler, Plugin_Layer_Handler, "dynamic_layer_handler")
		registration_id, target, bound := plugin_layer_handler_snapshot_binding(self)
		if !bound {
			return disabled(allocator)
		}
		reply: Guest_Reply
		defer guest_reply_destroy(&reply)
		err: Error
		{
			scope := call_scope_enter()
			defer call_scope_destroy(&scope)
			evaluated := call_scope_register(&scope, values.evaluated)
			req := mln_plugin_abi.layer_create_instance_req_pod_to_bytes({evaluated = evaluated})
			reply, err = guest_target_invoke_scoped(
				&target.guest_target,
				&scope,
				.Layer_Create_Instance,
				registration_id,
				req[:],
				nil,
			)
		}
		if err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_GENERAL,
				"plugin layer create_instance failed; disabling layer instance",
				{"layer_type", support.shared_string_text(self.name)},
				{"status", i64(error_status(err))},
				{"error", support.Str(err.message)},
			)
			support.arc_release(target)
			return disabled(allocator)
		}
		instance_handle: u64
		if len(reply.reply) != 0 {
			decoded, decode_err := mln_plugin_abi.decode_u64(reply.reply[:])
			if decode_err != nil {
				support.log_event(
					.Error,
					LOG_TARGET_GENERAL,
					"plugin layer create_instance returned invalid handle; disabling layer instance",
					{"layer_type", support.shared_string_text(self.name)},
					{"error", abi_error(decode_err).message},
				)
				support.arc_release(target)
				return disabled(allocator)
			}
			instance_handle = decoded
		}
		instance := new_clone(
			Plugin_Layer_Instance {
				dynamic_layer_instance = {vtable = &plugin_layer_instance_vtable},
				name = support.arc_clone(self.name),
				instance_handle = instance_handle,
				target = target,
				allocator = allocator,
			},
			allocator,
		)
		return &instance.dynamic_layer_instance
	}

	@(private = "file")
	plugin_layer_handler_tile_fade :: proc(
		handler: ^mln_engine.Dynamic_Layer_Handler,
		layer: ^mln_engine.Dynamic_Evaluated_Layer,
	) -> time.Duration {
		self := container_of(handler, Plugin_Layer_Handler, "dynamic_layer_handler")
		registration_id, target, bound := plugin_layer_handler_snapshot_binding(self)
		if !bound {
			return 0
		}
		defer support.arc_release(target)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		evaluated := call_scope_register(&scope, layer)
		req := mln_plugin_abi.encode_u64(evaluated)
		reply, err := guest_target_invoke_scoped(
			&target.guest_target,
			&scope,
			.Layer_Tile_Fade_Ns,
			registration_id,
			req[:],
			nil,
		)
		defer guest_reply_destroy(&reply)
		if err != nil {
			return 0
		}
		// 0 for a reply that isn't a number, as for none.
		ns, _ := mln_plugin_abi.decode_u64(reply.reply[:])
		// A `Duration` holds 292 years: a longer fade is cut to that.
		return time.Duration(min(ns, u64(max(i64))))
	}

	@(private = "file")
	plugin_layer_handler_build_bucket :: proc(
		handler: ^mln_engine.Dynamic_Layer_Handler,
		cx: ^mln_engine.Dynamic_Build_Cx,
	) -> (
		bucket: mln_engine.Dynamic_Bucket,
		ok: bool,
		err: mln_style.Error,
	) {
		self := container_of(handler, Plugin_Layer_Handler, "dynamic_layer_handler")
		registration_id, target, bound := plugin_layer_handler_snapshot_binding(self)
		if !bound {
			return {}, false, mln_style.error_failedf("plugin layer '%s' owner has been released", support.shared_string_text(self.name))
		}
		defer support.arc_release(target)
		source_layer := mln_engine.dynamic_build_cx_source_layer(cx) or_return
		defer mln_engine.tile_layer_destroy(&source_layer)
		bucket = mln_engine.dynamic_bucket_default()
		defer if !ok {
			mln_engine.dynamic_bucket_destroy(&bucket)
		}
		outcome: Error
		{
			host_cx := mln_engine.engine_tile_build_cx_make(cx, &source_layer)
			defer mln_engine.engine_tile_build_cx_destroy(&host_cx)
			{
				scope := call_scope_enter()
				defer call_scope_destroy(&scope)
				build_cx := call_scope_register(&scope, &host_cx)
				geometry_builder := call_scope_register(&scope, Borrowed_Entry_Tile_Geometry_Builder(&bucket))
				req := mln_plugin_abi.layer_build_tile_geometry_req_pod_to_bytes(
					{build_cx = build_cx, geometry_builder = geometry_builder},
				)
				outcome = guest_target_invoke_scoped_ignoring_reply(
					&target.guest_target,
					&scope,
					.Layer_Build_Tile_Geometry,
					registration_id,
					req[:],
					nil,
				)
			}
			delete(bucket.draw_resources)
			bucket.draw_resources = mln_engine.engine_tile_build_cx_take_draw_resources(&host_cx)
		}
		if outcome != nil {
			if error_status(outcome) == .UNSUPPORTED {
				return bucket, false, nil
			}
			return bucket, false, mln_style.error_failedf(
				"plugin layer '%s' build_tile_geometry failed: %s",
				support.shared_string_text(self.name),
				outcome.message,
			)
		}
		if mln_engine.dynamic_bucket_is_empty(&bucket) {
			return bucket, false, nil
		}
		mln_engine.layer_binders_destroy(&bucket.binders)
		bucket.binders = mln_engine.dynamic_build_cx_take_binders(cx)
		return bucket, true, nil
	}

	@(private = "file")
	plugin_layer_handler_decode_resource :: proc(
		handler: ^mln_engine.Dynamic_Layer_Handler,
		kind: u32,
		url: string,
		bytes_: []u8,
		out: ^mln_engine.Resource_Decode_Builder,
	) -> mln_style.Error {
		self := container_of(handler, Plugin_Layer_Handler, "dynamic_layer_handler")
		registration_id, target, bound := plugin_layer_handler_snapshot_binding(self)
		if !bound {
			return mln_style.error_failedf(
				"plugin layer '%s' owner has been released",
				support.shared_string_text(self.name),
			)
		}
		defer support.arc_release(target)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		builder_handle := call_scope_register(&scope, out)
		// The URL is lent: only the wire bytes copy it.
		req := mln_plugin_abi.Decode_Resource_Req {
			kind           = kind,
			url            = url,
			builder_handle = builder_handle,
		}
		req_bytes, encode_err := mln_plugin_abi.encode_wire(&req, context.temp_allocator)
		if encode_err != nil {
			return mln_style.error_failed(abi_error(encode_err).message)
		}
		reply, err := guest_target_invoke_scoped(
			&target.guest_target,
			&scope,
			.Layer_Decode_Resource,
			registration_id,
			req_bytes[:],
			bytes_,
		)
		guest_reply_destroy(&reply)
		if err != nil {
			return mln_style.error_failedf(
				"plugin layer '%s' decode_resource failed: %s",
				support.shared_string_text(self.name),
				err.message,
			)
		}
		return nil
	}

	@(private = "file")
	plugin_layer_handler_query_radius :: proc(
		handler: ^mln_engine.Dynamic_Layer_Handler,
		bucket: ^mln_engine.Dynamic_Bucket,
		layer: ^mln_engine.Dynamic_Evaluated_Layer,
	) -> f32 {
		self := container_of(handler, Plugin_Layer_Handler, "dynamic_layer_handler")
		registration_id, target, bound := plugin_layer_handler_snapshot_binding(self)
		if !bound {
			return 0.0
		}
		defer support.arc_release(target)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		geometry := call_scope_register(&scope, Borrowed_Entry_Tile_Geometry(bucket))
		evaluated := call_scope_register(&scope, layer)
		req := mln_plugin_abi.layer_query_radius_req_pod_to_bytes({geometry = geometry, evaluated = evaluated})
		radius: f32
		err := guest_target_invoke_scoped_with(
			&target.guest_target,
			&scope,
			.Layer_Query_Radius,
			registration_id,
			req[:],
			nil,
			proc(reply, _: []u8, out: ^f32) -> Error {
				out^, _ = mln_plugin_abi.decode_f32(reply)
				return nil
			},
			&radius,
		)
		return radius if err == nil else 0.0
	}

	@(private = "file")
	plugin_layer_instance_evaluate :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		cx: ^mln_engine.Dynamic_Evaluate_Cx,
	) -> mln_engine.Evaluation {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		time_point := cx.parameters.now
		out: mln_plugin_abi.Evaluation_Result_Pod
		{
			scope := call_scope_enter()
			defer call_scope_destroy(&scope)
			req_pod := mln_plugin_abi.Layer_Evaluate_Req_Pod {
				evaluate_cx = call_scope_register(&scope, cx.parameters),
				evaluated   = call_scope_register(&scope, cx.evaluated),
			}
			if t, ok := time_point.?; ok {
				req_pod.time_point_ns = mln_style.instant_to_ns(t)
			}
			req := mln_plugin_abi.layer_evaluate_req_pod_to_bytes(&req_pod)
			err := guest_target_invoke_scoped_with(
				&self.target.guest_target,
				&scope,
				.Layer_Evaluate,
				self.instance_handle,
				req[:],
				nil,
				proc(reply, _: []u8, out: ^mln_plugin_abi.Evaluation_Result_Pod) -> Error {
					decode_err: mln_plugin_abi.Abi_Error
					out^, decode_err = mln_plugin_abi.evaluation_result_pod_from_bytes(reply)
					return abi_error(decode_err)
				},
				&out,
			)
			if err != nil {
				return mln_engine.EVALUATION_NONE
			}
		}
		passes, known := passes_from_flags(out.passes)
		if !known {
			support.log_event(
				.Error,
				LOG_TARGET_GENERAL,
				"plugin layer evaluate returned unknown render pass bits",
				{"layer_type", support.shared_string_text(self.name)},
				{"passes", u64(out.passes)},
			)
			return mln_engine.EVALUATION_NONE
		}
		solid: Maybe(mln_style.Color)
		if rgba, ok := out.solid_color.?; ok {
			color_, err := validate_color(rgba[0], rgba[1], rgba[2], rgba[3], "evaluation.solid_color")
			if err != nil {
				support.log_event(
					.Error,
					LOG_TARGET_GENERAL,
					"plugin layer evaluate returned invalid solid_color",
					{"layer_type", support.shared_string_text(self.name)},
					{"error", support.Str(err.message)},
				)
				return mln_engine.EVALUATION_NONE
			}
			solid = color_
		}
		repaint_at: Maybe(time.Tick)
		if ns, ok := out.repaint_after_ns.?; ok {
			if t, timed := time_point.?; timed {
				// A delay past the last tick gives that tick, a deadline that
				// never comes.
				delay := i64(min(ns, u64(max(i64))))
				repaint_at = time.Tick{intrinsics.saturating_add(t._nsec, delay)}
			}
		}
		placement: Maybe(mln_engine.Dynamic_Placement_Params)
		if p, ok := out.placement.?; ok {
			placement = mln_engine.Dynamic_Placement_Params {
				overlap          = to_overlap(p.overlap),
				ignore_placement = p.ignore_placement,
				pitch_with_map   = p.pitch_with_map,
				rotate_with_map  = p.rotate_with_map,
				translate_px     = {p.translate_x, p.translate_y},
				translate_anchor = to_translate_anchor_pod(p.translate_anchor),
				box_scale        = p.box_scale if p.box_scale > 0.0 && p.box_scale < math.INF_F32 else 1.0,
			}
		}
		// The other fields are `EVALUATION_NONE`'s, the zero value.
		return {
			draws = passes != {},
			opaque = .Opaque in passes,
			solid = solid,
			drapes_by_bearing = out.drapes_by_bearing,
			drapes_by_zoom = out.drapes_by_zoom,
			repaint = mln_engine.repaint_from_plugin(out.needs_repaint, repaint_at),
			reads_collision_shapes = out.reads_collision_shapes,
			blend = to_layer_blend(out.blend),
			casts_shadow = out.casts_shadow,
			placement = placement,
		}
	}

	@(private = "file", require_results)
	to_overlap :: proc(overlap: mln_plugin_abi.Overlap_Mode_Pod) -> mln_engine.Overlap {
		switch overlap {
		case .Always:
			return .Always
		case .Cooperative:
			return .Cooperative
		case .Never:
			return .Never
		}
		return {}
	}

	@(private = "file")
	plugin_layer_instance_update :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		cx: ^mln_engine.Dynamic_Update_Cx,
		tiles: []mln_engine.Dynamic_Frame_Tile,
	) {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		host_cx := host_update_cx_make(cx, tiles)
		defer host_update_cx_destroy(&host_cx)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		evaluated := call_scope_register(&scope, host_cx.evaluated)
		update_cx := call_scope_register(&scope, &host_cx)
		req := mln_plugin_abi.layer_update_req_pod_to_bytes({update_cx = update_cx, evaluated = evaluated})
		guest_target_invoke_scoped_ignoring_reply(
			&self.target.guest_target,
			&scope,
			.Layer_Update,
			self.instance_handle,
			req[:],
			nil,
		)
	}

	// Takes ownership of `previous`. Its zero value is no state, as is the
	// result's.
	@(private = "file")
	plugin_layer_instance_tile :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		cx: ^mln_engine.Dynamic_Tile_Cx,
		tile: ^mln_engine.Dynamic_Frame_Tile,
		previous: support.Erased,
	) -> support.Erased {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		previous := previous
		defer support.erased_destroy(&previous)
		prev_handle: u64
		if state, ok := support.erased_get(previous, Plugin_Tile_State); ok {
			prev_handle = state.handle
		} else {
			support.erased_destroy(&previous)
		}
		projection_variant := from_projection_variant_pod(cx.base.projection_variant)
		out_handle: u64
		{
			host_cx := host_tile_cx_make(cx, tile)
			defer host_tile_cx_destroy(&host_cx)
			scope := call_scope_enter()
			defer call_scope_destroy(&scope)
			evaluated := call_scope_register(&scope, host_cx.evaluated)
			frame := call_scope_register(&scope, host_cx.frame)
			tile_handle := call_scope_register(&scope, &host_cx.tile)
			resources := call_scope_register(&scope, host_cx.res)
			tile_cx := call_scope_register(&scope, &host_cx)
			req_pod := mln_plugin_abi.Layer_Create_Tile_Resources_Req_Pod {
				tile_cx                 = tile_cx,
				evaluated               = evaluated,
				frame                   = frame,
				tile                    = tile_handle,
				resources               = resources,
				previous_tile_resources = prev_handle,
				projection_variant      = projection_variant,
			}
			req := mln_plugin_abi.layer_create_tile_resources_req_pod_to_bytes(&req_pod)
			err := guest_target_invoke_scoped_with(
				&self.target.guest_target,
				&scope,
				.Layer_Create_Tile_Resources,
				self.instance_handle,
				req[:],
				nil,
				proc(reply, _: []u8, out: ^u64) -> Error {
					out^, _ = mln_plugin_abi.decode_u64(reply)
					return nil
				},
				&out_handle,
			)
			if err != nil {
				return {}
			}
		}
		if out_handle == 0 {
			return {}
		}
		if prev_handle != 0 && out_handle == prev_handle {
			kept := previous
			previous = {}
			return kept
		}
		support.erased_destroy(&previous)
		return support.erased_make(
			Plugin_Tile_State{handle = out_handle, target = support.arc_clone(self.target)},
			plugin_tile_state_destroy,
		)
	}

	@(private = "file")
	plugin_layer_instance_prepare :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		cx: ^mln_engine.Dynamic_Prepare_Cx,
		tiles: []mln_engine.Dynamic_Frame_Tile,
		out: ^mln_engine.Draws,
	) {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		projection_variant := from_projection_variant_pod(cx.base.projection_variant)
		host_cx := host_prepare_cx_make(cx, tiles)
		defer host_prepare_cx_destroy(&host_cx)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		evaluated := call_scope_register(&scope, host_cx.evaluated)
		frame := call_scope_register(&scope, host_cx.frame)
		prepare_cx := call_scope_register(&scope, &host_cx)
		draws := call_scope_register(&scope, out)
		req_pod := mln_plugin_abi.Layer_Prepare_Req_Pod {
			prepare_cx         = prepare_cx,
			evaluated          = evaluated,
			frame              = frame,
			draws              = draws,
			projection_variant = projection_variant,
		}
		req := mln_plugin_abi.layer_prepare_req_pod_to_bytes(&req_pod)
		guest_target_invoke_scoped_ignoring_reply(
			&self.target.guest_target,
			&scope,
			.Layer_Prepare,
			self.instance_handle,
			req[:],
			nil,
		)
	}

	@(private = "file")
	plugin_layer_instance_lend :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		at: mln_engine.Lend_At,
		lent: mln_engine.Lent,
	) {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		if exiting() {
			return
		}
		web_objects: Native_Web_Object_Guard
		stage: mln_plugin_abi.Lend_Stage_Pod
		switch at {
		case .Before_Passes:
			encoder, supported := native_encoder(lent.raw, &web_objects)
			if !supported {
				plugin_layer_instance_warn_unsupported_lend(self)
				return
			}
			stage = mln_plugin_abi.Lend_Stage_Pod_Before_Passes{encoder}
		case .Pass:
			pass, supported := native_pass(lent.raw, &web_objects)
			if !supported {
				plugin_layer_instance_warn_unsupported_lend(self)
				return
			}
			stage = mln_plugin_abi.Lend_Stage_Pod_Pass {
				pass        = pass,
				layer_depth = lent.layer_depth.? or_else 0.0,
			}
		}
		frame, transform := lent.frame, lent.transform
		view := mln_engine.view_map_view(frame.view, f64(frame.pixel_ratio))
		defer mln_engine.map_view_destroy(&view)
		size := frame.renderable_size
		lend_frame := mln_plugin_abi.Lend_Frame_Pod {
			center_latitude        = view.camera.center.lat,
			center_longitude       = view.camera.center.lon,
			zoom                   = view.camera.zoom,
			bearing_deg            = view.camera.bearing,
			pitch_deg              = view.camera.pitch,
			projection_matrix      = {
				transform.matrix_[0],
				transform.matrix_[1],
				transform.matrix_[2],
				transform.matrix_[3],
			},
			near_distance          = transform.near_distance,
			far_distance           = transform.far_distance,
			far_depth              = transform.far_depth,
			width                  = size.width,
			height                 = size.height,
			clip_depth_zero_to_one = transform.clip_depth_range == .Zero_To_One,
			globe                  = transform.globe,
		}
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		after_gpu_handle := call_scope_register(&scope, lent.after_gpu)
		params := mln_plugin_abi.Lend_Parameters_Pod {
			after_gpu = after_gpu_handle,
			frame     = lend_frame,
			stage     = stage,
		}
		req_bytes, encode_err := mln_plugin_abi.lend_parameters_pod_to_bytes(&params)
		if encode_err != nil {
			return
		}
		reply, _ := guest_target_invoke_scoped(
			&self.target.guest_target,
			&scope,
			.Layer_Lend,
			self.instance_handle,
			req_bytes[:],
			nil,
		)
		guest_reply_destroy(&reply)
	}

	@(private = "file")
	plugin_layer_instance_hit :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		values: ^mln_engine.Dynamic_Layer_Values,
		region: ^mln_engine.Query_Region,
		feature: ^mln_style.Geometry_Tile_Feature,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		feature_state: ^mln_style.Feature_State,
	) -> mln_engine.Hit {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		host_cx := mln_engine.engine_hit_cx_make(
			values,
			region,
			feature,
			geometry,
			feature_state,
			context.temp_allocator,
		)
		defer mln_engine.engine_hit_cx_destroy(&host_cx)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		hit_cx := call_scope_register(&scope, &host_cx)
		req := mln_plugin_abi.layer_hit_req_pod_to_bytes({hit_cx = hit_cx})
		reply, err := guest_target_invoke_scoped(
			&self.target.guest_target,
			&scope,
			.Layer_Hit,
			self.instance_handle,
			req[:],
			nil,
		)
		defer guest_reply_destroy(&reply)
		if err != nil || len(reply.reply) == 0 {
			return mln_engine.Hit_Miss{}
		}
		decoded, decode_err := mln_plugin_abi.decode_wire(
			mln_plugin_abi.Layer_Hit_Reply,
			reply.reply[:],
			context.temp_allocator,
		)
		if decode_err != nil {
			return mln_engine.Hit_Miss{}
		}
		switch distance in decoded {
		case mln_plugin_abi.Layer_Hit_Reply_In_Place:
			return mln_engine.Hit_In_Place{}
		case f64:
			return distance
		case mln_plugin_abi.Layer_Hit_Reply_Miss:
			return mln_engine.Hit_Miss{}
		}
		return mln_engine.Hit_Miss{}
	}

	@(private = "file")
	plugin_layer_instance_hit_frame :: proc(
		instance: ^mln_engine.Dynamic_Layer_Instance,
		query_: ^mln_engine.Dynamic_Frame_Query,
		hits: ^[dynamic]mln_engine.Tile_Feature,
	) {
		self := container_of(instance, Plugin_Layer_Instance, "dynamic_layer_instance")
		host_cx := host_frame_query_cx_make(query_, hits)
		defer host_frame_query_cx_destroy(&host_cx)
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		frame_query_cx := call_scope_register(&scope, &host_cx)
		req := mln_plugin_abi.layer_hit_frame_req_pod_to_bytes({frame_query_cx = frame_query_cx})
		reply, _ := guest_target_invoke_scoped(
			&self.target.guest_target,
			&scope,
			.Layer_Hit_Frame,
			self.instance_handle,
			req[:],
			nil,
		)
		guest_reply_destroy(&reply)
	}

	@(private = "file")
	plugin_layer_instance_warn_unsupported_lend :: proc(self: ^Plugin_Layer_Instance) {
		if self.warned_unsupported_lend {
			return
		}
		self.warned_unsupported_lend = true
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"Draws::lend is not supported on the active render backend or standalone WebAssembly plugin; WebGPU raw handle lending awaits maplibre/mln-rs#263",
			{"layer_type", support.shared_string_text(self.name)},
		)
	}

	// Converts the active render backend's lent raw GPU commands into
	// pointer-free `mln_plugin_abi.Lend_Encoder_Pod` / `Lend_Pass_Pod`.

	// Releases temporary `mln_web_object` handles lent to a `lend` callback once the
	// callback returns: none without WebGL.
	@(private = "file")
	Native_Web_Object_Guard :: struct {} // placeholder: backend_webgl

	// `ok` is false in a build without a backend with lent commands, and for an
	// `encoder` of another type.
	@(private = "file", require_results)
	native_encoder :: proc(
		encoder: any,
		web_objects: ^Native_Web_Object_Guard,
	) -> (
		pod: mln_plugin_abi.Lend_Encoder_Pod,
		ok: bool,
	) {
		when BACKEND_VULKAN {
			if lent, is_vulkan := &encoder.(mln_vulkan.Custom_Layer_Encoder); is_vulkan {
				return mln_plugin_abi.Vulkan_Encoder_Pod {
						context_ = vulkan_context(lent.device),
						command_buffer = u64(uintptr(lent.command_buffer)),
					},
					true
			}
		}
		when BACKEND_D3D12 {
			if lent, is_d3d12 := &encoder.(mln_d3d12.Custom_Layer_Encoder); is_d3d12 {
				return mln_plugin_abi.D3d12_Encoder_Pod {
						device = u64(uintptr(lent.device)),
						command_list = u64(uintptr(lent.command_list)),
					},
					true
			}
		}
		when BACKEND_GL {
			if _, is_gl := encoder.(mln_gl.Custom_Layer_Encoder); is_gl {
				return mln_plugin_abi.Open_Gl_Encoder_Pod{}, true
			}
		}
		when BACKEND_METAL {
			if lent, is_metal := &encoder.(mln_mtl.Custom_Layer_Encoder); is_metal {
				return mln_plugin_abi.Metal_Encoder_Pod{command_buffer = u64(uintptr(lent.command_buffer))}, true
			}
		}
		return {}, false
	}

	// As `native_encoder`.
	@(private = "file", require_results)
	native_pass :: proc(
		pass: any,
		web_objects: ^Native_Web_Object_Guard,
	) -> (
		pod: mln_plugin_abi.Lend_Pass_Pod,
		ok: bool,
	) {
		when BACKEND_VULKAN {
			if lent, is_vulkan := &pass.(mln_vulkan.Custom_Layer_Pass); is_vulkan {
				return mln_plugin_abi.Vulkan_Pass_Pod {
						context_ = vulkan_context(lent.device),
						command_buffer = u64(uintptr(lent.command_buffer)),
						render_pass = u64(lent.render_pass),
						subpass = lent.subpass,
						sample_count = transmute(u32)lent.samples,
						color_format = u32(lent.color_format),
						depth_stencil_format = u32(lent.depth_stencil_format),
					},
					true
			}
		}
		when BACKEND_D3D12 {
			if lent, is_d3d12 := &pass.(mln_d3d12.Custom_Layer_Pass); is_d3d12 {
				d3d12 := mln_plugin_abi.D3d12_Pass_Pod {
					device               = u64(uintptr(lent.device)),
					command_list         = u64(uintptr(lent.command_list)),
					render_target_view   = u64(lent.render_target.ptr),
					color_format         = u32(lent.color_format),
					depth_stencil_format = u32(lent.depth_stencil_format),
					sample_count         = lent.sample_count,
				}
				if view, has_view := lent.depth_stencil.?; has_view {
					d3d12.depth_stencil_view = u64(view.ptr)
				}
				return d3d12, true
			}
		}
		when BACKEND_GL {
			if lent, is_gl := &pass.(mln_gl.Custom_Layer_Pass); is_gl {
				return mln_plugin_abi.Open_Gl_Pass_Pod{framebuffer = lent.framebuffer}, true
			}
		}
		when BACKEND_METAL {
			lent, is_metal := &pass.(mln_mtl.Custom_Layer_Pass)
			if !is_metal {
				return {}, false
			}
			metal := mln_plugin_abi.Metal_Pass_Pod {
				encoder        = u64(uintptr(lent.encoder)),
				command_buffer = u64(uintptr(lent.command_buffer)),
				color_format   = u64(lent.formats.color),
				sample_count   = u32(lent.sample_count),
			}
			if format, has_depth := lent.formats.depth.?; has_depth {
				metal.depth_format = u64(format)
			}
			if format, has_stencil := lent.formats.stencil.?; has_stencil {
				metal.stencil_format = u64(format)
			}
			return metal, true
		} else {
			return {}, false
		}
	}

	when BACKEND_VULKAN {
		@(private = "file", require_results)
		vulkan_context :: proc(device: mln_vulkan.Raw_Device) -> mln_plugin_abi.Vulkan_Context_Pod {
			return {
				instance = u64(uintptr(device.instance)),
				physical_device = u64(uintptr(device.physical_device)),
				device = u64(uintptr(device.device)),
				graphics_queue = u64(uintptr(device.queue)),
				get_instance_proc_addr = u64(uintptr(rawptr(device.get_instance_proc_addr))),
				get_device_proc_addr = u64(uintptr(rawptr(device.get_device_proc_addr))),
				graphics_queue_family_index = device.queue_family_index,
			}
		}
	}

	// Borrows `default` and `variants`.
	@(private = "file")
	scalar_default_from_json :: proc(
		default: ^mln_plugin_abi.Property_Default_Json,
		variants: []string,
	) -> (
		value: mln_plugin.Property_Default,
		err: Error,
	) {
		switch &d in default {
		case mln_plugin_abi.Property_Default_Json_Float:
			return mln_plugin.Property_Default_Float(d.value), nil
		case mln_plugin_abi.Property_Default_Json_Bool:
			return d.value, nil
		case mln_plugin_abi.Property_Default_Json_Color:
			return mln_plugin.COLOR_NONE if d.none else mln_plugin.Color{d.r, d.g, d.b, d.a}, nil
		case mln_plugin_abi.Property_Default_Json_Vec2:
			return {d.x, d.y}, nil
		case mln_plugin_abi.Property_Default_Json_Lat_Lng:
			return mln_plugin.Lat_Lng{d.latitude, d.longitude}, nil
		case mln_plugin_abi.Property_Default_Json_Rotation_Degrees:
			return mln_plugin.Property_Default_Rotation_Degrees(d.value), nil
		case mln_plugin_abi.Property_Default_Json_String:
			return d.value, nil
		case mln_plugin_abi.Property_Default_Json_Enum:
			return mln_plugin.Property_Default_Enum{variants = variants, default_index = d.default_index}, nil
		case mln_plugin_abi.Property_Default_Json_Resource:
			usage: mln_plugin.Resource_Use
			for flag in d.usage {
				switch flag {
				case .Draw:
					usage += {.Draw}
				case .Layout:
					usage += {.Layout}
				}
			}
			return mln_plugin.Property_Default_Resource{default_url = d.default_url, usage = usage, kind = d.kind}, nil
		case mln_plugin_abi.Property_Default_Json_Map:
			return {}, error_invalid_argument("nested map properties are not supported")
		}
		return {}, nil
	}

	@(private = "file", require_results)
	to_layer_input :: proc(input: mln_plugin_abi.Layer_Input_Json) -> mln_plugin.Layer_Input {
		switch input {
		case .Frame:
			return .Frame
		case .Viewport_Tiles:
			return .Viewport_Tiles
		case .Geometry_Tiles:
			return .Geometry_Tiles
		case .Geometry_Data:
			return .Geometry_Data
		case .Raster_Tiles:
			return .Raster_Tiles
		case .Raster_Dem_Tiles:
			return .Raster_Dem_Tiles
		case .Source_Tiles:
			return .Source_Tiles
		}
		return {}
	}

	@(private = "file", require_results)
	to_terrain_mode :: proc(mode: mln_plugin_abi.Terrain_Mode_Json) -> mln_plugin.Terrain_Mode {
		switch mode {
		case .Flat:
			return .Flat
		case .Stands:
			return .Stands
		case .Stands_Hiding_Behind_Ground:
			return .Stands_Hiding_Behind_Ground
		case .Drapes:
			return .Drapes
		}
		return {}
	}

	// Returns memory from `allocator`; free it with
	// `mln_engine.validated_layer_desc_destroy`.
	@(private = "file")
	validate_layer_type :: proc(
		desc: ^mln_plugin_abi.Layer_Desc_Json,
		allocator := context.allocator,
	) -> (
		value: mln_engine.Validated_Layer_Desc,
		err: Error,
	) {
		variants_of :: proc(default: ^mln_plugin_abi.Property_Default_Json) -> []string {
			#partial switch &d in default {
			case mln_plugin_abi.Property_Default_Json_Enum:
				return d.variants[:]
			case mln_plugin_abi.Property_Default_Json_Map:
				if inner, ok := &d.value.(mln_plugin_abi.Property_Default_Json_Enum); ok {
					return inner.variants[:]
				}
			}
			return nil
		}

		count := len(desc.properties)
		// The value of each map property's entries, which its description points to.
		map_inners := make([]mln_plugin.Property_Default, count, context.temp_allocator)
		for &p, i in desc.properties {
			if map_, ok := &p.default.(mln_plugin_abi.Property_Default_Json_Map); ok {
				map_inners[i] = scalar_default_from_json(map_.value, variants_of(&p.default)) or_return
			}
		}

		properties := make([dynamic]mln_plugin.Property_Desc, 0, count, context.temp_allocator)
		for &p, i in desc.properties {
			scope: mln_plugin.Property_Scope = .Layout if p.scope == .Layout else .Paint
			default: mln_plugin.Property_Default
			if _, ok := p.default.(mln_plugin_abi.Property_Default_Json_Map); ok {
				default = &map_inners[i]
			} else {
				default = scalar_default_from_json(&p.default, variants_of(&p.default)) or_return
			}
			append(
				&properties,
				mln_plugin.Property_Desc {
					name = p.name,
					scope = scope,
					data_driven = p.data_driven,
					paint_lays_out = p.paint_lays_out,
					attribute_name = p.attribute_name,
					default = default,
					transitions = mln_plugin_abi.property_desc_json_effective_transitions(&p),
				},
			)
		}

		sdk_desc := mln_plugin.Layer_Desc {
			name                      = desc.name,
			input                     = to_layer_input(desc.input),
			tile_order                = .By_Y if desc.tile_order == .By_Y else .By_Id,
			terrain_mode              = to_terrain_mode(desc.terrain_mode),
			is_volume                 = desc.is_volume,
			reports_content_elevation = desc.reports_content_elevation,
			reads_style_images        = desc.reads_style_images,
			participates_in_placement = desc.participates_in_placement,
			properties                = properties[:],
		}
		validated, validate_err := mln_engine.validate_layer_desc(&sdk_desc, allocator)
		if validate_err != nil {
			return {}, error_invalid_argument(validate_err.message)
		}
		return validated, nil
	}

	@(private)
	Staged_Layer :: struct {
		validated:       mln_engine.Validated_Layer_Desc, // Owned.
		registration_id: u64,
		target:          support.Weak(Shared_Guest_Target), // Weak.
	}

	@(private)
	staged_layer_destroy :: proc(self: ^Staged_Layer) {
		mln_engine.validated_layer_desc_destroy(&self.validated)
		support.weak_release(&self.target)
	}

	// Borrowed: valid while `self` is.
	@(private, require_results)
	staged_layer_name :: proc(self: ^Staged_Layer) -> string {
		return self.validated.name
	}

	// Takes ownership of `self` on every path. Free the type with
	// `support.arc_release`.
	@(private)
	staged_layer_build :: proc(self: Staged_Layer) -> (layer_type: ^mln_engine.Dynamic_Layer_Type, err: Error) {
		// The validated description's, which is the process's, for the handler too:
		// any thread may let go of the type.
		context.allocator = self.validated.allocator
		self := self
		defer support.weak_release(&self.target)
		validated := self.validated
		self.validated = {}
		built, build_err := mln_engine.validated_layer_desc_build(
			validated,
			proc(name: string, self: ^Staged_Layer) -> ^mln_engine.Dynamic_Layer_Handler {
				target := self.target
				self.target = {}
				handler := support.arc_create(
					Plugin_Layer_Handler {
						name = support.shared_string_create(name),
						registration_id = self.registration_id,
						target = target,
					},
					plugin_layer_handler_destroy,
				)
				handler.dynamic_layer_handler = {
					owner  = &handler.arc,
					vtable = &plugin_layer_handler_vtable,
				}
				return &handler.dynamic_layer_handler
			},
			&self,
		)
		if build_err != nil {
			return {}, error_invalid_argument(build_err.message)
		}
		return built, nil
	}

	@(private)
	register_layer :: proc(owner: Handle_Owner, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		Commit_Env :: struct {
			validated:       mln_engine.Validated_Layer_Desc, // Owned, until the commit stages it.
			registration_id: u64,
			target:          ^Shared_Guest_Target, // Strong, until the commit stages it.
		}
		commit_env_destroy :: proc(self: ^Commit_Env) {
			mln_engine.validated_layer_desc_destroy(&self.validated)
			support.arc_release(self.target)
		}
		check :: proc(builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load, captures: ^Commit_Env) -> Error {
			name := captures.validated.name
			if mln_engine.registry_builder_has_layer_type(builder, name) || staged_load_has_layer_type(staged, name) {
				return error_makef(.Already_Exists, "layer type '%s' is already registered", name)
			}
			return nil
		}
		stage :: proc(captures: ^Commit_Env) -> Error {
			builder, staged := registration_scope() or_return
			check(builder, staged, captures) or_return
			guest_target_accept(&captures.target.guest_target)
			staged_layer := Staged_Layer {
				validated       = captures.validated,
				registration_id = captures.registration_id,
				target          = support.arc_downgrade(captures.target),
			}
			staged_load_stage_layer(staged, staged_layer, captures.target)
			captures^ = {}
			return nil
		}

		allocator := context.allocator
		desc, abi_err := mln_plugin_abi.decode_json(mln_plugin_abi.Layer_Desc_Json, req, allocator)
		defer mln_plugin_abi.layer_desc_json_destroy(&desc, allocator)
		abi_error(abi_err) or_return
		captures: Commit_Env
		defer if err != nil {
			commit_env_destroy(&captures)
		}
		captures.validated = validate_layer_type(&desc, allocator) or_return
		registration_id := next_handle()
		captures.registration_id = registration_id
		captures.target = parse_registration_target(owner, payload, registration_id, true, allocator) or_return

		builder, staged := registration_scope() or_return
		check(builder, staged, &captures) or_return

		commit := support.task_make(captures, proc(captures: ^Commit_Env, out: ^Error) {
				out^ = stage(captures)
			}, commit_env_destroy, allocator)
		id_bytes := mln_plugin_abi.encode_u64(registration_id)
		return {reply = slice.clone_to_dynamic(id_bytes[:], allocator), on_commit = commit}, nil
	}
}
