package mln_ffi_plugin_c

import "core:sync"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A layer instance and its tile resources, which must stay on one thread, in a
// table that threads share.
//
// The host guarantees that every callback on a given layer instance (and its
// tile resources), including destruction, executes exclusively on the render
// thread that created it.
//
// Crosses threads.
@(private = "file")
Render_Thread_Box :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	state:     Instance_State, // guarded by mutex; Owned.
}

// A layer instance and its tile resources, their types erased. Free it with
// `instance_state_destroy`.
@(private = "file")
Instance_State :: struct {
	instance:       support.Erased, // Owned.
	tile_resources: map[u64]support.Erased, // Owned, by handle.
}

// Destroys the instance, then its tile resources.
@(private = "file")
instance_state_destroy :: proc(self: ^Instance_State) {
	support.erased_destroy(&self.instance)
	for _, &resources in self.tile_resources {
		support.erased_destroy(&resources)
	}
	delete(self.tile_resources)
	self^ = {}
}

// A registered layer plugin, its type erased. Crosses threads. What it owns is
// from the block's allocator, `arc.allocator`.
//
// A call on an instance takes its slot under `instances_mutex`, unlocks, then
// locks the slot, so that the plugin runs with no table locked.
@(private = "file")
Layer_Reg :: struct {
	using arc:                  support.Arc,
	guest_registration:         Guest_Registration,
	plugin:                     support.Erased, // Owned.
	// `plugin`'s procs, called with `plugin.ptr`. Borrowed: valid while
	// `plugin` lives.
	table:                      ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	instances_mutex:            sync.RW_Mutex,
	instances:                  map[u64]^Render_Thread_Box, // guarded by instances_mutex; Owned, each Strong, by handle.
	tile_resource_owners_mutex: sync.Mutex,
	// The instance handle that owns each tile resources handle.
	tile_resource_owners:       map[u64]u64, // guarded by tile_resource_owners_mutex; Owned.
}

@(private = "file", rodata)
layer_reg_vtable := Guest_Registration_VTable {
	invoke = layer_reg_invoke,
}

// Takes ownership of `plugin`. Returns memory from `allocator`, which must be
// thread-safe, with one strong reference.
@(private = "file", require_results)
layer_reg_create :: proc(
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
	allocator := context.allocator,
) -> ^Layer_Reg {
	self := support.arc_create(
		Layer_Reg {
			plugin = plugin,
			table = table,
			instances = make(map[u64]^Render_Thread_Box, allocator),
			tile_resource_owners = make(map[u64]u64, allocator),
		},
		layer_reg_destroy,
		allocator,
	)
	self.guest_registration = {
		owner  = &self.arc,
		vtable = &layer_reg_vtable,
	}
	return self
}

// Destroys the plugin, then releases the instances left.
@(private = "file")
layer_reg_destroy :: proc(self: ^Layer_Reg) {
	support.erased_destroy(&self.plugin)
	for _, slot in self.instances {
		support.arc_release(slot)
	}
	delete(self.instances)
	delete(self.tile_resource_owners)
}

// The instance of `handle`, as a new strong reference: release it with
// `support.arc_release` once its mutex is unlocked.
@(private = "file")
layer_reg_get_instance :: proc(self: ^Layer_Reg, handle: u64) -> (slot: ^Render_Thread_Box, err: mln_plugin.Error) {
	{
		sync.shared_guard(&self.instances_mutex)
		slot = support.arc_clone(self.instances[handle])
	}
	if slot == nil {
		return nil, mln_plugin.error_invalid_argumentf("unknown layer instance handle %d", handle)
	}
	return slot, nil
}

@(private = "file", require_results)
hit_to_wire :: proc(hit: mln_plugin.Hit) -> mln_plugin_abi.Layer_Hit_Reply {
	switch d in hit {
	case mln_plugin.Hit_Miss:
		return mln_plugin_abi.Layer_Hit_Reply_Miss{}
	case mln_plugin.Hit_In_Place:
		return mln_plugin_abi.Layer_Hit_Reply_In_Place{}
	case f64:
		return d
	}
	return {}
}

@(private = "file")
layer_reg_invoke :: proc(
	self: ^Guest_Registration,
	host: Host_Client,
	op: mln_plugin_abi.Guest_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
) -> (
	reply: Guest_Reply,
	err: mln_plugin.Error,
) {
	// The instances and tile resources made here outlive the call.
	context.allocator = container_of(self, Layer_Reg, "guest_registration").arc.allocator
	self := container_of(self, Layer_Reg, "guest_registration")
	plugin := (^struct{})(self.plugin.ptr)
	instance_type := self.table.instance_type
	#partial switch op {
	case .Layer_Create_Instance:
		req, abi_error := mln_plugin_abi.layer_create_instance_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		evaluated_backend := abi_evaluated_layer_make(host, req.evaluated)
		defer abi_evaluated_layer_destroy(&evaluated_backend)
		instance := self.table.create_instance(plugin, &evaluated_backend.evaluated_layer_backend) or_return
		instance_handle := next_guest_handle()
		slot := support.arc_create(
			Render_Thread_Box{state = {instance = instance, tile_resources = make(map[u64]support.Erased)}},
			proc(self: ^Render_Thread_Box) {instance_state_destroy(&self.state)},
		)
		{
			sync.guard(&self.instances_mutex)
			self.instances[instance_handle] = slot
		}
		bytes_ := mln_plugin_abi.encode_u64(instance_handle)
		return guest_reply_from_slice(bytes_[:]), nil

	case .Layer_Destroy_Instance:
		removed: ^Render_Thread_Box
		{
			sync.guard(&self.instances_mutex)
			_, removed = delete_key(&self.instances, handle)
		}
		{
			sync.guard(&self.tile_resource_owners_mutex)
			owned := make([dynamic]u64, context.temp_allocator)
			for resources_handle, instance_handle in self.tile_resource_owners {
				if instance_handle == handle {
					append(&owned, resources_handle)
				}
			}
			for resources_handle in owned {
				delete_key(&self.tile_resource_owners, resources_handle)
			}
		}
		support.arc_release(removed)
		return {}, nil

	case .Layer_Evaluate:
		req, abi_error := mln_plugin_abi.layer_evaluate_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		slot := layer_reg_get_instance(self, handle) or_return
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		eval_cx_backend := abi_evaluate_cx_make(host, req.evaluate_cx, req.evaluated, req.time_point_ns)
		defer abi_evaluate_cx_destroy(&eval_cx_backend)
		eval_cx := &eval_cx_backend.evaluate_cx_backend
		eval := evaluation_to_pod(instance_type.evaluate(&slot.state.instance, eval_cx))
		bytes_ := mln_plugin_abi.evaluation_result_pod_to_bytes(&eval)
		return guest_reply_from_slice(bytes_[:]), nil

	case .Layer_Tile_Fade_Ns:
		evaluated_handle, abi_error := mln_plugin_abi.decode_u64(request)
		abi_err(abi_error) or_return
		evaluated_backend := abi_evaluated_layer_make(host, evaluated_handle)
		defer abi_evaluated_layer_destroy(&evaluated_backend)
		ns: u64
		if self.table.tile_fade_ns != nil {
			ns = self.table.tile_fade_ns(plugin, &evaluated_backend.evaluated_layer_backend)
		}
		bytes_ := mln_plugin_abi.encode_u64(ns)
		return guest_reply_from_slice(bytes_[:]), nil

	case .Layer_Update:
		req, abi_error := mln_plugin_abi.layer_update_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		slot := layer_reg_get_instance(self, handle) or_return
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		ro := abi_update_cx_read_make(host, req.update_cx, req.evaluated)
		defer abi_update_cx_read_destroy(&ro)
		rw := abi_update_cx_make(host, req.update_cx)
		cx := mln_plugin.Update_Cx {
			ro = &ro.update_cx_read_backend,
			rw = &rw.update_cx_backend,
		}
		if instance_type.update != nil {
			instance_type.update(&slot.state.instance, &cx)
		}
		return {}, nil

	case .Layer_Create_Tile_Resources:
		req, abi_error := mln_plugin_abi.layer_create_tile_resources_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		slot := layer_reg_get_instance(self, handle) or_return
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		state := &slot.state
		evaluated_backend := abi_evaluated_layer_make(host, req.evaluated)
		defer abi_evaluated_layer_destroy(&evaluated_backend)
		frame_backend := abi_frame_make(host, req.frame)
		defer abi_frame_destroy(&frame_backend)
		tile_backend := abi_tile_make(host, req.tile)
		defer abi_tile_destroy(&tile_backend)
		resources_backend := abi_resources_make(host, req.resources)
		paint_resources_backend := abi_paint_resources_make(host, req.tile_cx)
		tile_cx := mln_plugin.Tile_Cx {
			evaluated          = &evaluated_backend.evaluated_layer_backend,
			projection_variant = projection_variant_from_pod(req.projection_variant),
			frame              = &frame_backend.frame_backend,
			tile               = &tile_backend.tile_backend,
			resources          = &resources_backend.resources_backend,
			paint_resources    = &paint_resources_backend.paint_resources_backend,
		}
		previous: ^support.Erased
		if req.previous_tile_resources != 0 {
			previous = &state.tile_resources[req.previous_tile_resources]
		}
		created: Maybe(support.Erased)
		if instance_type.create_tile_resources != nil {
			created = instance_type.create_tile_resources(&state.instance, &tile_cx, previous) or_return
		}
		out_handle: u64
		if resources, ok := created.?; ok {
			out_handle = next_guest_handle()
			state.tile_resources[out_handle] = resources
			sync.guard(&self.tile_resource_owners_mutex)
			self.tile_resource_owners[out_handle] = handle
		}
		bytes_ := mln_plugin_abi.encode_u64(out_handle)
		return guest_reply_from_slice(bytes_[:]), nil

	case .Layer_Destroy_Tile_Resources:
		instance_handle: u64
		owned: bool
		{
			sync.guard(&self.tile_resource_owners_mutex)
			instance_handle, owned = self.tile_resource_owners[handle]
			delete_key(&self.tile_resource_owners, handle)
		}
		if !owned {
			return {}, nil
		}
		slot, slot_err := layer_reg_get_instance(self, instance_handle)
		if slot_err != nil {
			return {}, nil
		}
		defer support.arc_release(slot)
		removed: support.Erased
		{
			sync.guard(&slot.mutex)
			_, removed = delete_key(&slot.state.tile_resources, handle)
		}
		support.erased_destroy(&removed)
		return {}, nil

	case .Layer_Prepare:
		req, abi_error := mln_plugin_abi.layer_prepare_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		slot := layer_reg_get_instance(self, handle) or_return
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		state := &slot.state
		evaluated_backend := abi_evaluated_layer_make(host, req.evaluated)
		defer abi_evaluated_layer_destroy(&evaluated_backend)
		frame_backend := abi_frame_make(host, req.frame)
		defer abi_frame_destroy(&frame_backend)
		ro, resources_handle := abi_prepare_cx_read_make(host, req.prepare_cx)
		defer abi_prepare_cx_read_destroy(&ro)
		rw := abi_prepare_cx_make(host, req.prepare_cx, resources_handle, &state.tile_resources)
		cx := mln_plugin.Prepare_Cx(support.Erased) {
			evaluated          = &evaluated_backend.evaluated_layer_backend,
			frame              = &frame_backend.frame_backend,
			projection_variant = projection_variant_from_pod(req.projection_variant),
			ro                 = &ro.prepare_cx_read_backend,
			rw                 = &rw.prepare_cx_backend,
		}
		draws_backend := abi_draws_make(host, req.draws)
		if instance_type.prepare != nil {
			instance_type.prepare(&state.instance, &cx, &draws_backend.draws_backend)
		}
		return {}, nil

	case .Layer_Build_Tile_Geometry:
		req, abi_error := mln_plugin_abi.layer_build_tile_geometry_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		cx_backend := abi_tile_build_cx_make(host, req.build_cx)
		defer abi_tile_build_cx_destroy(&cx_backend)
		builder_backend := abi_tile_geometry_builder_make(host, req.geometry_builder)
		if self.table.build_tile_geometry != nil {
			self.table.build_tile_geometry(
				plugin,
				&cx_backend.tile_build_cx_backend,
				&builder_backend.tile_geometry_builder_backend,
			) or_return
		}
		return {}, nil

	case .Layer_Decode_Resource:
		req, abi_error := mln_plugin_abi.decode_wire(mln_plugin_abi.Decode_Resource_Req, request)
		defer mln_plugin_abi.decode_resource_req_destroy(&req)
		abi_err(abi_error) or_return
		cx_backend := abi_resource_decode_cx_make(req.kind, req.url, payload)
		builder_backend := abi_resource_builder_make(host, req.builder_handle)
		if self.table.decode_resource == nil {
			return {}, mln_plugin.error_unsupported("the layer type decodes no resources")
		}
		self.table.decode_resource(
			plugin,
			&cx_backend.resource_decode_cx_backend,
			&builder_backend.resource_builder_backend,
		) or_return
		return {}, nil

	case .Layer_Query_Radius:
		req, abi_error := mln_plugin_abi.layer_query_radius_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		geom_backend := abi_tile_geometry_make(host, req.geometry)
		defer abi_tile_geometry_destroy(&geom_backend)
		eval_backend := abi_evaluated_layer_make(host, req.evaluated)
		defer abi_evaluated_layer_destroy(&eval_backend)
		radius: f32
		if self.table.query_radius != nil {
			radius = self.table.query_radius(
				plugin,
				&geom_backend.tile_geometry_backend,
				&eval_backend.evaluated_layer_backend,
			)
		}
		bytes_ := mln_plugin_abi.encode_f32(radius)
		return guest_reply_from_slice(bytes_[:]), nil

	case .Layer_Hit:
		req, abi_error := mln_plugin_abi.layer_hit_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		slot := layer_reg_get_instance(self, handle) or_return
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		hit_backend := abi_hit_cx_make(host, req.hit_cx)
		defer abi_hit_cx_destroy(&hit_backend)
		hit: mln_plugin.Hit = mln_plugin.Hit_Miss{}
		if instance_type.hit != nil {
			hit = instance_type.hit(&slot.state.instance, &hit_backend.hit_cx_backend)
		}
		wire_hit := hit_to_wire(hit)
		return guest_reply_wire(&wire_hit)

	case .Layer_Hit_Frame:
		req, abi_error := mln_plugin_abi.layer_hit_frame_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		slot := layer_reg_get_instance(self, handle) or_return
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		ro := abi_frame_query_cx_read_make(host, req.frame_query_cx)
		defer abi_frame_query_cx_read_destroy(&ro)
		rw := abi_frame_query_cx_make(host, req.frame_query_cx)
		cx := mln_plugin.Frame_Query_Cx {
			ro = &ro.frame_query_cx_read_backend,
			rw = &rw.frame_query_cx_backend,
		}
		if instance_type.hit_frame != nil {
			instance_type.hit_frame(&slot.state.instance, &cx)
		}
		return {}, nil

	case .Layer_Lend:
		pod_params, abi_error := mln_plugin_abi.lend_parameters_pod_from_bytes(request)
		defer mln_plugin_abi.lend_parameters_pod_destroy(&pod_params)
		abi_err(abi_error) or_return
		slot := layer_reg_get_instance(self, handle) or_return
		defer support.arc_release(slot)
		sync.guard(&slot.mutex)
		after_gpu_backend := abi_after_gpu_ref_make(host, pod_params.after_gpu)
		after_gpu: ^mln_plugin.After_Gpu_Ref
		if pod_params.after_gpu != 0 {
			after_gpu = &after_gpu_backend.after_gpu_ref_backend
		}
		params := mln_plugin.Lend_Parameters {
			at        = lend_at_from_pod(mln_plugin_abi.lend_parameters_pod_at(&pod_params)),
			frame     = lend_frame_from_pod(&pod_params.frame),
			stage     = lend_stage_from_pod(&pod_params),
			after_gpu = after_gpu,
		}
		if instance_type.lend != nil {
			instance_type.lend(&slot.state.instance, &params)
		}
		return {}, nil

	case:
		return {}, mln_plugin.error_unsupported("unsupported guest opcode for LayerPlugin")
	}
}

// Initializes the layer plugin `table` describes and registers it with the
// host. Takes ownership of `plugin` on every path: the registration, from
// `support.process_allocator()`, destroys it with its last reference.
@(private)
register_layer :: proc(
	host: Host_Client,
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
) -> (
	err: mln_plugin.Error,
) {
	plugin := plugin
	defer support.erased_destroy(&plugin)
	plugin_ptr := (^struct{})(plugin.ptr)
	host_backend := abi_host_make(host)
	if table.init != nil {
		table.init(plugin_ptr, &host_backend.host_backend) or_return
	}
	desc := table.desc(plugin_ptr)
	desc_tree := layer_desc_to_json(&desc)
	defer mln_plugin_abi.layer_desc_json_destroy(&desc_tree)
	desc_json, abi_error := mln_plugin_abi.encode_json(&desc_tree)
	defer delete(desc_json)
	abi_err(abi_error) or_return
	reg := layer_reg_create(plugin, table, support.process_allocator())
	plugin = {}
	_ = host_client_register(host, .Register_Layer, desc_json[:], &reg.guest_registration) or_return
	return nil
}
