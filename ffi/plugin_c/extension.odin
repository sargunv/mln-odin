package mln_ffi_plugin_c

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:sync"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A parsed member value of a type that only the plugin knows. Crosses threads.
@(private)
Shared_Member_Value :: ^support.Arc_Erased

@(private = "file")
Stored_Member_Value :: struct {
	registration_id: u64,
	value:           Shared_Member_Value, // Strong.
}

@(private = "file")
stored_member_value_destroy :: proc(self: ^Stored_Member_Value) {
	support.arc_release(self.value)
	self^ = {}
}

@(private = "file")
member_values: struct {
	once:   sync.Once, // makes `values`, from `support.process_allocator()`
	mutex:  sync.RW_Mutex,
	values: map[u64]Stored_Member_Value, // guarded by mutex; Owned.
}

// The parsed member values the host holds handles to, by handle. The first use
// makes the map.
@(private = "file")
member_value_table :: proc() -> ^type_of(member_values) {
	sync.once_do(&member_values.once, proc() {
		member_values.values = make(map[u64]Stored_Member_Value, support.process_allocator())
	})
	return &member_values
}

// Stores `boxed`, of which it takes ownership, and returns its new handle.
@(private, require_results)
insert_member_value :: proc(registration_id: u64, boxed: support.Erased) -> (handle: u64) {
	handle = next_guest_handle()
	value := support.arc_erased_create(boxed, support.process_allocator())
	table := member_value_table()
	sync.guard(&table.mutex)
	table.values[handle] = Stored_Member_Value {
		registration_id = registration_id,
		value           = value,
	}
	return handle
}

// The value `value_ref` names, as a new strong reference (release it with
// `support.arc_release`), or nil when this module holds no such value.
@(private, require_results)
lookup_member_value :: proc(value_ref: mln_plugin_abi.Member_Value_Ref) -> Shared_Member_Value {
	if value_ref.registration_id == 0 || value_ref.value_handle == 0 {
		return nil
	}
	table := member_value_table()
	sync.shared_guard(&table.mutex)
	entry, found := table.values[value_ref.value_handle]
	// Another plugin module's handles count from the same start, so a handle
	// alone may name an unrelated value here; the host's `registration_id` is
	// unique.
	if !found || entry.registration_id != value_ref.registration_id {
		return nil
	}
	return support.arc_clone(entry.value)
}

// Does nothing for handle 0 or an unknown one. Releases the value after
// unlocking.
@(private)
remove_member_value :: proc(handle: u64) {
	if handle == 0 {
		return
	}
	table := member_value_table()
	removed: Stored_Member_Value
	{
		sync.guard(&table.mutex)
		_, removed = delete_key(&table.values, handle)
	}
	stored_member_value_destroy(&removed)
}

// Holds strong references to member values for as long as a context lives, so
// that `mln_plugin.evaluated_layer_member` and
// `mln_plugin.style_view_root_member`/`style_view_layer_member` can return
// pointers into them. Not thread-safe. Free it with
// `member_borrow_cache_destroy`.
@(private)
Member_Borrow_Cache :: struct {
	values: [dynamic]Shared_Member_Value, // Owned, each Strong.
}

@(private, require_results)
member_borrow_cache_make :: proc(allocator := context.allocator) -> Member_Borrow_Cache {
	return Member_Borrow_Cache{values = make([dynamic]Shared_Member_Value, allocator)}
}

@(private)
member_borrow_cache_destroy :: proc(self: ^Member_Borrow_Cache) {
	for value in self.values {
		support.arc_release(value)
	}
	delete(self.values)
	self^ = {}
}

// Takes ownership of one strong reference to `value`. The result borrows the
// value: it is valid until `self` is destroyed, however many values follow.
@(private, require_results)
member_borrow_cache_pin_and_borrow :: proc(self: ^Member_Borrow_Cache, value: Shared_Member_Value) -> any {
	append(&self.values, value)
	return support.erased_lend(value.erased)
}

// Compiled expressions

// A host's compiled expression, released with this box. Crosses threads.
@(private)
Abi_Compiled_Expr :: struct {
	compiled_expr_handle: mln_plugin.Compiled_Expr_Handle,
	host:                 Host_Client,
	handle:               u64,
	allocator:            runtime.Allocator, // the box's, which must be thread-safe
}

@(private = "file", rodata)
abi_compiled_expr_vtable := mln_plugin.Compiled_Expr_Handle_VTable {
	destroy = abi_compiled_expr_destroy,
}

// Takes over the host's `handle`. Returns memory from `allocator`.
@(private = "file", require_results)
abi_compiled_expr_create :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> ^mln_plugin.Compiled_Expr_Handle {
	self := new_clone(
		Abi_Compiled_Expr {
			compiled_expr_handle = {vtable = &abi_compiled_expr_vtable},
			host = host,
			handle = handle,
			allocator = allocator,
		},
		allocator,
	)
	return &self.compiled_expr_handle
}

// The `Abi_Compiled_Expr` that `handle` is the interface of; `ok` is false for
// another implementation's.
@(private, require_results)
as_abi_compiled_expr :: proc(handle: ^mln_plugin.Compiled_Expr_Handle) -> (expr: ^Abi_Compiled_Expr, ok: bool) {
	if handle == nil || handle.vtable != &abi_compiled_expr_vtable {
		return nil, false
	}
	return container_of(handle, Abi_Compiled_Expr, "compiled_expr_handle"), true
}

// Releases the host's expression, then frees the box.
@(private = "file")
abi_compiled_expr_destroy :: proc(handle: ^mln_plugin.Compiled_Expr_Handle) {
	self := container_of(handle, Abi_Compiled_Expr, "compiled_expr_handle")
	host_client_release_handle(self.host, .Compiled_Expr_Release, self.handle)
	free(self, self.allocator)
}

// The host's handle of `expr`, or 0 for a constant or another host's.
@(private, require_results)
downcast_compiled_expr :: proc(expr: ^mln_plugin.Compiled_Expr($T)) -> u64 {
	self, ok := as_abi_compiled_expr(mln_plugin.compiled_expr_handle(expr))
	return self.handle if ok else 0
}

// The expressions it compiles are from `context.allocator`, which must be
// thread-safe.
@(private = "file")
Abi_Expr_Compile_Cx :: struct {
	expr_compile_cx_backend: mln_plugin.Expr_Compile_Cx,
	host:                    Host_Client,
	handle:                  u64,
}

@(private = "file", rodata)
abi_expr_compile_cx_vtable := mln_plugin.Expr_Compile_Cx_VTable {
	compile_f32   = abi_expr_compile_cx_compile_f32,
	compile_color = abi_expr_compile_cx_compile_color,
	compile_vec2  = abi_expr_compile_cx_compile_vec2,
}

// The host's handle of the compiled `json_`, which the caller releases.
@(private = "file")
abi_expr_compile_cx_compile :: proc(
	self: ^Abi_Expr_Compile_Cx,
	kind: mln_plugin_abi.Compiled_Expr_Kind,
	json_: string,
) -> (
	handle: u64,
	err: mln_plugin.Error,
) {
	req := mln_plugin_abi.Expr_Compile_Req {
		kind = kind,
	}
	return host_client_call_wire_u64(self.host, .Expr_Compile, self.handle, &req, transmute([]u8)json_)
}

@(private = "file")
abi_expr_compile_cx_compile_f32 :: proc(
	backend: ^mln_plugin.Expr_Compile_Cx,
	json_: string,
) -> (
	expr: mln_plugin.Compiled_Expr(f32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Expr_Compile_Cx, "expr_compile_cx_backend")
	handle := abi_expr_compile_cx_compile(self, .F32, json_) or_return
	return mln_plugin.compiled_expr_from_handle(f32, abi_compiled_expr_create(self.host, handle)), nil
}

@(private = "file")
abi_expr_compile_cx_compile_color :: proc(
	backend: ^mln_plugin.Expr_Compile_Cx,
	json_: string,
) -> (
	expr: mln_plugin.Compiled_Expr(mln_plugin.Color),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Expr_Compile_Cx, "expr_compile_cx_backend")
	handle := abi_expr_compile_cx_compile(self, .Color, json_) or_return
	return mln_plugin.compiled_expr_from_handle(mln_plugin.Color, abi_compiled_expr_create(self.host, handle)), nil
}

@(private = "file")
abi_expr_compile_cx_compile_vec2 :: proc(
	backend: ^mln_plugin.Expr_Compile_Cx,
	json_: string,
) -> (
	expr: mln_plugin.Compiled_Expr([2]f32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Expr_Compile_Cx, "expr_compile_cx_backend")
	handle := abi_expr_compile_cx_compile(self, .Vec2, json_) or_return
	return mln_plugin.compiled_expr_from_handle([2]f32, abi_compiled_expr_create(self.host, handle)), nil
}

// Style extension members

// A registered style member, its type erased. Crosses threads.
@(private = "file")
Member_Reg :: struct {
	using arc:          support.Arc,
	guest_registration: Guest_Registration,
	member:             support.Erased, // Owned.
	// `member`'s procs, called with `member.ptr`. Borrowed: valid while
	// `member` lives.
	table:              ^mln_plugin.Style_Member_Type(struct {}),
}

@(private = "file", rodata)
member_reg_vtable := Guest_Registration_VTable {
	invoke = member_reg_invoke,
}

@(private = "file")
member_reg_destroy :: proc(self: ^Member_Reg) {
	support.erased_destroy(&self.member)
}

@(private = "file")
member_reg_invoke :: proc(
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
	self := container_of(self, Member_Reg, "guest_registration")
	#partial switch op {
	case .Member_Parse:
		req, abi_error := mln_plugin_abi.member_parse_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		if _, valid := support.utf8_validate(payload); !valid {
			return {}, mln_plugin.error_invalid_argument("member JSON is not valid UTF-8")
		}
		backend := Abi_Expr_Compile_Cx {
			expr_compile_cx_backend = {vtable = &abi_expr_compile_cx_vtable},
			host = host,
			handle = req.compile_cx,
		}
		parsed := self.table.parse(
			(^struct{})(self.member.ptr),
			string(payload),
			&backend.expr_compile_cx_backend,
			support.process_allocator(),
		) or_return
		bytes_ := mln_plugin_abi.encode_u64(insert_member_value(handle, parsed))
		return {reply = slice.clone_to_dynamic(bytes_[:])}, nil
	case .Member_Destroy_Value:
		remove_member_value(handle)
		return {}, nil
	case:
		return {}, mln_plugin.error_unsupported("unsupported guest opcode for StyleMember")
	}
}

// Registers the style member `table` describes with the host. Takes ownership
// of `member` on every path: the registration, from
// `support.process_allocator()`, destroys it with its last reference.
@(private)
register_member :: proc(
	host: Host_Client,
	member: support.Erased,
	table: ^mln_plugin.Style_Member_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	member := member
	defer support.erased_destroy(&member)
	member_ptr := (^struct{})(member.ptr)
	desc := mln_plugin_abi.Member_Desc_Json {
		name  = table.name, // Borrowed: valid as long as `table`.
		place = member_place_to_json(table.place(member_ptr)),
	}
	desc_json, abi_error := mln_plugin_abi.encode_json(&desc)
	defer delete(desc_json)
	abi_err(abi_error) or_return
	reg := support.arc_create(
		Member_Reg{member = member, table = table},
		member_reg_destroy,
		support.process_allocator(),
	)
	member = {}
	reg.guest_registration = {
		owner  = &reg.arc,
		vtable = &member_reg_vtable,
	}
	_ = host_client_register(host, .Register_Member, desc_json[:], &reg.guest_registration) or_return
	return nil
}

// Style view

// Free it with `abi_style_view_destroy`.
@(private = "file")
Abi_Style_View :: struct {
	style_view_backend: mln_plugin.Style_View,
	host:               Host_Client,
	handle:             u64,
	layers:             [dynamic]mln_plugin_abi.Style_View_Layer_Info, // Owned.
	members:            Member_Borrow_Cache, // Owned.
	allocator:          runtime.Allocator, // of `layers` and its strings
}

@(private = "file", rodata)
abi_style_view_vtable := mln_plugin.Style_View_VTable {
	root_member_any    = abi_style_view_root_member_any,
	layer_count        = abi_style_view_layer_count,
	layer_id           = abi_style_view_layer_id,
	layer_type         = abi_style_view_layer_type,
	layer_source       = abi_style_view_layer_source,
	layer_source_layer = abi_style_view_layer_source_layer,
	layer_visible      = abi_style_view_layer_visible,
	layer_zoom_range   = abi_style_view_layer_zoom_range,
	layer_member_any   = abi_style_view_layer_member_any,
}

// Reads the layers' metadata from the host; when the host does not answer that
// call, their ids alone, or no layers.
@(private = "file", require_results)
abi_style_view_make :: proc(host: Host_Client, handle: u64, allocator := context.allocator) -> Abi_Style_View {
	layers, payload, err := host_client_call_wire_no_req(
		host,
		[dynamic]mln_plugin_abi.Style_View_Layer_Info,
		.Style_View_Layer_Infos,
		handle,
		allocator,
	)
	delete(payload)
	if err != nil {
		style_view_layer_infos_destroy(&layers, allocator)
		layers = abi_style_view_layers_from_ids(host, handle, allocator)
	}
	return Abi_Style_View {
		style_view_backend = {vtable = &abi_style_view_vtable},
		host = host,
		handle = handle,
		layers = layers,
		members = member_borrow_cache_make(allocator),
		allocator = allocator,
	}
}

// The layers' ids alone, for a host that does not answer
// `.Style_View_Layer_Infos`, or no layers. Returns memory from `allocator`; free
// it with `style_view_layer_infos_destroy`.
@(private = "file", require_results)
abi_style_view_layers_from_ids :: proc(
	host: Host_Client,
	handle: u64,
	allocator: runtime.Allocator,
) -> [dynamic]mln_plugin_abi.Style_View_Layer_Info {
	ids, payload, err := host_client_call_wire_no_req(host, [dynamic]string, .Style_View_Layers, handle, allocator)
	defer delete(ids)
	delete(payload)
	if err != nil {
		for id in ids {
			delete(id, allocator)
		}
		return make([dynamic]mln_plugin_abi.Style_View_Layer_Info, allocator)
	}
	layers := make([dynamic]mln_plugin_abi.Style_View_Layer_Info, 0, len(ids), allocator)
	for id in ids {
		append(&layers, mln_plugin_abi.Style_View_Layer_Info{id = id, visible = true, min_zoom = 0.0, max_zoom = 24.0})
	}
	return layers
}

// Frees the list and its strings, which are from `allocator`.
@(private = "file")
style_view_layer_infos_destroy :: proc(
	layers: ^[dynamic]mln_plugin_abi.Style_View_Layer_Info,
	allocator: runtime.Allocator,
) {
	support.destroy_all(layers[:], mln_plugin_abi.style_view_layer_info_destroy, allocator)
	delete(layers^)
	layers^ = {}
}

// False when `index` is out of range. The result borrows `backend`.
@(private = "file", require_results)
abi_style_view_layer :: proc(
	backend: ^mln_plugin.Style_View,
	index: int,
) -> (
	layer: ^mln_plugin_abi.Style_View_Layer_Info,
	ok: bool,
) {
	self := container_of(backend, Abi_Style_View, "style_view_backend")
	if index < 0 || index >= len(self.layers) {
		return nil, false
	}
	return &self.layers[index], true
}

// Looks a member value up with `op` and pins it. The result borrows `self`;
// `any{}` for none.
@(private = "file", require_results)
abi_style_view_member_any :: proc(self: ^Abi_Style_View, op: mln_plugin_abi.Host_Op, req: ^$Req) -> any {
	reply, payload, err := host_client_call_wire(
		self.host,
		mln_plugin_abi.Optional_Member_Value_Reply,
		op,
		self.handle,
		req,
		nil,
		support.heap_allocator(),
	)
	delete(payload)
	if err != nil {
		return {}
	}
	value_ref, ok := reply.value.?
	if !ok {
		return {}
	}
	val := lookup_member_value(value_ref)
	if val == nil {
		return {}
	}
	return member_borrow_cache_pin_and_borrow(&self.members, val)
}

@(private = "file")
abi_style_view_destroy :: proc(self: ^Abi_Style_View) {
	style_view_layer_infos_destroy(&self.layers, self.allocator)
	member_borrow_cache_destroy(&self.members)
	self^ = {}
}

// The result borrows `backend`.
@(private = "file")
abi_style_view_root_member_any :: proc(backend: ^mln_plugin.Style_View, name: string) -> any {
	self := container_of(backend, Abi_Style_View, "style_view_backend")
	req := mln_plugin_abi.Name_Req {
		name = name, // Borrowed for the call.
	}
	return abi_style_view_member_any(self, .Style_View_Root_Member, &req)
}

@(private = "file")
abi_style_view_layer_count :: proc(backend: ^mln_plugin.Style_View) -> int {
	return len(container_of(backend, Abi_Style_View, "style_view_backend").layers)
}

// The result borrows `backend`.
@(private = "file")
abi_style_view_layer_id :: proc(backend: ^mln_plugin.Style_View, index: int) -> (id: string, ok: bool) {
	layer := abi_style_view_layer(backend, index) or_return
	return layer.id, true
}

// The result borrows `backend`.
@(private = "file")
abi_style_view_layer_type :: proc(backend: ^mln_plugin.Style_View, index: int) -> (layer_type: string, ok: bool) {
	layer := abi_style_view_layer(backend, index) or_return
	return layer.layer_type, true
}

// The result borrows `backend`.
@(private = "file")
abi_style_view_layer_source :: proc(backend: ^mln_plugin.Style_View, index: int) -> (source: string, ok: bool) {
	layer := abi_style_view_layer(backend, index) or_return
	return layer.source.?
}

// The result borrows `backend`.
@(private = "file")
abi_style_view_layer_source_layer :: proc(
	backend: ^mln_plugin.Style_View,
	index: int,
) -> (
	source_layer: string,
	ok: bool,
) {
	layer := abi_style_view_layer(backend, index) or_return
	return layer.source_layer.?
}

@(private = "file")
abi_style_view_layer_visible :: proc(backend: ^mln_plugin.Style_View, index: int) -> bool {
	layer, ok := abi_style_view_layer(backend, index)
	return ok && layer.visible
}

@(private = "file")
abi_style_view_layer_zoom_range :: proc(
	backend: ^mln_plugin.Style_View,
	index: int,
) -> (
	min_zoom: f32,
	max_zoom: f32,
	ok: bool,
) {
	layer := abi_style_view_layer(backend, index) or_return
	return layer.min_zoom, layer.max_zoom, true
}

// The result borrows `backend`.
@(private = "file")
abi_style_view_layer_member_any :: proc(backend: ^mln_plugin.Style_View, index: int, name: string) -> any {
	self := container_of(backend, Abi_Style_View, "style_view_backend")
	layer_index, fits := support.try_int_cast(u32, index)
	if !fits {
		return {}
	}
	req := mln_plugin_abi.Style_View_Layer_Member_Req {
		layer_index = layer_index,
		name        = name, // Borrowed for the call.
	}
	return abi_style_view_member_any(self, .Style_View_Layer_Member, &req)
}

// Feature transforms

@(private = "file")
Abi_Transform_Plan :: struct {
	transform_plan_backend: mln_plugin.Transform_Plan,
	host:                   Host_Client,
	handle:                 u64,
}

@(private = "file", rodata)
abi_transform_plan_vtable := mln_plugin.Transform_Plan_VTable {
	attach = abi_transform_plan_attach,
}

// The result borrows the strings of `aux`.
@(private = "file", require_results)
transform_aux_to_wire :: proc(aux: mln_plugin.Transform_Aux) -> mln_plugin_abi.Wire_Transform_Aux {
	switch a in aux {
	case mln_plugin.Transform_Aux_None:
		return mln_plugin_abi.Wire_Transform_Aux_None{}
	case string:
		return a
	case mln_plugin.Transform_Aux_Source:
		return mln_plugin_abi.Wire_Transform_Aux_Source{source = a.source, source_layer = a.source_layer}
	}
	return {}
}

@(private = "file")
abi_transform_plan_attach :: proc(
	backend: ^mln_plugin.Transform_Plan,
	target_layer: string,
	aux: mln_plugin.Transform_Aux,
	config: []u8,
	empty_aux: mln_plugin.Empty_Aux,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Transform_Plan, "transform_plan_backend")
	// The message's strings are borrowed for the call.
	req := mln_plugin_abi.Transform_Plan_Attach_Req {
		target_layer = target_layer,
		aux          = transform_aux_to_wire(aux),
		empty_aux    = .Run if empty_aux == .Run else .Pass_Through,
	}
	payload := host_client_call_wire_no_reply(
		self.host,
		.Transform_Plan_Attach,
		self.handle,
		&req,
		config,
		support.heap_allocator(),
	) or_return
	delete(payload)
	return nil
}

// Takes ownership of `info`, whose id the result keeps.
@(private = "file", require_results)
transform_feature_info_from_wire :: proc(
	info: mln_plugin_abi.Wire_Transform_Feature_Info,
) -> mln_plugin.Transform_Feature_Info {
	result := mln_plugin.Transform_Feature_Info {
		feature_index = int(info.feature_index),
		feature_type  = feature_type_from_wire(info.feature_type),
		ring_count    = int(info.ring_count),
		bounds        = info.bounds,
	}
	if id, ok := info.id.?; ok {
		result.id = feature_id_from_wire(id)
	}
	return result
}

// Free it with `abi_transform_cx_destroy`.
@(private = "file")
Abi_Transform_Cx :: struct {
	feature_transform_cx_backend: mln_plugin.Feature_Transform_Cx,
	host:                         Host_Client,
	handle:                       u64,
	tile_id:                      mln_plugin.Tile_Id,
	zoom:                         f64,
	feature_count:                int,
	aux_feature_count:            int,
	config:                       [dynamic]u8, // Owned.
}

@(private = "file", rodata)
abi_transform_cx_vtable := mln_plugin.Feature_Transform_Cx_VTable {
	tile_id           = abi_transform_cx_tile_id,
	zoom              = abi_transform_cx_zoom,
	config            = abi_transform_cx_config,
	feature_count     = abi_transform_cx_feature_count,
	load_feature      = abi_transform_cx_load_feature,
	feature_ring      = abi_transform_cx_feature_ring,
	aux_feature_count = abi_transform_cx_aux_feature_count,
	load_aux_feature  = abi_transform_cx_load_aux_feature,
	aux_feature_ring  = abi_transform_cx_aux_feature_ring,
}

@(private = "file")
abi_transform_cx_make :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> (
	cx: Abi_Transform_Cx,
	err: mln_plugin.Error,
) {
	info, config := host_client_call_wire_no_req(
		host,
		mln_plugin_abi.Transform_Cx_Info_Reply,
		.Transform_Cx_Info,
		handle,
		allocator,
	) or_return
	return Abi_Transform_Cx {
			feature_transform_cx_backend = {vtable = &abi_transform_cx_vtable},
			host = host,
			handle = handle,
			tile_id = tile_id_from_wire(info.tile_id),
			zoom = info.zoom,
			feature_count = int(info.feature_count),
			aux_feature_count = int(info.aux_feature_count),
			config = config,
		},
		nil
}

@(private = "file")
abi_transform_cx_destroy :: proc(self: ^Abi_Transform_Cx) {
	delete(self.config)
	self^ = {}
}

// The ring lives in temp memory. `ok` is false when the host has no such ring;
// an empty ring is one.
@(private = "file")
abi_transform_cx_read_ring :: proc(
	self: ^Abi_Transform_Cx,
	op: mln_plugin_abi.Host_Op,
	ring_index: int,
) -> (
	ring: [][2]i16,
	ok: bool,
) {
	req := mln_plugin_abi.U32_Req {
		value = support.try_int_cast(u32, ring_index) or_return,
	}
	payload, err := host_client_call_wire_no_reply(self.host, op, self.handle, &req, nil, support.heap_allocator())
	if err != nil {
		return nil, false
	}
	defer delete(payload)
	pairs, abi_error := mln_plugin_abi.decode_i16_pairs(payload[:], context.temp_allocator)
	if abi_error != nil {
		return nil, false
	}
	return pairs[:], true
}

@(private = "file")
abi_transform_cx_tile_id :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> mln_plugin.Tile_Id {
	return container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend").tile_id
}

@(private = "file")
abi_transform_cx_zoom :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> f64 {
	return container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend").zoom
}

// The result borrows `backend`.
@(private = "file")
abi_transform_cx_config :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> []u8 {
	return container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend").config[:]
}

@(private = "file")
abi_transform_cx_feature_count :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> int {
	return container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend").feature_count
}

// Loads the feature at `index` with `op`. Returns memory from `allocator`; free
// with `mln_plugin.transform_feature_info_destroy`.
@(private = "file")
abi_transform_cx_load_feature_info :: proc(
	self: ^Abi_Transform_Cx,
	op: mln_plugin_abi.Host_Op,
	index: u32,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Transform_Feature_Info,
	err: mln_plugin.Error,
) {
	// A host call's reply can't be in temp memory, where the plugin may want it.
	reply_allocator := allocator if allocator != context.temp_allocator else support.heap_allocator()
	req := mln_plugin_abi.U32_Req {
		value = index,
	}
	reply, payload, call_err := host_client_call_wire(
		self.host,
		mln_plugin_abi.Wire_Transform_Feature_Info,
		op,
		self.handle,
		&req,
		nil,
		reply_allocator,
	)
	delete(payload)
	if call_err != nil {
		mln_plugin_abi.wire_transform_feature_info_destroy(&reply, reply_allocator)
		return {}, call_err
	}
	info = transform_feature_info_from_wire(reply)
	if reply_allocator != allocator {
		moved := mln_plugin.transform_feature_info_clone(&info, allocator)
		mln_plugin.transform_feature_info_destroy(&info, reply_allocator)
		return moved, nil
	}
	return info, nil
}

// Returns memory from `allocator`; free with
// `mln_plugin.transform_feature_info_destroy`.
@(private = "file")
abi_transform_cx_load_feature :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	index: int,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Transform_Feature_Info,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend")
	value, fits := support.try_int_cast(u32, index)
	if !fits {
		return {}, mln_plugin.error_invalid_argument("feature index exceeds u32::MAX")
	}
	return abi_transform_cx_load_feature_info(self, .Transform_Cx_Load_Feature, value, allocator)
}

@(private = "file")
abi_transform_cx_feature_ring :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	ring_index: int,
) -> (
	ring: [][2]i16,
	ok: bool,
) {
	self := container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend")
	return abi_transform_cx_read_ring(self, .Transform_Cx_Feature_Ring, ring_index)
}

@(private = "file")
abi_transform_cx_aux_feature_count :: proc(backend: ^mln_plugin.Feature_Transform_Cx) -> int {
	return container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend").aux_feature_count
}

// Returns memory from `allocator`; free with
// `mln_plugin.transform_feature_info_destroy`.
@(private = "file")
abi_transform_cx_load_aux_feature :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	index: int,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Transform_Feature_Info,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend")
	value, fits := support.try_int_cast(u32, index)
	if !fits {
		return {}, mln_plugin.error_invalid_argument("aux feature index exceeds u32::MAX")
	}
	return abi_transform_cx_load_feature_info(self, .Transform_Cx_Load_Aux_Feature, value, allocator)
}

@(private = "file")
abi_transform_cx_aux_feature_ring :: proc(
	backend: ^mln_plugin.Feature_Transform_Cx,
	ring_index: int,
) -> (
	ring: [][2]i16,
	ok: bool,
) {
	self := container_of(backend, Abi_Transform_Cx, "feature_transform_cx_backend")
	return abi_transform_cx_read_ring(self, .Transform_Cx_Aux_Feature_Ring, ring_index)
}

@(private = "file")
Abi_Transform_Builder :: struct {
	feature_transform_builder_backend: mln_plugin.Feature_Transform_Builder,
	host:                              Host_Client,
	handle:                            u64,
}

@(private = "file", rodata)
abi_transform_builder_vtable := mln_plugin.Feature_Transform_Builder_VTable {
	drop_feature     = abi_transform_builder_drop_feature,
	replace_geometry = abi_transform_builder_replace_geometry,
}

@(private = "file")
abi_transform_builder_drop_feature :: proc(
	backend: ^mln_plugin.Feature_Transform_Builder,
	index: int,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Transform_Builder, "feature_transform_builder_backend")
	value, fits := support.try_int_cast(u32, index)
	if !fits {
		return mln_plugin.error_invalid_argument("feature index exceeds u32::MAX")
	}
	req := mln_plugin_abi.U32_Req {
		value = value,
	}
	payload := host_client_call_wire_no_reply(
		self.host,
		.Transform_Builder_Drop_Feature,
		self.handle,
		&req,
		nil,
		support.heap_allocator(),
	) or_return
	delete(payload)
	return nil
}

@(private = "file")
abi_transform_builder_replace_geometry :: proc(
	backend: ^mln_plugin.Feature_Transform_Builder,
	index: int,
	feature_type: mln_plugin.Feature_Type,
	rings: [][][2]i16,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Transform_Builder, "feature_transform_builder_backend")
	feature_index, index_fits := support.try_int_cast(u32, index)
	if !index_fits {
		return mln_plugin.error_invalid_argument("feature index exceeds u32::MAX")
	}
	ring_lengths := make([dynamic]u32, 0, len(rings))
	defer delete(ring_lengths)
	total_points := 0
	for ring in rings {
		length, length_fits := support.try_int_cast(u32, len(ring))
		if !length_fits {
			return mln_plugin.error_invalid_argument("ring length exceeds u32::MAX")
		}
		append(&ring_lengths, length)
		total_points = intrinsics.saturating_add(total_points, len(ring))
	}
	pairs := make([dynamic][2]i16, 0, total_points)
	defer delete(pairs)
	for ring in rings {
		append(&pairs, ..ring)
	}
	payload := mln_plugin_abi.encode_i16_pairs(pairs[:])
	defer delete(payload)
	req := mln_plugin_abi.Transform_Builder_Replace_Geometry_Req {
		feature_index = feature_index,
		feature_type  = feature_type_to_wire(feature_type),
		ring_lengths  = ring_lengths, // Borrowed for the call.
	}
	reply_payload := host_client_call_wire_no_reply(
		self.host,
		.Transform_Builder_Replace_Geometry,
		self.handle,
		&req,
		payload[:],
		support.heap_allocator(),
	) or_return
	delete(reply_payload)
	return nil
}

// A registered feature transform, its type erased. Crosses threads.
@(private = "file")
Feature_Transform_Reg :: struct {
	using arc:          support.Arc,
	guest_registration: Guest_Registration,
	transform:          support.Erased, // Owned.
	// `transform`'s procs, called with `transform.ptr`. Borrowed: valid while
	// `transform` lives.
	table:              ^mln_plugin.Feature_Transform_Type(struct {}),
}

@(private = "file", rodata)
feature_transform_reg_vtable := Guest_Registration_VTable {
	invoke = feature_transform_reg_invoke,
}

@(private = "file")
feature_transform_reg_destroy :: proc(self: ^Feature_Transform_Reg) {
	support.erased_destroy(&self.transform)
}

@(private = "file")
feature_transform_reg_invoke :: proc(
	self: ^Guest_Registration,
	host: Host_Client,
	op: mln_plugin_abi.Guest_Op,
	_handle: u64,
	request: []u8,
	_payload: []u8,
) -> (
	reply: Guest_Reply,
	err: mln_plugin.Error,
) {
	self := container_of(self, Feature_Transform_Reg, "guest_registration")
	transform := (^struct{})(self.transform.ptr)
	#partial switch op {
	case .Feature_Transform_Plan:
		req, abi_error := mln_plugin_abi.feature_transform_plan_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		style_backend := abi_style_view_make(host, req.style_view)
		defer abi_style_view_destroy(&style_backend)
		plan_backend := Abi_Transform_Plan {
			transform_plan_backend = {vtable = &abi_transform_plan_vtable},
			host = host,
			handle = req.plan,
		}
		self.table.plan(transform, &style_backend.style_view_backend, &plan_backend.transform_plan_backend)
		return {}, nil
	case .Feature_Transform_Run:
		req, abi_error := mln_plugin_abi.feature_transform_run_req_pod_from_bytes(request)
		abi_err(abi_error) or_return
		cx_backend := abi_transform_cx_make(host, req.cx) or_return
		defer abi_transform_cx_destroy(&cx_backend)
		builder_backend := Abi_Transform_Builder {
			feature_transform_builder_backend = {vtable = &abi_transform_builder_vtable},
			host = host,
			handle = req.builder,
		}
		self.table.transform(
			transform,
			&cx_backend.feature_transform_cx_backend,
			&builder_backend.feature_transform_builder_backend,
		) or_return
		return {}, nil
	case:
		return {}, mln_plugin.error_unsupported("unsupported guest opcode for FeatureTransform")
	}
}

// Registers the feature transform `table` describes with the host. Takes
// ownership of `transform` on every path: the registration, from
// `support.process_allocator()`, destroys it with its last reference.
@(private)
register_feature_transform :: proc(
	host: Host_Client,
	transform: support.Erased,
	table: ^mln_plugin.Feature_Transform_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	transform := transform
	defer support.erased_destroy(&transform)
	if table.name == "" {
		return mln_plugin.error_invalid_argument("feature transform name must not be empty")
	}
	desc := mln_plugin_abi.Feature_Transform_Desc_Json {
		name = table.name, // Borrowed: valid as long as `table`.
	}
	desc_json, abi_error := mln_plugin_abi.encode_json(&desc)
	defer delete(desc_json)
	abi_err(abi_error) or_return
	reg := support.arc_create(
		Feature_Transform_Reg{transform = transform, table = table},
		feature_transform_reg_destroy,
		support.process_allocator(),
	)
	transform = {}
	reg.guest_registration = {
		owner  = &reg.arc,
		vtable = &feature_transform_reg_vtable,
	}
	_ = host_client_register(host, .Register_Feature_Transform, desc_json[:], &reg.guest_registration) or_return
	return nil
}
