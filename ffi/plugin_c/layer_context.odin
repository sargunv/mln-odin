package mln_ffi_plugin_c

// What a host lends to a callback, as the SDK's interfaces over the
// memory-isolated Plugin ABI: contexts, tiles, the resource allocator and the draw
// queues.
//
// A callback of layer.odin builds each context on its stack and lends its
// interface (`&cx.<x>_backend`) to the plugin. So a context must not move while a
// view of it lives, and is used on the callback's thread alone: what it asks the
// host once it keeps without a lock. The vtables are private to this file, so
// other files build the contexts with the `abi_<x>_make` procs.

import "base:runtime"
import "core:slice"
import "core:strings"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import mln_wire "mln:wire"

// Host calls whose reply a caller reads alone, or not at all

// The host's reply to `req`, its payload dropped. What `reply` owns is from
// `host_call_allocator(allocator)`; the caller frees it whatever `err` is.
@(private)
host_call_value :: proc(
	host: Host_Client,
	$Rep: typeid,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	req: ^$Req,
	payload: []u8,
	allocator := context.allocator,
) -> (
	reply: Rep,
	err: mln_plugin.Error,
) {
	reply_payload: [dynamic]u8
	reply, reply_payload, err = host_client_call_wire(host, Rep, op, handle, req, payload, allocator)
	delete(reply_payload)
	return reply, err
}

// `host_call_value` with no request and no payload.
@(private)
host_call_value_no_req :: proc(
	host: Host_Client,
	$Rep: typeid,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	allocator := context.allocator,
) -> (
	reply: Rep,
	err: mln_plugin.Error,
) {
	reply_payload: [dynamic]u8
	reply, reply_payload, err = host_client_call_wire_no_req(host, Rep, op, handle, allocator)
	delete(reply_payload)
	return reply, err
}

// Sends `req` and drops the host's reply.
@(private)
host_call_wire :: proc(
	host: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	req: ^$Req,
	payload: []u8,
) -> (
	err: mln_plugin.Error,
) {
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	abi_err(mln_plugin_abi.encode_wire_into(req, (^[dynamic]u8)(&req_buf))) or_return
	return host_client_call_ignoring_reply(host, op, handle, req_buf[:], payload)
}

// The handle in the host's optional reply to `req`; 0 when it has none or does
// not answer.
@(private = "file")
host_call_optional_handle :: proc(
	host: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	req: ^$Req,
	payload: []u8,
) -> u64 {
	handle_opt, err := host_call_value(host, Maybe(u64), op, handle, req, payload)
	return handle_opt.? or_else 0 if err == nil else 0
}

// The host's loaded resource at `value`, a draw resource's index or a paint
// slot; nil when it has none or does not answer. Its handle is from
// `context.allocator`, which must be thread-safe.
@(private = "file")
host_call_loaded_resource :: proc(
	host: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	value: u32,
) -> ^mln_plugin.Loaded_Resource {
	req := mln_plugin_abi.U32_Req {
		value = value,
	}
	meta_opt, err := host_call_value(host, Maybe(mln_plugin_abi.Loaded_Resource_Meta), op, handle, &req, nil)
	if err != nil {
		return nil
	}
	if meta, ok := meta_opt.?; ok {
		return abi_loaded_resource_from_meta(host, meta)
	}
	return nil
}

// The `T` alternative of `reply`, else an error that names the method `what`.
// Takes ownership of `reply`, which is from `host_call_allocator(allocator)`: a
// `T` that owns memory moves to the caller.
@(private)
property_value_reply_as :: proc(
	$T: typeid,
	reply: mln_plugin_abi.Property_Value_Reply,
	what: string,
	allocator := context.allocator,
) -> (
	value: T,
	err: mln_plugin.Error,
) {
	reply := reply
	if v, ok := reply.(T); ok {
		return v, nil
	}
	mln_plugin_abi.property_value_reply_destroy(&reply, host_call_allocator(allocator))
	return {}, mln_plugin.error_nativef("unexpected reply type for %s", what)
}

// The host's `Property_Value_Reply` to `req`. Returns memory from
// `host_call_allocator(allocator)`; free the reply with
// `mln_plugin_abi.property_value_reply_destroy`.
@(private)
host_call_property_value :: proc(
	host: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	req: ^$Req,
	payload: []u8,
	allocator := context.allocator,
) -> (
	reply: mln_plugin_abi.Property_Value_Reply,
	err: mln_plugin.Error,
) {
	reply, err = host_call_value(host, mln_plugin_abi.Property_Value_Reply, op, handle, req, payload, allocator)
	if err != nil {
		mln_plugin_abi.property_value_reply_destroy(&reply, host_call_allocator(allocator))
		return {}, err
	}
	return reply, nil
}

// The current feature's ring at `index`, in temp memory. nil when the feature
// has none or the host does not answer, not nil when the ring is empty.
@(private)
host_call_feature_ring :: proc(host: Host_Client, op: mln_plugin_abi.Host_Op, handle: u64, index: int) -> [][2]i16 {
	Ring :: struct {
		// `decode` can't leave the points in temp memory.
		payload: mln_plugin_abi.Scratch_Buf, // Owned.
		present: bool,
	}
	idx, fits := support.try_int_cast(u32, index)
	if !fits {
		return nil
	}
	req := mln_plugin_abi.U32_Req {
		value = idx,
	}
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	if mln_plugin_abi.encode_wire_into(&req, (^[dynamic]u8)(&req_buf)) != nil {
		return nil
	}
	ring := Ring {
		payload = mln_plugin_abi.scratch_buf_take(),
	}
	defer mln_plugin_abi.scratch_buf_destroy(&ring.payload)
	err := host_client_call_with(
		host,
		op,
		handle,
		req_buf[:],
		nil,
		proc(reply, payload: []u8, out: ^Ring) -> mln_plugin.Error {
			present, abi_error := mln_plugin_abi.decode_wire(mln_plugin_abi.Bool_Reply, reply)
			abi_err(abi_error) or_return
			out.present = present.value
			append(&out.payload, ..payload)
			return nil
		},
		&ring,
	)
	if err != nil || !ring.present {
		return nil
	}
	points, abi_error := mln_plugin_abi.decode_i16_pairs(ring.payload[:], context.temp_allocator)
	if abi_error != nil {
		return nil
	}
	if len(points) == 0 {
		// Room for one point, so that the empty ring isn't nil.
		return make([][2]i16, 1, context.temp_allocator)[:0]
	}
	return points[:]
}

// `value` as the host takes it, or an error that says which argument is too
// large.
@(private = "file")
u32_argument :: proc(value: int, $name: string) -> (argument: u32, err: mln_plugin.Error) {
	fits: bool
	argument, fits = support.try_int_cast(u32, value)
	if !fits {
		return 0, mln_plugin.error_invalid_argument(name + " exceeds u32::MAX")
	}
	return argument, nil
}

// The view of the tile at `index` of `tiles`, which it borrows.
@(private = "file")
tile_at :: proc(tiles: []Abi_Tile, index: int) -> ^mln_plugin.Tile {
	if index < 0 || index >= len(tiles) {
		return nil
	}
	return &tiles[index].tile_backend
}

// What a borrowed empty buffer points at, since an empty `[dynamic]u8` is nil.
@(private = "file")
empty_bytes: [1]u8

// Evaluated layer and evaluate context

// Free it with `abi_evaluated_layer_destroy`.
@(private)
Abi_Evaluated_Layer :: struct {
	evaluated_layer_backend: mln_plugin.Evaluated_Layer,
	host:                    Host_Client,
	handle:                  u64, // Borrowed: valid until the host's call returns.
	id:                      Maybe(string), // Owned. nil until the first use asks the host.
	// The strings that `paint_str` lent, by slot. Owned, with the strings, from
	// its allocator.
	paint_strings:           map[u32]string,
	members:                 Member_Borrow_Cache, // Owned.
	allocator:               runtime.Allocator, // of `id`
}

@(private = "file", rodata)
abi_evaluated_layer_vtable := mln_plugin.Evaluated_Layer_VTable {
	id                         = abi_evaluated_layer_id,
	paint_is_constant          = abi_evaluated_layer_paint_is_constant,
	paint_f32                  = abi_evaluated_layer_paint_f32,
	paint_f32_constant_or      = abi_evaluated_layer_paint_f32_constant_or,
	paint_bool                 = abi_evaluated_layer_paint_bool,
	paint_color                = abi_evaluated_layer_paint_color,
	paint_color_constant_or    = abi_evaluated_layer_paint_color_constant_or,
	paint_vec2                 = abi_evaluated_layer_paint_vec2,
	paint_lat_lng              = abi_evaluated_layer_paint_lat_lng,
	paint_rotation_degrees     = abi_evaluated_layer_paint_rotation_degrees,
	paint_str                  = abi_evaluated_layer_paint_str,
	paint_enum                 = abi_evaluated_layer_paint_enum,
	paint_map_keys             = abi_evaluated_layer_paint_map_keys,
	paint_map_is_constant      = abi_evaluated_layer_paint_map_is_constant,
	paint_map_f32              = abi_evaluated_layer_paint_map_f32,
	paint_map_bool             = abi_evaluated_layer_paint_map_bool,
	paint_map_color            = abi_evaluated_layer_paint_map_color,
	paint_map_vec2             = abi_evaluated_layer_paint_map_vec2,
	paint_map_lat_lng          = abi_evaluated_layer_paint_map_lat_lng,
	paint_map_rotation_degrees = abi_evaluated_layer_paint_map_rotation_degrees,
	paint_map_string           = abi_evaluated_layer_paint_map_string,
	paint_map_enum             = abi_evaluated_layer_paint_map_enum,
	member_any                 = abi_evaluated_layer_member_any,
	as_any                     = abi_evaluated_layer_as_any,
}

@(private, require_results)
abi_evaluated_layer_make :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> Abi_Evaluated_Layer {
	return {
		evaluated_layer_backend = {vtable = &abi_evaluated_layer_vtable},
		host = host,
		handle = handle,
		paint_strings = make(map[u32]string, allocator),
		members = member_borrow_cache_make(allocator),
		allocator = allocator,
	}
}

// Frees the strings it lent and releases the member values it pinned.
@(private)
abi_evaluated_layer_destroy :: proc(self: ^Abi_Evaluated_Layer) {
	delete(self.id.? or_else "", self.allocator)
	for _, text in self.paint_strings {
		delete(text, self.allocator)
	}
	delete(self.paint_strings)
	member_borrow_cache_destroy(&self.members)
	self^ = {}
}

// Asks for the paint property at `slot`, or, with a `key`, for that entry of a map
// property. Returns memory from `host_call_allocator(allocator)`; free the reply
// with `mln_plugin_abi.property_value_reply_destroy`.
@(private = "file")
abi_evaluated_layer_query_paint :: proc(
	self: ^Abi_Evaluated_Layer,
	slot: u32,
	query: mln_plugin_abi.Evaluated_Paint_Query,
	key := "",
	allocator := context.allocator,
) -> (
	reply: mln_plugin_abi.Property_Value_Reply,
	err: mln_plugin.Error,
) {
	req := mln_plugin_abi.Evaluated_Paint_Req {
		slot  = slot,
		query = query,
	}
	return host_call_property_value(
		self.host,
		.Evaluated_Layer_Paint,
		self.handle,
		&req,
		transmute([]u8)key,
		allocator,
	)
}

// The `T` entry of `key` in the map property at `slot`; nil when the key is
// absent or data-driven. `what` names the method in an error. An entry that owns
// memory is from `host_call_allocator()`.
@(private = "file")
abi_evaluated_layer_map_entry :: proc(
	self: ^Abi_Evaluated_Layer,
	$T: typeid,
	slot: u32,
	kind: mln_plugin_abi.Layout_Value_Kind,
	key: string,
	what: string,
) -> (
	value: Maybe(T),
	err: mln_plugin.Error,
) {
	reply := abi_evaluated_layer_query_paint(self, slot, kind, key) or_return
	if _, none := reply.(mln_plugin_abi.Property_Value_Reply_None); none {
		return nil, nil
	}
	return property_value_reply_as(T, reply, what) or_return, nil
}

// The result borrows `backend`; it is empty when the host does not answer.
@(private = "file")
abi_evaluated_layer_id :: proc(backend: ^mln_plugin.Evaluated_Layer) -> string {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	if id, asked := self.id.?; asked {
		return id
	}
	reply, err := host_call_value_no_req(
		self.host,
		mln_plugin_abi.String_Reply,
		.Evaluated_Layer_Id,
		self.handle,
		self.allocator,
	)
	if err != nil {
		mln_plugin_abi.string_reply_destroy(&reply, self.allocator)
	}
	self.id = reply.value
	return reply.value
}

// False when the host does not answer.
@(private = "file")
abi_evaluated_layer_paint_is_constant :: proc(backend: ^mln_plugin.Evaluated_Layer, slot: u32) -> bool {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply, err := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_Is_Constant{})
	defer mln_plugin_abi.property_value_reply_destroy(&reply, host_call_allocator())
	return err == nil && (reply.(bool) or_else false)
}

@(private = "file")
abi_evaluated_layer_paint_f32 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_F32{}) or_return
	return property_value_reply_as(f32, reply, "paint_f32")
}

@(private = "file")
abi_evaluated_layer_paint_f32_constant_or :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	fallback: f32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, fallback) or_return
	return property_value_reply_as(f32, reply, "paint_f32_constant_or")
}

@(private = "file")
abi_evaluated_layer_paint_bool :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: bool,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_Bool{}) or_return
	return property_value_reply_as(bool, reply, "paint_bool")
}

@(private = "file")
abi_evaluated_layer_paint_color :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_Color{}) or_return
	color := property_value_reply_as(mln_plugin_abi.Wire_Color, reply, "paint_color") or_return
	return color_from_wire(color), nil
}

@(private = "file")
abi_evaluated_layer_paint_color_constant_or :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	fallback: mln_plugin.Color,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, color_to_wire(fallback)) or_return
	color := property_value_reply_as(mln_plugin_abi.Wire_Color, reply, "paint_color_constant_or") or_return
	return color_from_wire(color), nil
}

@(private = "file")
abi_evaluated_layer_paint_vec2 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: [2]f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_Vec2{}) or_return
	v := property_value_reply_as(mln_plugin_abi.Wire_Vec2, reply, "paint_vec2") or_return
	return vec2_from_wire(v), nil
}

@(private = "file")
abi_evaluated_layer_paint_lat_lng :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: mln_plugin.Lat_Lng,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_Lat_Lng{}) or_return
	ll := property_value_reply_as(mln_plugin_abi.Wire_Lat_Lng, reply, "paint_lat_lng") or_return
	return lat_lng_from_wire(ll), nil
}

@(private = "file")
abi_evaluated_layer_paint_rotation_degrees :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(
		self,
		slot,
		mln_plugin_abi.Evaluated_Paint_Query_Rotation_Degrees{},
	) or_return
	return property_value_reply_as(f32, reply, "paint_rotation_degrees")
}

// The result borrows `backend`: it is valid until the context is destroyed.
@(private = "file")
abi_evaluated_layer_paint_str :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	if text, lent := self.paint_strings[slot]; lent {
		return text, nil
	}
	query := mln_plugin_abi.Evaluated_Paint_Query_String{}
	reply := abi_evaluated_layer_query_paint(self, slot, query, allocator = self.allocator) or_return
	value = property_value_reply_as(string, reply, "paint_str", self.allocator) or_return
	self.paint_strings[slot] = value
	return value, nil
}

@(private = "file")
abi_evaluated_layer_paint_enum :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
) -> (
	value: u32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_Enum{}) or_return
	return property_value_reply_as(u32, reply, "paint_enum")
}

// Returns the keys and their text in memory from `allocator`.
@(private = "file")
abi_evaluated_layer_paint_map_keys :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	allocator: runtime.Allocator,
) -> (
	keys: []string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply := abi_evaluated_layer_query_paint(self, slot, mln_plugin_abi.Evaluated_Paint_Query_Map_Keys{}) or_return
	read := property_value_reply_as([dynamic]string, reply, "paint_map_keys") or_return
	defer delete(read)
	keys = make([]string, len(read), allocator)
	for key, i in read {
		keys[i] = strings.clone(key, allocator)
		delete(key, host_call_allocator())
	}
	return keys, nil
}

// False when the host does not answer.
@(private = "file")
abi_evaluated_layer_paint_map_is_constant :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> bool {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	reply, err := abi_evaluated_layer_query_paint(
		self,
		slot,
		mln_plugin_abi.Evaluated_Paint_Query_Map_Is_Constant{},
		key,
	)
	defer mln_plugin_abi.property_value_reply_destroy(&reply, host_call_allocator())
	return err == nil && (reply.(bool) or_else false)
}

@(private = "file")
abi_evaluated_layer_paint_map_f32 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(f32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	return abi_evaluated_layer_map_entry(self, f32, slot, .F32, key, "paint_map_f32")
}

@(private = "file")
abi_evaluated_layer_paint_map_bool :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(bool),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	return abi_evaluated_layer_map_entry(self, bool, slot, .Bool, key, "paint_map_bool")
}

@(private = "file")
abi_evaluated_layer_paint_map_color :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(mln_plugin.Color),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	entry := abi_evaluated_layer_map_entry(
		self,
		mln_plugin_abi.Wire_Color,
		slot,
		.Color,
		key,
		"paint_map_color",
	) or_return
	if color, ok := entry.?; ok {
		return color_from_wire(color), nil
	}
	return nil, nil
}

@(private = "file")
abi_evaluated_layer_paint_map_vec2 :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe([2]f32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	entry := abi_evaluated_layer_map_entry(
		self,
		mln_plugin_abi.Wire_Vec2,
		slot,
		.Vec2,
		key,
		"paint_map_vec2",
	) or_return
	if v, ok := entry.?; ok {
		return vec2_from_wire(v), nil
	}
	return nil, nil
}

@(private = "file")
abi_evaluated_layer_paint_map_lat_lng :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(mln_plugin.Lat_Lng),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	entry := abi_evaluated_layer_map_entry(
		self,
		mln_plugin_abi.Wire_Lat_Lng,
		slot,
		.Lat_Lng,
		key,
		"paint_map_lat_lng",
	) or_return
	if ll, ok := entry.?; ok {
		return lat_lng_from_wire(ll), nil
	}
	return nil, nil
}

@(private = "file")
abi_evaluated_layer_paint_map_rotation_degrees :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(f32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	return abi_evaluated_layer_map_entry(self, f32, slot, .Rotation_Degrees, key, "paint_map_rotation_degrees")
}

// Returns the text in memory from `allocator`.
@(private = "file")
abi_evaluated_layer_paint_map_string :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
	allocator: runtime.Allocator,
) -> (
	value: Maybe(string),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	entry := abi_evaluated_layer_map_entry(self, string, slot, .String, key, "paint_map_string") or_return
	text, ok := entry.?
	if !ok {
		return nil, nil
	}
	defer delete(text, host_call_allocator())
	return strings.clone(text, allocator), nil
}

@(private = "file")
abi_evaluated_layer_paint_map_enum :: proc(
	backend: ^mln_plugin.Evaluated_Layer,
	slot: u32,
	key: string,
) -> (
	value: Maybe(u32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	return abi_evaluated_layer_map_entry(self, u32, slot, .Enum, key, "paint_map_enum")
}

// The result borrows `backend`, which pins the value.
@(private = "file")
abi_evaluated_layer_member_any :: proc(backend: ^mln_plugin.Evaluated_Layer, name: string) -> any {
	self := container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend")
	req := mln_plugin_abi.Name_Req {
		name = name, // Borrowed for the call.
	}
	reply, err := host_call_value(
		self.host,
		mln_plugin_abi.Optional_Member_Value_Reply,
		.Evaluated_Layer_Member,
		self.handle,
		&req,
		nil,
	)
	if err != nil {
		return {}
	}
	value_ref, ok := reply.value.?
	if !ok {
		return {}
	}
	value := lookup_member_value(value_ref)
	if value == nil {
		return {}
	}
	return member_borrow_cache_pin_and_borrow(&self.members, value)
}

@(private = "file")
abi_evaluated_layer_as_any :: proc(backend: ^mln_plugin.Evaluated_Layer) -> any {
	return {container_of(backend, Abi_Evaluated_Layer, "evaluated_layer_backend"), typeid_of(Abi_Evaluated_Layer)}
}

// Free it with `abi_evaluate_cx_destroy`.
@(private)
Abi_Evaluate_Cx :: struct {
	evaluate_cx_backend: mln_plugin.Evaluate_Cx,
	host:                Host_Client,
	handle:              u64, // Borrowed: valid until the host's call returns.
	evaluated:           Abi_Evaluated_Layer, // Owned.
	time_point_ns:       Maybe(i64),
}

@(private = "file", rodata)
abi_evaluate_cx_vtable := mln_plugin.Evaluate_Cx_VTable {
	evaluated       = abi_evaluate_cx_evaluated,
	time_point_ns   = abi_evaluate_cx_time_point_ns,
	eval_expr_f32   = abi_evaluate_cx_eval_expr_f32,
	eval_expr_color = abi_evaluate_cx_eval_expr_color,
	eval_expr_vec2  = abi_evaluate_cx_eval_expr_vec2,
}

@(private, require_results)
abi_evaluate_cx_make :: proc(
	host: Host_Client,
	handle: u64,
	evaluated_handle: u64,
	time_point_ns: Maybe(i64),
	allocator := context.allocator,
) -> Abi_Evaluate_Cx {
	return {
		evaluate_cx_backend = {vtable = &abi_evaluate_cx_vtable},
		host = host,
		handle = handle,
		evaluated = abi_evaluated_layer_make(host, evaluated_handle, allocator),
		time_point_ns = time_point_ns,
	}
}

@(private)
abi_evaluate_cx_destroy :: proc(self: ^Abi_Evaluate_Cx) {
	abi_evaluated_layer_destroy(&self.evaluated)
	self^ = {}
}

// The result borrows `backend`.
@(private = "file")
abi_evaluate_cx_evaluated :: proc(backend: ^mln_plugin.Evaluate_Cx) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Abi_Evaluate_Cx, "evaluate_cx_backend")
	return &self.evaluated.evaluated_layer_backend
}

@(private = "file")
abi_evaluate_cx_time_point_ns :: proc(backend: ^mln_plugin.Evaluate_Cx) -> (time_ns: i64, ok: bool) {
	return container_of(backend, Abi_Evaluate_Cx, "evaluate_cx_backend").time_point_ns.?
}

// What the host evaluates its expression `expr_handle` to; `ok` is false for
// handle 0 and when the host does not answer with a `T`.
@(private = "file")
abi_evaluate_cx_eval_expr :: proc(
	self: ^Abi_Evaluate_Cx,
	$T: typeid,
	expr_handle: u64,
	fallback: T,
) -> (
	value: T,
	ok: bool,
) {
	if expr_handle == 0 {
		return {}, false
	}
	req := mln_plugin_abi.Eval_Compiled_Expr_Req {
		expr_handle = expr_handle,
		fallback    = fallback,
	}
	reply, err := host_call_value(
		self.host,
		mln_plugin_abi.Compiled_Expr_Value,
		.Evaluate_Cx_Eval_Expr,
		self.handle,
		&req,
		nil,
	)
	if err != nil {
		return {}, false
	}
	return reply.(T)
}

// `fallback` when `expr` is a constant or another host's, or when the host does
// not answer.
@(private = "file")
abi_evaluate_cx_eval_expr_f32 :: proc(
	backend: ^mln_plugin.Evaluate_Cx,
	expr: ^mln_plugin.Compiled_Expr(f32),
	fallback: f32,
) -> f32 {
	self := container_of(backend, Abi_Evaluate_Cx, "evaluate_cx_backend")
	return abi_evaluate_cx_eval_expr(self, f32, downcast_compiled_expr(expr), fallback) or_else fallback
}

// `fallback` when `expr` is a constant or another host's, or when the host does
// not answer.
@(private = "file")
abi_evaluate_cx_eval_expr_color :: proc(
	backend: ^mln_plugin.Evaluate_Cx,
	expr: ^mln_plugin.Compiled_Expr(mln_plugin.Color),
	fallback: mln_plugin.Color,
) -> mln_plugin.Color {
	self := container_of(backend, Abi_Evaluate_Cx, "evaluate_cx_backend")
	expr_handle := downcast_compiled_expr(expr)
	if color, ok := abi_evaluate_cx_eval_expr(self, mln_plugin_abi.Wire_Color, expr_handle, color_to_wire(fallback));
	   ok {
		return color_from_wire(color)
	}
	return fallback
}

// `fallback` when `expr` is a constant or another host's, or when the host does
// not answer.
@(private = "file")
abi_evaluate_cx_eval_expr_vec2 :: proc(
	backend: ^mln_plugin.Evaluate_Cx,
	expr: ^mln_plugin.Compiled_Expr([2]f32),
	fallback: [2]f32,
) -> [2]f32 {
	self := container_of(backend, Abi_Evaluate_Cx, "evaluate_cx_backend")
	expr_handle := downcast_compiled_expr(expr)
	if v, ok := abi_evaluate_cx_eval_expr(self, mln_plugin_abi.Wire_Vec2, expr_handle, vec2_to_wire(fallback)); ok {
		return vec2_from_wire(v)
	}
	return fallback
}

// View and frame

@(private)
Abi_View :: struct {
	view_backend:                 mln_plugin.View,
	host:                         Host_Client,
	handle:                       u64, // Borrowed: valid until the host's call returns.
	info:                         Maybe(mln_plugin.View_Info), // nil until the first use asks the host.
	height_meters_per_world_unit: Maybe(f64), // nil until the first use asks the host.
}

@(private = "file", rodata)
abi_view_vtable := mln_plugin.View_VTable {
	info                            = abi_view_info,
	eye_world                       = abi_view_eye_world,
	world_from_lat_lng              = abi_view_world_from_lat_lng,
	lat_lng_near_center             = abi_view_lat_lng_near_center,
	ground_meters_per_world_unit_at = abi_view_ground_meters_per_world_unit_at,
	world_copies                    = abi_view_world_copies,
	project_tile_point              = abi_view_project_tile_point,
	map_aligned_scale_at            = abi_view_map_aligned_scale_at,
	globe_extrude_scale             = abi_view_globe_extrude_scale,
	tile_unit_translation           = abi_view_tile_unit_translation,
	tile_ground_frame               = abi_view_tile_ground_frame,
	height_meters_per_world_unit    = abi_view_height_meters_per_world_unit,
}

@(private, require_results)
abi_view_make :: proc(host: Host_Client, handle: u64) -> Abi_View {
	return {view_backend = {vtable = &abi_view_vtable}, host = host, handle = handle}
}

// Zero when the host does not answer.
@(private = "file")
abi_view_info :: proc(backend: ^mln_plugin.View) -> mln_plugin.View_Info {
	self := container_of(backend, Abi_View, "view_backend")
	if info, asked := self.info.?; asked {
		return info
	}
	info: mln_plugin.View_Info
	if v, err := host_call_value_no_req(self.host, mln_plugin_abi.Wire_View_Info, .View_Info, self.handle);
	   err == nil {
		info = view_info_from_wire(v)
	}
	self.info = info
	return info
}

// Zero when the host does not answer.
@(private = "file")
abi_view_eye_world :: proc(backend: ^mln_plugin.View) -> [3]f64 {
	self := container_of(backend, Abi_View, "view_backend")
	eye, err := host_call_value_no_req(self.host, [3]f64, .View_Eye_World, self.handle)
	return eye if err == nil else {}
}

@(private = "file")
abi_view_world_from_lat_lng :: proc(
	backend: ^mln_plugin.View,
	lat_lng: mln_plugin.Lat_Lng,
) -> (
	x: f64,
	y: f64,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_View, "view_backend")
	req := lat_lng_to_wire(lat_lng)
	pt := host_call_value(self.host, [2]f64, .View_World_From_Lat_Lng, self.handle, &req, nil) or_return
	return pt.x, pt.y, nil
}

@(private = "file")
abi_view_lat_lng_near_center :: proc(
	backend: ^mln_plugin.View,
	lat_lng: mln_plugin.Lat_Lng,
) -> (
	value: mln_plugin.Lat_Lng,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_View, "view_backend")
	req := lat_lng_to_wire(lat_lng)
	ll := host_call_value(
		self.host,
		mln_plugin_abi.Wire_Lat_Lng,
		.View_Lat_Lng_Near_Center,
		self.handle,
		&req,
		nil,
	) or_return
	return lat_lng_from_wire(ll), nil
}

// 0 when the host does not answer.
@(private = "file")
abi_view_ground_meters_per_world_unit_at :: proc(backend: ^mln_plugin.View, lat_lng: mln_plugin.Lat_Lng) -> f64 {
	self := container_of(backend, Abi_View, "view_backend")
	req := lat_lng_to_wire(lat_lng)
	v, err := host_call_value(self.host, f64, .View_Ground_Meters_Per_World_Unit, self.handle, &req, nil)
	return v if err == nil else 0
}

// Returns memory from `allocator`.
@(private = "file")
abi_view_world_copies :: proc(
	backend: ^mln_plugin.View,
	allocator: runtime.Allocator,
) -> (
	copies: []i16,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_View, "view_backend")
	read, call_err := host_call_value_no_req(self.host, [dynamic]i16, .View_World_Copies, self.handle)
	defer delete(read)
	if call_err != nil {
		return nil, call_err
	}
	return slice.clone(read[:], allocator), nil
}

@(private = "file")
abi_view_project_tile_point :: proc(
	backend: ^mln_plugin.View,
	tile_id: mln_plugin.Tile_Id,
	x: f64,
	y: f64,
	elevation_m: f64,
) -> (
	point: mln_plugin.Projected_Point,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_View, "view_backend")
	req := mln_plugin_abi.Project_Tile_Point_Req {
		tile_id     = tile_id_to_wire(tile_id),
		x           = x,
		y           = y,
		elevation_m = elevation_m,
	}
	pt := host_call_value(
		self.host,
		mln_plugin_abi.Wire_Projected_Point,
		.View_Project_Tile_Point,
		self.handle,
		&req,
		nil,
	) or_return
	return projected_point_from_wire(pt), nil
}

// 1 when the host does not answer.
@(private = "file")
abi_view_map_aligned_scale_at :: proc(backend: ^mln_plugin.View, tile_id: mln_plugin.Tile_Id, x: f64, y: f64) -> f64 {
	self := container_of(backend, Abi_View, "view_backend")
	req := mln_plugin_abi.Tile_Point_F64_Req {
		tile_id = tile_id_to_wire(tile_id),
		x       = x,
		y       = y,
	}
	v, err := host_call_value(self.host, f64, .View_Map_Aligned_Scale_At, self.handle, &req, nil)
	return v if err == nil else 1
}

// 1 when the host does not answer.
@(private = "file")
abi_view_globe_extrude_scale :: proc(backend: ^mln_plugin.View, tile_id: mln_plugin.Tile_Id) -> f32 {
	self := container_of(backend, Abi_View, "view_backend")
	req := tile_id_to_wire(tile_id)
	v, err := host_call_value(self.host, f32, .View_Globe_Extrude_Scale, self.handle, &req, nil)
	return v if err == nil else 1
}

@(private = "file")
abi_view_tile_unit_translation :: proc(
	backend: ^mln_plugin.View,
	tile_id: mln_plugin.Tile_Id,
	translate: [2]f32,
	anchor: mln_plugin.Alignment,
) -> (
	translation: [2]f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_View, "view_backend")
	req := mln_plugin_abi.Tile_Unit_Translation_Req {
		tile_id   = tile_id_to_wire(tile_id),
		translate = vec2_to_wire(translate),
		anchor    = alignment_to_wire(anchor),
	}
	out := host_call_value(
		self.host,
		mln_plugin_abi.Wire_Vec2,
		.View_Tile_Unit_Translation,
		self.handle,
		&req,
		nil,
	) or_return
	return vec2_from_wire(out), nil
}

@(private = "file")
abi_view_tile_ground_frame :: proc(
	backend: ^mln_plugin.View,
	tile_id: mln_plugin.Tile_Id,
	x: f64,
	y: f64,
) -> (
	frame: Maybe(mln_plugin.Ground_Frame),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_View, "view_backend")
	req := mln_plugin_abi.Tile_Point_F64_Req {
		tile_id = tile_id_to_wire(tile_id),
		x       = x,
		y       = y,
	}
	out := host_call_value(
		self.host,
		Maybe(mln_plugin_abi.Wire_Ground_Frame),
		.View_Tile_Ground_Frame,
		self.handle,
		&req,
		nil,
	) or_return
	if wire_frame, ok := out.?; ok {
		return ground_frame_from_wire(wire_frame), nil
	}
	return nil, nil
}

// 0 when the host does not answer.
@(private = "file")
abi_view_height_meters_per_world_unit :: proc(backend: ^mln_plugin.View) -> f64 {
	self := container_of(backend, Abi_View, "view_backend")
	if height, asked := self.height_meters_per_world_unit.?; asked {
		return height
	}
	height, err := host_call_value_no_req(self.host, f64, .View_Height_Meters_Per_World_Unit, self.handle)
	if err != nil {
		height = 0
	}
	self.height_meters_per_world_unit = height
	return height
}

// The shadow of an `Abi_Frame`.
@(private)
Abi_Frame_Shadow :: struct {
	params:         mln_plugin.Shadow_Params,
	frame_receiver: mln_plugin.Shadow_Frame_Receiver,
}

// Free it with `abi_frame_destroy`.
@(private)
Abi_Frame :: struct {
	frame_backend:    mln_plugin.Frame,
	host:             Host_Client,
	handle:           u64, // Borrowed: valid until the host's call returns.
	info:             mln_plugin.Frame_Info,
	view:             Abi_View,
	light:            mln_plugin.Light_Info,
	shadow:           Maybe(Abi_Frame_Shadow),
	// Owned. nil until the first use asks the host.
	collision_shapes: Maybe([dynamic]mln_plugin.Collision_Shape),
	allocator:        runtime.Allocator, // of `collision_shapes`
}

@(private = "file", rodata)
abi_frame_vtable := mln_plugin.Frame_VTable {
	info                       = abi_frame_info,
	view                       = abi_frame_view,
	light                      = abi_frame_light,
	tile_projection            = abi_frame_tile_projection,
	camera_relative_projection = abi_frame_camera_relative_projection,
	ground_height              = abi_frame_ground_height,
	ground_depth_texture       = abi_frame_ground_depth_texture,
	shadow_frame               = abi_frame_shadow_frame,
	shadow_map_texture         = abi_frame_shadow_map_texture,
	shadow_caster_projection   = abi_frame_shadow_caster_projection,
	shadow_tile_receiver       = abi_frame_shadow_tile_receiver,
	collision_shape_count      = abi_frame_collision_shape_count,
	collision_shape            = abi_frame_collision_shape,
}

// Reads the frame's metadata from the host; when the host does not answer, an
// empty frame with the default light.
@(private, require_results)
abi_frame_make :: proc(host: Host_Client, handle: u64, allocator := context.allocator) -> Abi_Frame {
	meta, err := host_call_value_no_req(host, mln_plugin_abi.Frame_Meta_Reply, .Frame_Info, handle)
	if err != nil {
		meta = {
			info = {pixel_ratio = 1, pixel_scale = 1, placement_fade = 1},
			light = {anchor = .Viewport, position = {0, 0, 1}, color = {r = 1, g = 1, b = 1, a = 1}, intensity = 0.5},
		}
	}
	frame := Abi_Frame {
		frame_backend = {vtable = &abi_frame_vtable},
		host = host,
		handle = handle,
		info = frame_info_from_wire(meta.info),
		view = abi_view_make(host, meta.view_handle),
		light = light_info_from_wire(meta.light),
		allocator = allocator,
	}
	if shadow, ok := meta.shadow.?; ok {
		params, receiver := shadow_frame_from_wire(shadow)
		frame.shadow = Abi_Frame_Shadow{params, receiver}
	}
	return frame
}

@(private)
abi_frame_destroy :: proc(self: ^Abi_Frame) {
	delete(self.collision_shapes.? or_else nil)
	self^ = {}
}

// The result borrows `self`; it is empty when the host does not answer.
@(private = "file", require_results)
abi_frame_shapes :: proc(self: ^Abi_Frame) -> []mln_plugin.Collision_Shape {
	if shapes, asked := self.collision_shapes.?; asked {
		return shapes[:]
	}
	list, err := host_call_value_no_req(
		self.host,
		[dynamic]mln_plugin_abi.Wire_Collision_Shape,
		.Frame_Collision_Shapes,
		self.handle,
	)
	defer delete(list)
	shapes := make([dynamic]mln_plugin.Collision_Shape, self.allocator)
	if err == nil {
		reserve(&shapes, len(list))
		for shape in list {
			append(&shapes, collision_shape_from_wire(shape))
		}
	}
	self.collision_shapes = shapes
	return shapes[:]
}

@(private = "file")
abi_frame_info :: proc(backend: ^mln_plugin.Frame) -> mln_plugin.Frame_Info {
	return container_of(backend, Abi_Frame, "frame_backend").info
}

// The result borrows `backend`.
@(private = "file")
abi_frame_view :: proc(backend: ^mln_plugin.Frame) -> ^mln_plugin.View {
	self := container_of(backend, Abi_Frame, "frame_backend")
	return &self.view.view_backend
}

@(private = "file")
abi_frame_light :: proc(backend: ^mln_plugin.Frame) -> mln_plugin.Light_Info {
	return container_of(backend, Abi_Frame, "frame_backend").light
}

@(private = "file")
abi_frame_tile_projection :: proc(
	backend: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	transform: mln_plugin.Tile_Transform,
) -> (
	projection: mln_plugin.Projection_Ubo,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Frame, "frame_backend")
	req := mln_plugin_abi.Tile_Projection_Req {
		tile_id   = tile_id_to_wire(tile_id),
		transform = tile_transform_to_wire(transform),
	}
	ubo := host_call_value(
		self.host,
		mln_plugin_abi.Wire_Projection_Ubo,
		.Frame_Tile_Projection,
		self.handle,
		&req,
		nil,
	) or_return
	return projection_ubo_from_wire(ubo), nil
}

// Zero when the host does not answer.
@(private = "file")
abi_frame_camera_relative_projection :: proc(
	backend: ^mln_plugin.Frame,
	origin_world: [3]f64,
	volume_depth: bool,
) -> [16]f32 {
	self := container_of(backend, Abi_Frame, "frame_backend")
	req := mln_plugin_abi.Camera_Relative_Projection_Req {
		origin_world = origin_world,
		volume_depth = volume_depth,
	}
	m, err := host_call_value(self.host, [16]f32, .Frame_Camera_Relative_Projection, self.handle, &req, nil)
	return m if err == nil else {}
}

// 0 when the host does not answer.
@(private = "file")
abi_frame_ground_height :: proc(backend: ^mln_plugin.Frame, tile_id: mln_plugin.Tile_Id, x: f32, y: f32) -> f32 {
	self := container_of(backend, Abi_Frame, "frame_backend")
	req := mln_plugin_abi.Ground_Height_F32_Req {
		tile_id = tile_id_to_wire(tile_id),
		x       = x,
		y       = y,
	}
	v, err := host_call_value(self.host, f32, .Frame_Ground_Height, self.handle, &req, nil)
	return v if err == nil else 0
}

// The texture's handle is from `context.allocator`; free it with
// `mln_plugin.texture_destroy`.
@(private = "file")
abi_frame_ground_depth_texture :: proc(backend: ^mln_plugin.Frame) -> ^mln_plugin.Texture {
	self := container_of(backend, Abi_Frame, "frame_backend")
	info, err := host_call_value_no_req(
		self.host,
		Maybe(mln_plugin_abi.Texture_Info_Reply),
		.Frame_Ground_Depth_Texture,
		self.handle,
	)
	if err != nil {
		return nil
	}
	if meta, ok := info.?; ok {
		return abi_texture_from_info(self.host, meta)
	}
	return nil
}

@(private = "file")
abi_frame_shadow_frame :: proc(
	backend: ^mln_plugin.Frame,
) -> (
	params: mln_plugin.Shadow_Params,
	receiver: mln_plugin.Shadow_Frame_Receiver,
	ok: bool,
) {
	self := container_of(backend, Abi_Frame, "frame_backend")
	shadow := self.shadow.? or_return
	return shadow.params, shadow.frame_receiver, true
}

// The texture's handle is from `context.allocator`; free it with
// `mln_plugin.texture_destroy`.
@(private = "file")
abi_frame_shadow_map_texture :: proc(
	backend: ^mln_plugin.Frame,
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Frame, "frame_backend")
	meta := host_call_value_no_req(
		self.host,
		mln_plugin_abi.Texture_Info_Reply,
		.Frame_Shadow_Map_Texture,
		self.handle,
	) or_return
	return abi_texture_from_info(self.host, meta), nil
}

@(private = "file")
abi_frame_shadow_caster_projection :: proc(
	backend: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	transform: mln_plugin.Tile_Transform,
) -> (
	projection: mln_plugin.Projection_Ubo,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Frame, "frame_backend")
	req := mln_plugin_abi.Tile_Projection_Req {
		tile_id   = tile_id_to_wire(tile_id),
		transform = tile_transform_to_wire(transform),
	}
	ubo := host_call_value(
		self.host,
		mln_plugin_abi.Wire_Projection_Ubo,
		.Frame_Shadow_Caster_Projection,
		self.handle,
		&req,
		nil,
	) or_return
	return projection_ubo_from_wire(ubo), nil
}

@(private = "file")
abi_frame_shadow_tile_receiver :: proc(
	backend: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	transform: mln_plugin.Tile_Transform,
) -> (
	receiver: mln_plugin.Shadow_Tile_Receiver,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Frame, "frame_backend")
	req := mln_plugin_abi.Tile_Projection_Req {
		tile_id   = tile_id_to_wire(tile_id),
		transform = tile_transform_to_wire(transform),
	}
	rx := host_call_value(
		self.host,
		mln_plugin_abi.Wire_Shadow_Tile_Receiver,
		.Frame_Shadow_Tile_Receiver,
		self.handle,
		&req,
		nil,
	) or_return
	return shadow_tile_receiver_from_wire(rx), nil
}

@(private = "file")
abi_frame_collision_shape_count :: proc(backend: ^mln_plugin.Frame) -> int {
	return len(abi_frame_shapes(container_of(backend, Abi_Frame, "frame_backend")))
}

@(private = "file")
abi_frame_collision_shape :: proc(
	backend: ^mln_plugin.Frame,
	index: int,
) -> (
	shape: mln_plugin.Collision_Shape,
	ok: bool,
) {
	shapes := abi_frame_shapes(container_of(backend, Abi_Frame, "frame_backend"))
	if index < 0 || index >= len(shapes) {
		return {}, false
	}
	return shapes[index], true
}

// Tile geometry and tile

@(private = "file")
Cached_Tile_Geometry_Info :: struct {
	info:        mln_plugin_abi.Tile_Geometry_Info_Reply, // Owned.
	draw_ranges: [dynamic]mln_plugin.Draw_Range, // Owned.
	metadata:    [dynamic]u8, // Owned.
}

// `allocator` is what `self.info` was built from.
@(private = "file")
cached_tile_geometry_info_destroy :: proc(self: ^Cached_Tile_Geometry_Info, allocator := context.allocator) {
	mln_plugin_abi.tile_geometry_info_reply_destroy(&self.info, allocator)
	delete(self.draw_ranges)
	delete(self.metadata)
	self^ = {}
}

// Free it with `abi_tile_geometry_destroy`.
@(private)
Abi_Tile_Geometry :: struct {
	tile_geometry_backend: mln_plugin.Tile_Geometry,
	host:                  Host_Client,
	handle:                u64, // Borrowed: valid until the host's call returns.
	cached:                Maybe(Cached_Tile_Geometry_Info), // Owned. nil until the first use asks the host.
	allocator:             runtime.Allocator, // of `cached`'s contents
}

@(private = "file", rodata)
abi_tile_geometry_vtable := mln_plugin.Tile_Geometry_VTable {
	vertex_stream_count             = abi_tile_geometry_vertex_stream_count,
	vertex_count                    = abi_tile_geometry_vertex_count,
	vertex_stride                   = abi_tile_geometry_vertex_stride,
	index_stream_count              = abi_tile_geometry_index_stream_count,
	index_count                     = abi_tile_geometry_index_count,
	draw_ranges                     = abi_tile_geometry_draw_ranges,
	metadata                        = abi_tile_geometry_metadata,
	max_elevation                   = abi_tile_geometry_max_elevation,
	binder_interpolation_factor     = abi_tile_geometry_binder_interpolation_factor,
	binder_map_interpolation_factor = abi_tile_geometry_binder_map_interpolation_factor,
	binder_statistics_max_f32       = abi_tile_geometry_binder_statistics_max_f32,
}

@(private, require_results)
abi_tile_geometry_make :: proc(host: Host_Client, handle: u64, allocator := context.allocator) -> Abi_Tile_Geometry {
	return {
		tile_geometry_backend = {vtable = &abi_tile_geometry_vtable},
		host = host,
		handle = handle,
		allocator = allocator,
	}
}

@(private)
abi_tile_geometry_destroy :: proc(self: ^Abi_Tile_Geometry) {
	if cached, asked := &self.cached.?; asked {
		cached_tile_geometry_info_destroy(cached, self.allocator)
	}
	self^ = {}
}

// The result borrows `self`; the geometry is empty when the host does not
// answer.
@(private = "file", require_results)
abi_tile_geometry_cached :: proc(self: ^Abi_Tile_Geometry) -> ^Cached_Tile_Geometry_Info {
	if cached, asked := &self.cached.?; asked {
		return cached
	}
	info, metadata, err := host_client_call_wire_no_req(
		self.host,
		mln_plugin_abi.Tile_Geometry_Info_Reply,
		.Tile_Geometry_Info,
		self.handle,
		self.allocator,
	)
	read: Cached_Tile_Geometry_Info
	if err == nil {
		draw_ranges := make([dynamic]mln_plugin.Draw_Range, 0, len(info.draw_ranges), self.allocator)
		for range in info.draw_ranges {
			append(&draw_ranges, draw_range_from_wire(range))
		}
		read = {info, draw_ranges, metadata}
	} else {
		mln_plugin_abi.tile_geometry_info_reply_destroy(&info, self.allocator)
	}
	self.cached = read
	cached, _ := &self.cached.?
	return cached
}

@(private = "file")
abi_tile_geometry_vertex_stream_count :: proc(backend: ^mln_plugin.Tile_Geometry) -> int {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	return len(abi_tile_geometry_cached(self).info.vertex_streams)
}

@(private = "file")
abi_tile_geometry_vertex_count :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	stream: mln_plugin.Vertex_Stream_Id,
) -> int {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	streams := abi_tile_geometry_cached(self).info.vertex_streams[:]
	index := int(stream)
	return int(streams[index].count) if index < len(streams) else 0
}

@(private = "file")
abi_tile_geometry_vertex_stride :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	stream: mln_plugin.Vertex_Stream_Id,
) -> u32 {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	streams := abi_tile_geometry_cached(self).info.vertex_streams[:]
	index := int(stream)
	return streams[index].stride if index < len(streams) else 0
}

@(private = "file")
abi_tile_geometry_index_stream_count :: proc(backend: ^mln_plugin.Tile_Geometry) -> int {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	return len(abi_tile_geometry_cached(self).info.index_counts)
}

@(private = "file")
abi_tile_geometry_index_count :: proc(backend: ^mln_plugin.Tile_Geometry, stream: mln_plugin.Index_Stream_Id) -> int {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	counts := abi_tile_geometry_cached(self).info.index_counts[:]
	index := int(stream)
	return int(counts[index]) if index < len(counts) else 0
}

// The result borrows `backend`.
@(private = "file")
abi_tile_geometry_draw_ranges :: proc(backend: ^mln_plugin.Tile_Geometry) -> []mln_plugin.Draw_Range {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	return abi_tile_geometry_cached(self).draw_ranges[:]
}

// The result borrows `backend`.
@(private = "file")
abi_tile_geometry_metadata :: proc(backend: ^mln_plugin.Tile_Geometry) -> []u8 {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	return abi_tile_geometry_cached(self).metadata[:]
}

@(private = "file")
abi_tile_geometry_max_elevation :: proc(backend: ^mln_plugin.Tile_Geometry) -> f32 {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	return abi_tile_geometry_cached(self).info.max_elevation
}

// The interpolation factor of a binder, or with a `payload`, the encoded key, of
// a map property's; 0 when the host does not answer.
@(private = "file")
abi_tile_geometry_interpolation_factor :: proc(
	self: ^Abi_Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
	zoom: f32,
	payload: []u8,
) -> f32 {
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	if mln_plugin_abi.encode_binder_interp_req_into((^[dynamic]u8)(&req_buf), layer_id, paint_slot, zoom) != nil {
		return 0
	}
	factor: f32
	err := host_client_call_with(
		self.host,
		.Tile_Geometry_Binder_Interpolation_Factor,
		self.handle,
		req_buf[:],
		payload,
		proc(reply, _: []u8, out: ^f32) -> mln_plugin.Error {
			abi_error: mln_plugin_abi.Abi_Error
			out^, abi_error = mln_plugin_abi.decode_wire(f32, reply)
			return abi_err(abi_error)
		},
		&factor,
	)
	return factor if err == nil else 0
}

// 0 when the host does not answer.
@(private = "file")
abi_tile_geometry_binder_interpolation_factor :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
	zoom: f32,
) -> f32 {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	return abi_tile_geometry_interpolation_factor(self, layer_id, paint_slot, zoom, nil)
}

// 0 when the host does not answer.
@(private = "file")
abi_tile_geometry_binder_map_interpolation_factor :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
	key: string,
	zoom: f32,
) -> f32 {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	key := key
	payload, err := mln_plugin_abi.encode_wire(&key)
	defer delete(payload)
	if err != nil {
		return 0
	}
	return abi_tile_geometry_interpolation_factor(self, layer_id, paint_slot, zoom, payload[:])
}

@(private = "file")
abi_tile_geometry_binder_statistics_max_f32 :: proc(
	backend: ^mln_plugin.Tile_Geometry,
	layer_id: string,
	paint_slot: u32,
) -> (
	value: f32,
	ok: bool,
) {
	self := container_of(backend, Abi_Tile_Geometry, "tile_geometry_backend")
	req := mln_plugin_abi.Binder_Stats_Req {
		layer_id   = layer_id, // Borrowed for the call.
		paint_slot = paint_slot,
	}
	v, err := host_call_value(self.host, Maybe(f32), .Tile_Geometry_Binder_Statistics_Max_F32, self.handle, &req, nil)
	if err != nil {
		return {}, false
	}
	return v.?
}

// The raster image of an `Abi_Tile`.
@(private)
Abi_Tile_Raster_Info :: struct {
	meta:   mln_plugin_abi.Raster_Tile_Meta,
	pixels: [dynamic]u8, // Owned.
}

// Free it with `abi_tile_destroy`.
@(private)
Abi_Tile :: struct {
	tile_backend:      mln_plugin.Tile,
	host:              Host_Client,
	handle:            u64, // Borrowed: valid until the host's call returns.
	info:              mln_plugin_abi.Tile_Info_Reply,
	render_passes:     mln_plugin.Render_Passes,
	data_passes:       mln_plugin.Render_Passes,
	geometry:          Maybe(Abi_Tile_Geometry), // Owned.
	// The host's answer, once the first use has set `raster_info_asked`.
	raster_info:       Maybe(Abi_Tile_Raster_Info), // Owned.
	raster_info_asked: bool,
	allocator:         runtime.Allocator, // of `raster_info`'s pixels
}

@(private = "file", rodata)
abi_tile_vtable := mln_plugin.Tile_VTable {
	id                         = abi_tile_id,
	draw_id                    = abi_tile_draw_id,
	shadow_only                = abi_tile_shadow_only,
	render_passes              = abi_tile_render_passes,
	has_data_for_pass          = abi_tile_has_data_for_pass,
	geometry                   = abi_tile_geometry,
	geometry_vertices          = abi_tile_geometry_vertices,
	geometry_indexes           = abi_tile_geometry_indexes,
	paint_attributes           = abi_tile_paint_attributes,
	paint_attributes_with_keys = abi_tile_paint_attributes_with_keys,
	raster_info                = abi_tile_raster_info,
	resource                   = abi_tile_resource,
	placement_version          = abi_tile_placement_version,
	placement_states           = abi_tile_placement_states,
}

// Reads the tile's metadata from the host; when the host does not answer, an
// empty tile.
@(private, require_results)
abi_tile_make :: proc(host: Host_Client, handle: u64, allocator := context.allocator) -> Abi_Tile {
	info, err := host_call_value_no_req(host, mln_plugin_abi.Tile_Info_Reply, .Tile_Info, handle)
	if err != nil {
		info = {}
	}
	tile := Abi_Tile {
		tile_backend = {vtable = &abi_tile_vtable},
		host = host,
		handle = handle,
		info = info,
		render_passes = mln_plugin.render_passes_from_bits(info.render_passes) or_else {},
		data_passes = mln_plugin.render_passes_from_bits(info.data_passes) or_else {},
		allocator = allocator,
	}
	if info.geometry_handle != 0 {
		tile.geometry = abi_tile_geometry_make(host, info.geometry_handle, allocator)
	}
	return tile
}

@(private)
abi_tile_destroy :: proc(self: ^Abi_Tile) {
	if geometry, ok := &self.geometry.?; ok {
		abi_tile_geometry_destroy(geometry)
	}
	if raster, ok := self.raster_info.?; ok {
		delete(raster.pixels)
	}
	self^ = {}
}

@(private = "file")
abi_tile_id :: proc(backend: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
	return tile_id_from_wire(container_of(backend, Abi_Tile, "tile_backend").info.id)
}

@(private = "file")
abi_tile_draw_id :: proc(backend: ^mln_plugin.Tile) -> mln_plugin.Tile_Id {
	return tile_id_from_wire(container_of(backend, Abi_Tile, "tile_backend").info.draw_id)
}

@(private = "file")
abi_tile_shadow_only :: proc(backend: ^mln_plugin.Tile) -> bool {
	return container_of(backend, Abi_Tile, "tile_backend").info.shadow_only
}

@(private = "file")
abi_tile_render_passes :: proc(backend: ^mln_plugin.Tile) -> mln_plugin.Render_Passes {
	return container_of(backend, Abi_Tile, "tile_backend").render_passes
}

@(private = "file")
abi_tile_has_data_for_pass :: proc(backend: ^mln_plugin.Tile, pass: mln_plugin.Render_Pass) -> bool {
	self := container_of(backend, Abi_Tile, "tile_backend")
	return pass in self.data_passes
}

// The result borrows `backend`.
@(private = "file")
abi_tile_geometry :: proc(backend: ^mln_plugin.Tile) -> ^mln_plugin.Tile_Geometry {
	self := container_of(backend, Abi_Tile, "tile_backend")
	if geometry, ok := &self.geometry.?; ok {
		return &geometry.tile_geometry_backend
	}
	return nil
}

// The buffer's handle is from `context.allocator`; free it with
// `mln_plugin.vertex_buffer_destroy`.
@(private = "file")
abi_tile_geometry_vertices :: proc(
	backend: ^mln_plugin.Tile,
	stream: mln_plugin.Vertex_Stream_Id,
) -> ^mln_plugin.Vertex_Buffer {
	self := container_of(backend, Abi_Tile, "tile_backend")
	req := mln_plugin_abi.U32_Req {
		value = u32(stream),
	}
	handle := host_call_optional_handle(self.host, .Tile_Geometry_Vertices, self.handle, &req, nil)
	if handle == 0 {
		return nil
	}
	return abi_vertex_buffer_create(self.host, handle)
}

// The buffer's handle is from `context.allocator`; free it with
// `mln_plugin.index_buffer_destroy`.
@(private = "file")
abi_tile_geometry_indexes :: proc(
	backend: ^mln_plugin.Tile,
	stream: mln_plugin.Index_Stream_Id,
) -> ^mln_plugin.Index_Buffer {
	self := container_of(backend, Abi_Tile, "tile_backend")
	req := mln_plugin_abi.U32_Req {
		value = u32(stream),
	}
	handle := host_call_optional_handle(self.host, .Tile_Geometry_Indexes, self.handle, &req, nil)
	if handle == 0 {
		return nil
	}
	return abi_index_buffer_create(self.host, handle)
}

// The attributes' handle is from `context.allocator`; free it with
// `mln_plugin.paint_attributes_destroy`.
@(private = "file")
abi_tile_paint_attributes :: proc(
	backend: ^mln_plugin.Tile,
	res: ^mln_plugin.Resources,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> ^mln_plugin.Paint_Attributes {
	return abi_tile_paint_attributes_with_keys(backend, res, evaluated, nil)
}

// The attributes' handle is from `context.allocator`; free it with
// `mln_plugin.paint_attributes_destroy`.
@(private = "file")
abi_tile_paint_attributes_with_keys :: proc(
	backend: ^mln_plugin.Tile,
	res: ^mln_plugin.Resources,
	evaluated: ^mln_plugin.Evaluated_Layer,
	keys: []mln_plugin.Tile_Paint_Attributes_With_Keys_Key,
) -> ^mln_plugin.Paint_Attributes {
	self := container_of(backend, Abi_Tile, "tile_backend")
	resources_handle, resources_err := downcast_resources(res)
	if resources_err != nil {
		return nil
	}
	evaluated_handle, evaluated_err := downcast_evaluated(evaluated)
	if evaluated_err != nil {
		return nil
	}
	req := mln_plugin_abi.Tile_Paint_Attributes_Req {
		resources_handle = resources_handle,
		evaluated_handle = evaluated_handle,
	}
	payload: [dynamic]u8
	defer delete(payload)
	if len(keys) != 0 {
		payload = encode_map_keys(keys)
	}
	handle := host_call_optional_handle(self.host, .Tile_Paint_Attributes, self.handle, &req, payload[:])
	if handle == 0 {
		return nil
	}
	return abi_paint_attributes_create(self.host, handle)
}

// The result borrows `backend`.
@(private = "file")
abi_tile_raster_info :: proc(backend: ^mln_plugin.Tile) -> (info: mln_plugin.Raster_Tile_Info, ok: bool) {
	self := container_of(backend, Abi_Tile, "tile_backend")
	if !self.raster_info_asked {
		meta_opt, payload, err := host_client_call_wire_no_req(
			self.host,
			Maybe(mln_plugin_abi.Raster_Tile_Meta),
			.Tile_Raster_Info,
			self.handle,
			self.allocator,
		)
		if meta, has_raster := meta_opt.?; has_raster && err == nil {
			self.raster_info = Abi_Tile_Raster_Info{meta, payload}
		} else {
			delete(payload)
		}
		self.raster_info_asked = true
	}
	cached := self.raster_info.? or_return
	info = {
		image_id = cached.meta.image_id,
		width    = cached.meta.width,
		height   = cached.meta.height,
		pixels   = cached.pixels[:],
	}
	return info, true
}

// The resource's handle is from `context.allocator`, which must be thread-safe;
// free it with `mln_plugin.loaded_resource_destroy`.
@(private = "file")
abi_tile_resource :: proc(backend: ^mln_plugin.Tile, index: int) -> ^mln_plugin.Loaded_Resource {
	self := container_of(backend, Abi_Tile, "tile_backend")
	idx, fits := support.try_int_cast(u32, index)
	if !fits {
		return nil
	}
	return host_call_loaded_resource(self.host, .Tile_Resource, self.handle, idx)
}

@(private = "file")
abi_tile_placement_version :: proc(backend: ^mln_plugin.Tile) -> u64 {
	return container_of(backend, Abi_Tile, "tile_backend").info.placement_version
}

// The result lives in temp memory; it is empty when the host does not answer.
@(private = "file")
abi_tile_placement_states :: proc(backend: ^mln_plugin.Tile) -> []mln_plugin.Placement_Item_State {
	self := container_of(backend, Abi_Tile, "tile_backend")
	list, err := host_call_value_no_req(
		self.host,
		[dynamic]mln_plugin_abi.Wire_Placement_Item_State,
		.Tile_Placement_States,
		self.handle,
	)
	defer delete(list)
	if err != nil {
		return nil
	}
	states := make([]mln_plugin.Placement_Item_State, len(list), context.temp_allocator)
	for state, i in list {
		states[i] = placement_item_state_from_wire(state)
	}
	return states
}

// A tile's map keys in the wire encoding, the payload of
// `Host_Op.Tile_Paint_Attributes`. `mln_plugin_abi.encode_wire` takes no struct
// of another package, so this writes the list with `mln_wire`'s own procs.
// Returns memory from `allocator`.
@(private = "file")
encode_map_keys :: proc(
	keys: []mln_plugin.Tile_Paint_Attributes_With_Keys_Key,
	allocator := context.allocator,
) -> [dynamic]u8 {
	w := mln_wire.writer_make(allocator)
	mln_wire.write_varint(&w, u64(len(keys)))
	for &key in keys {
		mln_wire.wire_write(&key.paint_slot, &w)
		mln_wire.wire_write(&key.key, &w)
	}
	// Numbers and strings always encode.
	payload, _ := mln_wire.writer_finish(w)
	return payload
}

// Update context, paint resources and prepare context

@(private = "file")
Update_Cx_Cached :: struct {
	source_max_zoom: Maybe(u8),
	tiles:           [dynamic]Abi_Tile, // Owned.
}

@(private = "file")
update_cx_cached_destroy :: proc(self: ^Update_Cx_Cached) {
	support.destroy_list(&self.tiles, abi_tile_destroy)
	self^ = {}
}

// Free it with `abi_update_cx_read_destroy`.
@(private)
Abi_Update_Cx_Read :: struct {
	update_cx_read_backend: mln_plugin.Update_Cx_Read_Backend,
	host:                   Host_Client,
	handle:                 u64, // Borrowed: valid until the host's call returns.
	evaluated:              Abi_Evaluated_Layer, // Owned.
	info:                   Maybe(Update_Cx_Cached), // Owned. nil until the first use asks the host.
	allocator:              runtime.Allocator, // of `info`'s contents
}

@(private = "file", rodata)
abi_update_cx_read_vtable := mln_plugin.Update_Cx_Read_Backend_VTable {
	evaluated       = abi_update_cx_read_evaluated,
	source_max_zoom = abi_update_cx_read_source_max_zoom,
	tile_count      = abi_update_cx_read_tile_count,
	tile            = abi_update_cx_read_tile,
}

@(private, require_results)
abi_update_cx_read_make :: proc(
	host: Host_Client,
	update_cx_handle: u64,
	evaluated_handle: u64,
	allocator := context.allocator,
) -> Abi_Update_Cx_Read {
	return {
		update_cx_read_backend = {vtable = &abi_update_cx_read_vtable},
		host = host,
		handle = update_cx_handle,
		evaluated = abi_evaluated_layer_make(host, evaluated_handle, allocator),
		allocator = allocator,
	}
}

@(private)
abi_update_cx_read_destroy :: proc(self: ^Abi_Update_Cx_Read) {
	abi_evaluated_layer_destroy(&self.evaluated)
	if info, asked := &self.info.?; asked {
		update_cx_cached_destroy(info)
	}
	self^ = {}
}

// The result borrows `self`; it has no tiles when the host does not answer.
@(private = "file", require_results)
abi_update_cx_read_info :: proc(self: ^Abi_Update_Cx_Read) -> ^Update_Cx_Cached {
	if info, asked := &self.info.?; asked {
		return info
	}
	info, err := host_call_value_no_req(self.host, mln_plugin_abi.Update_Cx_Info_Reply, .Update_Cx_Info, self.handle)
	defer mln_plugin_abi.update_cx_info_reply_destroy(&info)
	if err != nil {
		mln_plugin_abi.update_cx_info_reply_destroy(&info)
	}
	tiles := make([dynamic]Abi_Tile, 0, len(info.tile_handles), self.allocator)
	for h in info.tile_handles {
		append(&tiles, abi_tile_make(self.host, h, self.allocator))
	}
	self.info = Update_Cx_Cached {
		source_max_zoom = info.source_max_zoom,
		tiles           = tiles,
	}
	cached, _ := &self.info.?
	return cached
}

// The result borrows `backend`.
@(private = "file")
abi_update_cx_read_evaluated :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Abi_Update_Cx_Read, "update_cx_read_backend")
	return &self.evaluated.evaluated_layer_backend
}

@(private = "file")
abi_update_cx_read_source_max_zoom :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend) -> (zoom: u8, ok: bool) {
	self := container_of(backend, Abi_Update_Cx_Read, "update_cx_read_backend")
	return abi_update_cx_read_info(self).source_max_zoom.?
}

@(private = "file")
abi_update_cx_read_tile_count :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend) -> int {
	self := container_of(backend, Abi_Update_Cx_Read, "update_cx_read_backend")
	return len(abi_update_cx_read_info(self).tiles)
}

// The result borrows `backend`.
@(private = "file")
abi_update_cx_read_tile :: proc(backend: ^mln_plugin.Update_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
	self := container_of(backend, Abi_Update_Cx_Read, "update_cx_read_backend")
	return tile_at(abi_update_cx_read_info(self).tiles[:], index)
}

@(private)
Abi_Update_Cx :: struct {
	update_cx_backend: mln_plugin.Update_Cx_Backend,
	host:              Host_Client,
	handle:            u64, // Borrowed: valid until the host's call returns.
}

@(private = "file", rodata)
abi_update_cx_vtable := mln_plugin.Update_Cx_Backend_VTable {
	pick_tiles           = abi_update_cx_pick_tiles,
	set_elevation_bounds = abi_update_cx_set_elevation_bounds,
}

@(private, require_results)
abi_update_cx_make :: proc(host: Host_Client, handle: u64) -> Abi_Update_Cx {
	return {update_cx_backend = {vtable = &abi_update_cx_vtable}, host = host, handle = handle}
}

@(private = "file")
abi_update_cx_pick_tiles :: proc(
	backend: ^mln_plugin.Update_Cx_Backend,
	tiles: []mln_plugin.Tile_Id,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Update_Cx, "update_cx_backend")
	wire := make([dynamic]mln_plugin_abi.Wire_Tile_Id, 0, len(tiles))
	defer delete(wire)
	for tile in tiles {
		append(&wire, tile_id_to_wire(tile))
	}
	return host_call_wire(self.host, .Update_Cx_Pick_Tiles, self.handle, &wire, nil)
}

@(private = "file")
abi_update_cx_set_elevation_bounds :: proc(
	backend: ^mln_plugin.Update_Cx_Backend,
	min_elevation: f32,
	max_elevation: f32,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Update_Cx, "update_cx_backend")
	req := mln_plugin_abi.encode_f32_pair(min_elevation, max_elevation)
	return host_client_call_ignoring_reply(self.host, .Update_Cx_Set_Elevation_Bounds, self.handle, req[:], nil)
}

@(private)
Abi_Paint_Resources :: struct {
	paint_resources_backend: mln_plugin.Paint_Resources_Backend,
	host:                    Host_Client,
	handle:                  u64, // Borrowed: valid until the host's call returns.
}

@(private = "file", rodata)
abi_paint_resources_vtable := mln_plugin.Paint_Resources_Backend_VTable {
	paint_resource = abi_paint_resources_paint_resource,
}

@(private, require_results)
abi_paint_resources_make :: proc(host: Host_Client, handle: u64) -> Abi_Paint_Resources {
	return {paint_resources_backend = {vtable = &abi_paint_resources_vtable}, host = host, handle = handle}
}

// The resource's handle is from `context.allocator`, which must be thread-safe;
// free it with `mln_plugin.loaded_resource_destroy`.
@(private = "file")
abi_paint_resources_paint_resource :: proc(
	backend: ^mln_plugin.Paint_Resources_Backend,
	paint_slot: u32,
) -> ^mln_plugin.Loaded_Resource {
	self := container_of(backend, Abi_Paint_Resources, "paint_resources_backend")
	return host_call_loaded_resource(self.host, .Paint_Resource, self.handle, paint_slot)
}

// Free it with `abi_prepare_cx_read_destroy`.
@(private)
Abi_Prepare_Cx_Read :: struct {
	prepare_cx_read_backend: mln_plugin.Prepare_Cx_Read_Backend,
	host:                    Host_Client,
	handle:                  u64, // Borrowed: valid until the host's call returns.
	tiles:                   [dynamic]Abi_Tile, // Owned.
	picked_tiles:            [dynamic]mln_plugin.Tile_Id, // Owned.
	destination:             mln_plugin.Shared_Target_Info,
	style_image_version:     u64,
	// The pixels that `style_image_pixels` lent. Owned, with the buffers.
	image_pixels:            [dynamic][dynamic]u8,
}

@(private = "file", rodata)
abi_prepare_cx_read_vtable := mln_plugin.Prepare_Cx_Read_Backend_VTable {
	paint_resources_backend = {paint_resource = abi_prepare_cx_read_paint_resource},
	tile_count = abi_prepare_cx_read_tile_count,
	tile = abi_prepare_cx_read_tile,
	picked_tiles = abi_prepare_cx_read_picked_tiles,
	destination_info = abi_prepare_cx_read_destination_info,
	style_image_version = abi_prepare_cx_read_style_image_version,
	style_image_info = abi_prepare_cx_read_style_image_info,
	style_image_pixels = abi_prepare_cx_read_style_image_pixels,
}

// Reads the context's metadata from the host, with the handle of its resources;
// when the host does not answer, a context with no tiles and handle 0.
@(private, require_results)
abi_prepare_cx_read_make :: proc(
	host: Host_Client,
	handle: u64,
	allocator := context.allocator,
) -> (
	cx: Abi_Prepare_Cx_Read,
	resources_handle: u64,
) {
	info, err := host_call_value_no_req(host, mln_plugin_abi.Prepare_Cx_Info_Reply, .Prepare_Cx_Info, handle)
	defer mln_plugin_abi.prepare_cx_info_reply_destroy(&info)
	if err != nil {
		mln_plugin_abi.prepare_cx_info_reply_destroy(&info)
	}
	tiles := make([dynamic]Abi_Tile, 0, len(info.tile_handles), allocator)
	for h in info.tile_handles {
		append(&tiles, abi_tile_make(host, h, allocator))
	}
	picked_tiles := make([dynamic]mln_plugin.Tile_Id, 0, len(info.picked_tiles), allocator)
	for tile in info.picked_tiles {
		append(&picked_tiles, tile_id_from_wire(tile))
	}
	cx = Abi_Prepare_Cx_Read {
		prepare_cx_read_backend = {vtable = &abi_prepare_cx_read_vtable},
		host = host,
		handle = handle,
		tiles = tiles,
		picked_tiles = picked_tiles,
		destination = shared_target_info_from_wire(info.destination),
		style_image_version = info.style_image_version,
		image_pixels = make([dynamic][dynamic]u8, allocator),
	}
	return cx, info.resources_handle
}

@(private)
abi_prepare_cx_read_destroy :: proc(self: ^Abi_Prepare_Cx_Read) {
	support.destroy_list(&self.tiles, abi_tile_destroy)
	delete(self.picked_tiles)
	for pixels in self.image_pixels {
		delete(pixels)
	}
	delete(self.image_pixels)
	self^ = {}
}

// `backend` is an `Abi_Prepare_Cx_Read`'s `prepare_cx_read_backend`, whose
// vtable begins with a `Paint_Resources_Backend`'s. The resource's handle is
// from `context.allocator`, which must be thread-safe; free it with
// `mln_plugin.loaded_resource_destroy`.
@(private = "file")
abi_prepare_cx_read_paint_resource :: proc(
	backend: ^mln_plugin.Paint_Resources_Backend,
	paint_slot: u32,
) -> ^mln_plugin.Loaded_Resource {
	self := container_of(
		(^mln_plugin.Prepare_Cx_Read_Backend)(backend),
		Abi_Prepare_Cx_Read,
		"prepare_cx_read_backend",
	)
	return host_call_loaded_resource(self.host, .Paint_Resource, self.handle, paint_slot)
}

@(private = "file")
abi_prepare_cx_read_tile_count :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend) -> int {
	return len(container_of(backend, Abi_Prepare_Cx_Read, "prepare_cx_read_backend").tiles)
}

// The result borrows `backend`.
@(private = "file")
abi_prepare_cx_read_tile :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend, index: int) -> ^mln_plugin.Tile {
	return tile_at(container_of(backend, Abi_Prepare_Cx_Read, "prepare_cx_read_backend").tiles[:], index)
}

// Returns memory from `allocator`.
@(private = "file")
abi_prepare_cx_read_picked_tiles :: proc(
	backend: ^mln_plugin.Prepare_Cx_Read_Backend,
	allocator: runtime.Allocator,
) -> []mln_plugin.Tile_Id {
	self := container_of(backend, Abi_Prepare_Cx_Read, "prepare_cx_read_backend")
	return slice.clone(self.picked_tiles[:], allocator)
}

@(private = "file")
abi_prepare_cx_read_destination_info :: proc(
	backend: ^mln_plugin.Prepare_Cx_Read_Backend,
) -> mln_plugin.Shared_Target_Info {
	return container_of(backend, Abi_Prepare_Cx_Read, "prepare_cx_read_backend").destination
}

@(private = "file")
abi_prepare_cx_read_style_image_version :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend) -> u64 {
	return container_of(backend, Abi_Prepare_Cx_Read, "prepare_cx_read_backend").style_image_version
}

@(private = "file")
abi_prepare_cx_read_style_image_info :: proc(
	backend: ^mln_plugin.Prepare_Cx_Read_Backend,
	name: string,
) -> (
	info: mln_plugin.Style_Image_Info,
	ok: bool,
) {
	self := container_of(backend, Abi_Prepare_Cx_Read, "prepare_cx_read_backend")
	req := mln_plugin_abi.Style_Image_Req {
		name           = name, // Borrowed for the call.
		include_pixels = false,
	}
	info_opt, err := host_call_value(
		self.host,
		Maybe(mln_plugin_abi.Wire_Style_Image_Info),
		.Prepare_Cx_Style_Image,
		self.handle,
		&req,
		nil,
	)
	if err != nil {
		return {}, false
	}
	wire := info_opt.? or_return
	return style_image_info_from_wire(wire), true
}

// The result borrows `backend`: it is valid until the context is destroyed. nil
// when the style has no such image, not nil when the image is empty.
@(private = "file")
abi_prepare_cx_read_style_image_pixels :: proc(backend: ^mln_plugin.Prepare_Cx_Read_Backend, name: string) -> []u8 {
	self := container_of(backend, Abi_Prepare_Cx_Read, "prepare_cx_read_backend")
	req := mln_plugin_abi.Style_Image_Req {
		name           = name, // Borrowed for the call.
		include_pixels = true,
	}
	info_opt, payload, err := host_client_call_wire(
		self.host,
		Maybe(mln_plugin_abi.Wire_Style_Image_Info),
		.Prepare_Cx_Style_Image,
		self.handle,
		&req,
		nil,
		self.image_pixels.allocator,
	)
	if err != nil || info_opt == nil {
		delete(payload)
		return nil
	}
	append(&self.image_pixels, payload)
	return payload[:] if len(payload) > 0 else empty_bytes[:0]
}

// One type serves every plugin: its tile resources are erased.
@(private)
Abi_Prepare_Cx :: struct {
	prepare_cx_backend: mln_plugin.Prepare_Cx_Backend,
	host:               Host_Client,
	handle:             u64, // Borrowed: valid until the host's call returns.
	resources:          Abi_Resources,
	// The instance's tile resources, by handle. Borrowed: valid until the host's
	// `Layer_Prepare` call returns.
	tile_resources:     ^map[u64]support.Erased,
}

@(private = "file", rodata)
abi_prepare_cx_vtable := mln_plugin.Prepare_Cx_Backend_VTable {
	resources                    = abi_prepare_cx_resources,
	tile_resources               = abi_prepare_cx_tile_resources,
	tile_resources_and_allocator = abi_prepare_cx_tile_resources_and_allocator,
	take_tile_changes            = abi_prepare_cx_take_tile_changes,
	style_image_texture          = abi_prepare_cx_style_image_texture,
	read_shared_target           = abi_prepare_cx_read_shared_target,
	shared_target_info           = abi_prepare_cx_shared_target_info,
	request_repaint              = abi_prepare_cx_request_repaint,
	request_repaint_after_ns     = abi_prepare_cx_request_repaint_after_ns,
}

// Borrows `tile_resources`.
@(private, require_results)
abi_prepare_cx_make :: proc(
	host: Host_Client,
	handle: u64,
	resources_handle: u64,
	tile_resources: ^map[u64]support.Erased,
) -> Abi_Prepare_Cx {
	return {
		prepare_cx_backend = {vtable = &abi_prepare_cx_vtable},
		host = host,
		handle = handle,
		resources = abi_resources_make(host, resources_handle),
		tile_resources = tile_resources,
	}
}

// 0 when the tile has no resources.
@(private = "file")
abi_prepare_cx_lookup_tile_resources_handle :: proc(
	self: ^Abi_Prepare_Cx,
	tile_id: mln_plugin.Tile_Id,
) -> (
	handle: u64,
	err: mln_plugin.Error,
) {
	req := tile_id_to_wire(tile_id)
	return host_client_call_wire_u64(self.host, .Prepare_Cx_Tile_Resources, self.handle, &req, nil)
}

// The instance's tile resources of `res_handle`; `any{}` for handle 0 or an
// unknown one.
@(private = "file")
abi_prepare_cx_lend_tile_resources :: proc(self: ^Abi_Prepare_Cx, res_handle: u64) -> any {
	if res_handle == 0 {
		return {}
	}
	resources, found := self.tile_resources[res_handle]
	if !found {
		return {}
	}
	return support.erased_lend(resources)
}

// The texture the host has for `name`; nil when it has none or does not answer.
// Its handle is from `context.allocator`.
@(private = "file")
abi_prepare_cx_named_texture :: proc(
	self: ^Abi_Prepare_Cx,
	op: mln_plugin_abi.Host_Op,
	name: string,
) -> ^mln_plugin.Texture {
	req := mln_plugin_abi.Name_Req {
		name = name, // Borrowed for the call.
	}
	info_opt, err := host_call_value(self.host, Maybe(mln_plugin_abi.Texture_Info_Reply), op, self.handle, &req, nil)
	if err != nil {
		return nil
	}
	if meta, ok := info_opt.?; ok {
		return abi_texture_from_info(self.host, meta)
	}
	return nil
}

// The result borrows `backend`.
@(private = "file")
abi_prepare_cx_resources :: proc(backend: ^mln_plugin.Prepare_Cx_Backend) -> ^mln_plugin.Resources {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	return &self.resources.resources_backend
}

// The result borrows the instance's table.
@(private = "file")
abi_prepare_cx_tile_resources :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	tile_id: mln_plugin.Tile_Id,
) -> (
	tile_resources: any,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	res_handle := abi_prepare_cx_lookup_tile_resources_handle(self, tile_id) or_return
	return abi_prepare_cx_lend_tile_resources(self, res_handle), nil
}

// `tile_resources` borrows the instance's table, `resources` borrows `backend`.
@(private = "file")
abi_prepare_cx_tile_resources_and_allocator :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	tile_id: mln_plugin.Tile_Id,
) -> (
	tile_resources: any,
	resources: ^mln_plugin.Resources,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	res_handle := abi_prepare_cx_lookup_tile_resources_handle(self, tile_id) or_return
	slot := abi_prepare_cx_lend_tile_resources(self, res_handle)
	return slot, &self.resources.resources_backend, nil
}

@(private = "file")
abi_prepare_cx_take_tile_changes :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	tile_id: mln_plugin.Tile_Id,
) -> mln_plugin.Tile_Changes {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	req := tile_id_to_wire(tile_id)
	reply, err := host_call_value(
		self.host,
		mln_plugin_abi.U32_Reply,
		.Prepare_Cx_Take_Tile_Changes,
		self.handle,
		&req,
		nil,
	)
	if err != nil {
		return {}
	}
	return mln_plugin.tile_changes_from_bits(reply.value) or_else {}
}

// The texture's handle is from `context.allocator`; free it with
// `mln_plugin.texture_destroy`.
@(private = "file")
abi_prepare_cx_style_image_texture :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	name: string,
) -> ^mln_plugin.Texture {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	return abi_prepare_cx_named_texture(self, .Prepare_Cx_Style_Image_Texture, name)
}

// The texture's handle is from `context.allocator`; free it with
// `mln_plugin.texture_destroy`.
@(private = "file")
abi_prepare_cx_read_shared_target :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	name: string,
) -> ^mln_plugin.Texture {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	return abi_prepare_cx_named_texture(self, .Prepare_Cx_Read_Shared_Target, name)
}

@(private = "file")
abi_prepare_cx_shared_target_info :: proc(
	backend: ^mln_plugin.Prepare_Cx_Backend,
	name: string,
) -> (
	info: mln_plugin.Shared_Target_Info,
	ok: bool,
) {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	req := mln_plugin_abi.Name_Req {
		name = name, // Borrowed for the call.
	}
	info_opt, err := host_call_value(
		self.host,
		Maybe(mln_plugin_abi.Wire_Shared_Target_Info),
		.Prepare_Cx_Shared_Target_Info,
		self.handle,
		&req,
		nil,
	)
	if err != nil {
		return {}, false
	}
	wire := info_opt.? or_return
	return shared_target_info_from_wire(wire), true
}

@(private = "file")
abi_prepare_cx_request_repaint :: proc(backend: ^mln_plugin.Prepare_Cx_Backend) {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	req: Maybe(u64) = nil
	_ = host_call_wire(self.host, .Prepare_Cx_Request_Repaint, self.handle, &req, nil)
}

@(private = "file")
abi_prepare_cx_request_repaint_after_ns :: proc(backend: ^mln_plugin.Prepare_Cx_Backend, delay_ns: u64) {
	self := container_of(backend, Abi_Prepare_Cx, "prepare_cx_backend")
	req: Maybe(u64) = delay_ns
	_ = host_call_wire(self.host, .Prepare_Cx_Request_Repaint, self.handle, &req, nil)
}

// Tile build context and tile geometry builder

// Free it with `abi_tile_build_cx_destroy`.
@(private)
Abi_Tile_Build_Cx :: struct {
	tile_build_cx_backend: mln_plugin.Tile_Build_Cx,
	host:                  Host_Client,
	handle:                u64, // Borrowed: valid until the host's call returns.
	tile_id:               mln_plugin.Tile_Id,
	zoom:                  f64,
	mode:                  mln_plugin.Map_Mode,
	pixel_ratio:           f32,
	first_load:            bool,
	feature_count:         int,
	layers:                [dynamic]Abi_Evaluated_Layer, // Owned.
	last_layout_str:       string, // Owned.
	last_layout_resource:  [dynamic]u8, // Owned.
	allocator:             runtime.Allocator, // of `last_layout_str`
}

@(private = "file", rodata)
abi_tile_build_cx_vtable := mln_plugin.Tile_Build_Cx_VTable {
	tile_id                      = abi_tile_build_cx_tile_id,
	zoom                         = abi_tile_build_cx_zoom,
	mode                         = abi_tile_build_cx_mode,
	pixel_ratio                  = abi_tile_build_cx_pixel_ratio,
	first_load                   = abi_tile_build_cx_first_load,
	layer_count                  = abi_tile_build_cx_layer_count,
	layer                        = abi_tile_build_cx_layer,
	eval_layout_f32              = abi_tile_build_cx_eval_layout_f32,
	eval_layout_bool             = abi_tile_build_cx_eval_layout_bool,
	eval_layout_color            = abi_tile_build_cx_eval_layout_color,
	eval_layout_vec2             = abi_tile_build_cx_eval_layout_vec2,
	eval_layout_lat_lng          = abi_tile_build_cx_eval_layout_lat_lng,
	eval_layout_rotation_degrees = abi_tile_build_cx_eval_layout_rotation_degrees,
	eval_layout_str              = abi_tile_build_cx_eval_layout_str,
	eval_layout_enum             = abi_tile_build_cx_eval_layout_enum,
	eval_draw_resource           = abi_tile_build_cx_eval_draw_resource,
	eval_layout_resource         = abi_tile_build_cx_eval_layout_resource,
	feature_count                = abi_tile_build_cx_feature_count,
	load_feature                 = abi_tile_build_cx_load_feature,
	feature_ring                 = abi_tile_build_cx_feature_ring,
	ground_frames                = abi_tile_build_cx_ground_frames,
	populate_binders             = abi_tile_build_cx_populate_binders,
	index_current_feature        = abi_tile_build_cx_index_current_feature,
	depend_on_image              = abi_tile_build_cx_depend_on_image,
}

// Reads the context's metadata from the host; when the host does not answer, a
// context with no layers and no features.
@(private, require_results)
abi_tile_build_cx_make :: proc(host: Host_Client, handle: u64, allocator := context.allocator) -> Abi_Tile_Build_Cx {
	info, err := host_call_value_no_req(host, mln_plugin_abi.Tile_Build_Cx_Info_Reply, .Tile_Build_Cx_Info, handle)
	defer mln_plugin_abi.tile_build_cx_info_reply_destroy(&info)
	if err != nil {
		mln_plugin_abi.tile_build_cx_info_reply_destroy(&info)
		info.mode = .Continuous
		info.pixel_ratio = 1.0
	}
	layers := make([dynamic]Abi_Evaluated_Layer, 0, len(info.layer_handles), allocator)
	for h in info.layer_handles {
		append(&layers, abi_evaluated_layer_make(host, h, allocator))
	}
	return {
		tile_build_cx_backend = {vtable = &abi_tile_build_cx_vtable},
		host = host,
		handle = handle,
		tile_id = tile_id_from_wire(info.tile_id),
		zoom = info.zoom,
		mode = map_mode_from_wire(info.mode),
		pixel_ratio = info.pixel_ratio,
		first_load = info.first_load,
		feature_count = int(info.feature_count),
		layers = layers,
		last_layout_resource = make([dynamic]u8, allocator),
		allocator = allocator,
	}
}

@(private)
abi_tile_build_cx_destroy :: proc(self: ^Abi_Tile_Build_Cx) {
	support.destroy_list(&self.layers, abi_evaluated_layer_destroy)
	delete(self.last_layout_str, self.allocator)
	delete(self.last_layout_resource)
	self^ = {}
}

// Returns memory from `host_call_allocator(allocator)`; free the reply with
// `mln_plugin_abi.property_value_reply_destroy`.
@(private = "file")
abi_tile_build_cx_eval_layout :: proc(
	self: ^Abi_Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
	kind: mln_plugin_abi.Layout_Value_Kind,
	allocator := context.allocator,
) -> (
	reply: mln_plugin_abi.Property_Value_Reply,
	err: mln_plugin.Error,
) {
	req := mln_plugin_abi.Tile_Build_Eval_Layout_Req {
		layer_index         = u32_argument(layer_index, "layer_index") or_return,
		layout_slot         = layout_slot,
		for_current_feature = for_current_feature,
		kind                = kind,
	}
	return host_call_property_value(self.host, .Tile_Build_Cx_Eval_Layout, self.handle, &req, nil, allocator)
}

@(private = "file")
abi_tile_build_cx_tile_id :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Tile_Id {
	return container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend").tile_id
}

@(private = "file")
abi_tile_build_cx_zoom :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> f64 {
	return container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend").zoom
}

@(private = "file")
abi_tile_build_cx_mode :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Map_Mode {
	return container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend").mode
}

@(private = "file")
abi_tile_build_cx_pixel_ratio :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> f32 {
	return container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend").pixel_ratio
}

@(private = "file")
abi_tile_build_cx_first_load :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> bool {
	return container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend").first_load
}

@(private = "file")
abi_tile_build_cx_layer_count :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> int {
	return len(container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend").layers)
}

// The result borrows `backend`.
@(private = "file")
abi_tile_build_cx_layer :: proc(backend: ^mln_plugin.Tile_Build_Cx, index: int) -> ^mln_plugin.Evaluated_Layer {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	if index < 0 || index >= len(self.layers) {
		return nil
	}
	return &self.layers[index].evaluated_layer_backend
}

@(private = "file")
abi_tile_build_cx_eval_layout_f32 :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(self, layer_index, layout_slot, for_current_feature, .F32) or_return
	return property_value_reply_as(f32, reply, "eval_layout_f32")
}

@(private = "file")
abi_tile_build_cx_eval_layout_bool :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: bool,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(self, layer_index, layout_slot, for_current_feature, .Bool) or_return
	return property_value_reply_as(bool, reply, "eval_layout_bool")
}

@(private = "file")
abi_tile_build_cx_eval_layout_color :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: mln_plugin.Color,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(self, layer_index, layout_slot, for_current_feature, .Color) or_return
	color := property_value_reply_as(mln_plugin_abi.Wire_Color, reply, "eval_layout_color") or_return
	return color_from_wire(color), nil
}

@(private = "file")
abi_tile_build_cx_eval_layout_vec2 :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: [2]f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(self, layer_index, layout_slot, for_current_feature, .Vec2) or_return
	v := property_value_reply_as(mln_plugin_abi.Wire_Vec2, reply, "eval_layout_vec2") or_return
	return vec2_from_wire(v), nil
}

@(private = "file")
abi_tile_build_cx_eval_layout_lat_lng :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: mln_plugin.Lat_Lng,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(self, layer_index, layout_slot, for_current_feature, .Lat_Lng) or_return
	ll := property_value_reply_as(mln_plugin_abi.Wire_Lat_Lng, reply, "eval_layout_lat_lng") or_return
	return lat_lng_from_wire(ll), nil
}

@(private = "file")
abi_tile_build_cx_eval_layout_rotation_degrees :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		.Rotation_Degrees,
	) or_return
	return property_value_reply_as(f32, reply, "eval_layout_rotation_degrees")
}

// The result borrows `backend`: it is valid until the next `eval_layout_str`.
@(private = "file")
abi_tile_build_cx_eval_layout_str :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: string,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(
		self,
		layer_index,
		layout_slot,
		for_current_feature,
		.String,
		self.allocator,
	) or_return
	text := property_value_reply_as(string, reply, "eval_layout_str", self.allocator) or_return
	delete(self.last_layout_str, self.allocator)
	self.last_layout_str = text
	return text, nil
}

@(private = "file")
abi_tile_build_cx_eval_layout_enum :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: u32,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	reply := abi_tile_build_cx_eval_layout(self, layer_index, layout_slot, for_current_feature, .Enum) or_return
	return property_value_reply_as(u32, reply, "eval_layout_enum")
}

@(private = "file")
abi_tile_build_cx_eval_draw_resource :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: Maybe(u32),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	req := mln_plugin_abi.Tile_Build_Resource_Req {
		layer_index         = u32_argument(layer_index, "layer_index") or_return,
		layout_slot         = layout_slot,
		for_current_feature = for_current_feature,
	}
	return host_call_value(self.host, Maybe(u32), .Tile_Build_Cx_Eval_Draw_Resource, self.handle, &req, nil)
}

// The result borrows `backend`: it is valid until the next
// `eval_layout_resource`.
@(private = "file")
abi_tile_build_cx_eval_layout_resource :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	layer_index: int,
	layout_slot: u32,
	for_current_feature: bool,
) -> (
	value: Maybe(mln_plugin.Layout_Resource),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	req := mln_plugin_abi.Tile_Build_Resource_Req {
		layer_index         = u32_argument(layer_index, "layer_index") or_return,
		layout_slot         = layout_slot,
		for_current_feature = for_current_feature,
	}
	id_opt, payload := host_client_call_wire(
		self.host,
		Maybe(u64),
		.Tile_Build_Cx_Eval_Layout_Resource,
		self.handle,
		&req,
		nil,
		self.allocator,
	) or_return
	id, ok := id_opt.?
	if !ok {
		delete(payload)
		return nil, nil
	}
	delete(self.last_layout_resource)
	self.last_layout_resource = payload
	return mln_plugin.Layout_Resource{id = mln_plugin.Resource_Id(id), bytes = payload[:]}, nil
}

@(private = "file")
abi_tile_build_cx_feature_count :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> int {
	return container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend").feature_count
}

// Returns memory from `allocator`; free with
// `mln_plugin.loaded_feature_info_destroy`.
@(private = "file")
abi_tile_build_cx_load_feature :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	selected_index: int,
	allocator: runtime.Allocator,
) -> (
	info: mln_plugin.Loaded_Feature_Info,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	req := mln_plugin_abi.U32_Req {
		value = u32_argument(selected_index, "selected_index") or_return,
	}
	read, call_err := host_call_value(
		self.host,
		mln_plugin_abi.Wire_Loaded_Feature_Info,
		.Tile_Build_Cx_Load_Feature,
		self.handle,
		&req,
		nil,
	)
	defer mln_plugin_abi.wire_loaded_feature_info_destroy(&read, host_call_allocator())
	if call_err != nil {
		return {}, call_err
	}
	info = {
		feature_index = int(read.feature_index),
		feature_type  = feature_type_from_wire(read.feature_type),
		ring_count    = int(read.ring_count),
	}
	if id, ok := &read.id.?; ok {
		info.id = feature_id_from_wire(mln_plugin_abi.wire_feature_id_clone(id, allocator))
	}
	return info, nil
}

// The ring lives in temp memory; nil when there is none, not nil when it is
// empty.
@(private = "file")
abi_tile_build_cx_feature_ring :: proc(backend: ^mln_plugin.Tile_Build_Cx, ring_index: int) -> [][2]i16 {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	return host_call_feature_ring(self.host, .Tile_Build_Cx_Feature_Ring, self.handle, ring_index)
}

@(private = "file")
abi_tile_build_cx_populate_binders :: proc(backend: ^mln_plugin.Tile_Build_Cx, vertex_count: int) -> mln_plugin.Error {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	req := mln_plugin_abi.U32_Req {
		value = u32_argument(vertex_count, "vertex_count") or_return,
	}
	return host_call_wire(self.host, .Tile_Build_Cx_Populate_Binders, self.handle, &req, nil)
}

@(private = "file")
abi_tile_build_cx_index_current_feature :: proc(backend: ^mln_plugin.Tile_Build_Cx) -> mln_plugin.Error {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	return host_client_call_ignoring_reply(self.host, .Tile_Build_Cx_Index_Current_Feature, self.handle, nil, nil)
}

@(private = "file")
abi_tile_build_cx_depend_on_image :: proc(backend: ^mln_plugin.Tile_Build_Cx, name: string) -> mln_plugin.Error {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	req := mln_plugin_abi.Name_Req {
		name = name, // Borrowed for the call.
	}
	return host_call_wire(self.host, .Tile_Build_Cx_Depend_On_Image, self.handle, &req, nil)
}

// Returns memory from `allocator`.
@(private = "file")
abi_tile_build_cx_ground_frames :: proc(
	backend: ^mln_plugin.Tile_Build_Cx,
	points: [][2]i16,
	allocator: runtime.Allocator,
) -> (
	frames: []Maybe(mln_plugin.Ground_Frame),
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Build_Cx, "tile_build_cx_backend")
	payload := mln_plugin_abi.encode_i16_pairs(points)
	defer delete(payload)
	decoded: [dynamic]Maybe([4]f32)
	defer delete(decoded)
	call_err := host_client_call_with(
		self.host,
		.Tile_Build_Cx_Ground_Frames,
		self.handle,
		nil,
		payload[:],
		proc(_, payload: []u8, out: ^[dynamic]Maybe([4]f32)) -> mln_plugin.Error {
			abi_error: mln_plugin_abi.Abi_Error
			out^, abi_error = mln_plugin_abi.decode_ground_frames(payload)
			return abi_err(abi_error)
		},
		&decoded,
	)
	if call_err != nil {
		return nil, call_err
	}
	if len(decoded) != len(points) {
		return nil, mln_plugin.error_invalid_argument("invalid ground frames payload length")
	}
	frames = make([]Maybe(mln_plugin.Ground_Frame), len(decoded), allocator)
	for frame, i in decoded {
		if v, ok := frame.?; ok {
			frames[i] = mln_plugin.Ground_Frame {
				east  = {v[0], v[1]},
				north = {v[2], v[3]},
			}
		}
	}
	return frames, nil
}

@(private)
Abi_Tile_Geometry_Builder :: struct {
	tile_geometry_builder_backend: mln_plugin.Tile_Geometry_Builder,
	host:                          Host_Client,
	handle:                        u64, // Borrowed: valid until the host's call returns.
}

@(private = "file", rodata)
abi_tile_geometry_builder_vtable := mln_plugin.Tile_Geometry_Builder_VTable {
	add_vertices       = abi_tile_geometry_builder_add_vertices,
	add_indexes        = abi_tile_geometry_builder_add_indexes,
	add_draw_range     = abi_tile_geometry_builder_add_draw_range,
	set_metadata       = abi_tile_geometry_builder_set_metadata,
	set_max_elevation  = abi_tile_geometry_builder_set_max_elevation,
	add_collision_item = abi_tile_geometry_builder_add_collision_item,
}

@(private, require_results)
abi_tile_geometry_builder_make :: proc(host: Host_Client, handle: u64) -> Abi_Tile_Geometry_Builder {
	return {tile_geometry_builder_backend = {vtable = &abi_tile_geometry_builder_vtable}, host = host, handle = handle}
}

@(private = "file")
abi_tile_geometry_builder_add_vertices :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	stream: mln_plugin.Vertex_Stream_Id,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	req := mln_plugin_abi.Add_Vertices_Req {
		vertex_count = u32_argument(vertex_count, "vertex_count") or_return,
		stride       = stride,
	}
	reply := host_call_value(
		self.host,
		mln_plugin_abi.U32_Reply,
		.Tile_Geom_Builder_Add_Vertices,
		self.handle,
		&req,
		bytes_,
	) or_return
	return mln_plugin.Vertex_Stream_Id(reply.value), nil
}

@(private = "file")
abi_tile_geometry_builder_add_indexes :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	indexes: []u16,
) -> (
	stream: mln_plugin.Index_Stream_Id,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	payload := mln_plugin_abi.encode_u16_slice(indexes)
	defer delete(payload)
	res := host_client_call_raw(self.host, .Tile_Geom_Builder_Add_Indexes, self.handle, nil, payload[:]) or_return
	defer host_reply_destroy(&res)
	reply, abi_error := mln_plugin_abi.decode_wire(mln_plugin_abi.U32_Reply, res.reply[:])
	abi_err(abi_error) or_return
	return mln_plugin.Index_Stream_Id(reply.value), nil
}

@(private = "file")
abi_tile_geometry_builder_add_draw_range :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	range: mln_plugin.Draw_Range,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	req := draw_range_to_wire(range)
	return host_call_wire(self.host, .Tile_Geom_Builder_Add_Draw_Range, self.handle, &req, nil)
}

@(private = "file")
abi_tile_geometry_builder_set_metadata :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	bytes_: []u8,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	return host_client_call_ignoring_reply(self.host, .Tile_Geom_Builder_Set_Metadata, self.handle, nil, bytes_)
}

@(private = "file")
abi_tile_geometry_builder_set_max_elevation :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	max_elevation: f32,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	req := mln_plugin_abi.encode_f32(max_elevation)
	return host_client_call_ignoring_reply(self.host, .Tile_Geom_Builder_Set_Max_Elevation, self.handle, req[:], nil)
}

@(private = "file")
abi_tile_geometry_builder_add_collision_item :: proc(
	backend: ^mln_plugin.Tile_Geometry_Builder,
	item: mln_plugin.Collision_Item,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Tile_Geometry_Builder, "tile_geometry_builder_backend")
	req := collision_item_to_wire(item)
	return host_call_wire(self.host, .Tile_Geom_Builder_Add_Collision_Item, self.handle, &req, nil)
}

// Resources

// The handles it creates are from `context.allocator`; each belongs to the
// caller, which frees it with its type's `mln_plugin.<type>_destroy`.
@(private)
Abi_Resources :: struct {
	resources_backend: mln_plugin.Resources,
	host:              Host_Client,
	handle:            u64, // Borrowed: valid until the host's call returns.
}

@(private = "file", rodata)
abi_resources_vtable := mln_plugin.Resources_VTable {
	create_program          = abi_resources_create_program,
	create_ground_heights   = abi_resources_create_ground_heights,
	create_vertices         = abi_resources_create_vertices,
	create_dynamic_vertices = abi_resources_create_dynamic_vertices,
	update_vertices         = abi_resources_update_vertices,
	create_indexes          = abi_resources_create_indexes,
	quad_indexes            = abi_resources_quad_indexes,
	create_texture          = abi_resources_create_texture,
	write_texture           = abi_resources_write_texture,
	write_texture_region    = abi_resources_write_texture_region,
	create_target           = abi_resources_create_target,
	target_set_size         = abi_resources_target_set_size,
	target_holds            = abi_resources_target_holds,
	create_mesh             = abi_resources_create_mesh,
	mesh_set_texture        = abi_resources_mesh_set_texture,
	mesh_set_sampler        = abi_resources_mesh_set_sampler,
	mesh_set_paint          = abi_resources_mesh_set_paint,
	mesh_bind_vertices      = abi_resources_mesh_bind_vertices,
	apply_ground_heights    = abi_resources_apply_ground_heights,
}

@(private, require_results)
abi_resources_make :: proc(host: Host_Client, handle: u64) -> Abi_Resources {
	return {resources_backend = {vtable = &abi_resources_vtable}, host = host, handle = handle}
}

// Returns memory from `allocator`; free the binding with
// `mln_plugin_abi.wire_vertex_binding_destroy`.
@(private = "file")
vertex_binding_to_wire :: proc(
	b: ^mln_plugin.Vertex_Binding,
	allocator := context.allocator,
) -> (
	binding: mln_plugin_abi.Wire_Vertex_Binding,
	err: mln_plugin.Error,
) {
	buffer_handle := downcast_vertex_buffer(b.buffer) or_return
	attributes := make([dynamic]mln_plugin_abi.Wire_Vertex_Attribute, 0, len(b.attributes), allocator)
	for a in b.attributes {
		append(
			&attributes,
			mln_plugin_abi.Wire_Vertex_Attribute {
				name = strings.clone(a.name, allocator),
				format = attribute_format_to_wire(a.format),
				offset = a.offset,
			},
		)
	}
	binding = {
		buffer_handle = buffer_handle,
		stride        = b.stride,
		first_vertex  = b.first_vertex,
		attributes    = attributes,
	}
	return binding, nil
}

// The program's handle is from `context.allocator`, which must be thread-safe.
@(private = "file")
abi_resources_create_program :: proc(
	backend: ^mln_plugin.Resources,
	desc: ^mln_plugin.Program_Desc,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	return create_program(self.host, desc)
}

@(private = "file")
abi_resources_create_ground_heights :: proc(
	backend: ^mln_plugin.Resources,
) -> (
	heights: ^mln_plugin.Ground_Heights,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	handle := host_client_call_u64(self.host, .Ground_Heights_Create, self.handle, nil, nil) or_return
	return abi_ground_heights_create(self.host, handle), nil
}

@(private = "file")
abi_resources_create_vertices :: proc(
	backend: ^mln_plugin.Resources,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	buffer: ^mln_plugin.Vertex_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	req := mln_plugin_abi.Create_Vertices_Req {
		vertex_count = u32_argument(vertex_count, "vertex_count") or_return,
		stride       = stride,
	}
	handle := host_client_call_wire_u64(self.host, .Resources_Create_Vertices, self.handle, &req, bytes_) or_return
	return abi_vertex_buffer_create(self.host, handle), nil
}

@(private = "file")
abi_resources_create_dynamic_vertices :: proc(
	backend: ^mln_plugin.Resources,
	bytes_: []u8,
	vertex_count: int,
	stride: u32,
) -> (
	buffer: ^mln_plugin.Vertex_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	req := mln_plugin_abi.Create_Vertices_Req {
		vertex_count = u32_argument(vertex_count, "vertex_count") or_return,
		stride       = stride,
		dynamic_     = true,
	}
	handle := host_client_call_wire_u64(self.host, .Resources_Create_Vertices, self.handle, &req, bytes_) or_return
	return abi_vertex_buffer_create(self.host, handle), nil
}

// False for another host's buffer, or when the host does not answer.
@(private = "file")
abi_resources_update_vertices :: proc(
	backend: ^mln_plugin.Resources,
	buffer: ^mln_plugin.Vertex_Buffer,
	bytes_: []u8,
) -> bool {
	self := container_of(backend, Abi_Resources, "resources_backend")
	vb_handle, err := downcast_vertex_buffer(buffer)
	if err != nil {
		return false
	}
	req := mln_plugin_abi.Handle_Req {
		handle = vb_handle,
	}
	r, call_err := host_call_value(
		self.host,
		mln_plugin_abi.Bool_Reply,
		.Resources_Update_Vertices,
		self.handle,
		&req,
		bytes_,
	)
	return call_err == nil && r.value
}

@(private = "file")
abi_resources_create_indexes :: proc(
	backend: ^mln_plugin.Resources,
	indexes: []u16,
) -> (
	buffer: ^mln_plugin.Index_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	payload := mln_plugin_abi.encode_u16_slice(indexes)
	defer delete(payload)
	handle := host_client_call_u64(self.host, .Resources_Create_Indexes, self.handle, nil, payload[:]) or_return
	return abi_index_buffer_create(self.host, handle), nil
}

@(private = "file")
abi_resources_quad_indexes :: proc(
	backend: ^mln_plugin.Resources,
) -> (
	buffer: ^mln_plugin.Index_Buffer,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	handle := host_client_call_u64(self.host, .Resources_Quad_Indexes, self.handle, nil, nil) or_return
	return abi_index_buffer_create(self.host, handle), nil
}

@(private = "file")
abi_resources_create_texture :: proc(
	backend: ^mln_plugin.Resources,
	format: mln_plugin.Texture_Format,
	sampler: mln_plugin.Sampler_State,
) -> (
	texture: ^mln_plugin.Texture,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	req := mln_plugin_abi.Create_Texture_Req {
		format  = texture_format_to_wire(format),
		sampler = sampler_state_to_wire(sampler),
	}
	info := host_call_value(
		self.host,
		mln_plugin_abi.Texture_Info_Reply,
		.Resources_Create_Texture,
		self.handle,
		&req,
		nil,
	) or_return
	return abi_texture_from_info(self.host, info), nil
}

@(private = "file")
abi_resources_write_texture :: proc(
	backend: ^mln_plugin.Resources,
	texture: ^mln_plugin.Texture,
	data: []u8,
	width: u32,
	height: u32,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	texture_handle := downcast_texture(texture) or_return
	req := mln_plugin_abi.Write_Texture_Req {
		texture_handle = texture_handle,
		width          = width,
		height         = height,
	}
	return host_call_wire(self.host, .Resources_Write_Texture, self.handle, &req, data)
}

@(private = "file")
abi_resources_write_texture_region :: proc(
	backend: ^mln_plugin.Resources,
	texture: ^mln_plugin.Texture,
	data: []u8,
	x: u32,
	y: u32,
	width: u32,
	height: u32,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	texture_handle := downcast_texture(texture) or_return
	req := mln_plugin_abi.Write_Texture_Req {
		texture_handle = texture_handle,
		x              = x,
		y              = y,
		width          = width,
		height         = height,
		is_region      = true,
	}
	return host_call_wire(self.host, .Resources_Write_Texture, self.handle, &req, data)
}

@(private = "file")
abi_resources_create_target :: proc(
	backend: ^mln_plugin.Resources,
	width: u32,
	height: u32,
	channel_type: mln_plugin.Texture_Channel_Type,
	clear_color: mln_plugin.Color,
) -> (
	target: ^mln_plugin.Target,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	req := mln_plugin_abi.Create_Target_Req {
		width        = width,
		height       = height,
		channel_type = texture_channel_type_to_wire(channel_type),
		clear_color  = color_to_wire(clear_color),
	}
	handle := host_client_call_wire_u64(self.host, .Resources_Create_Target, self.handle, &req, nil) or_return
	return abi_target_create(self.host, handle), nil
}

@(private = "file")
abi_resources_target_set_size :: proc(
	backend: ^mln_plugin.Resources,
	target: ^mln_plugin.Target,
	width: u32,
	height: u32,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	target_handle := downcast_target(target) or_return
	req := mln_plugin_abi.Target_Set_Size_Req {
		target_handle = target_handle,
		width         = width,
		height        = height,
	}
	return host_call_wire(self.host, .Resources_Target_Set_Size, self.handle, &req, nil)
}

// False for another host's target, or when the host does not answer.
@(private = "file")
abi_resources_target_holds :: proc(backend: ^mln_plugin.Resources, target: ^mln_plugin.Target) -> bool {
	self := container_of(backend, Abi_Resources, "resources_backend")
	target_handle, err := downcast_target(target)
	if err != nil {
		return false
	}
	req := mln_plugin_abi.Handle_Req {
		handle = target_handle,
	}
	r, call_err := host_call_value(
		self.host,
		mln_plugin_abi.Bool_Reply,
		.Resources_Target_Holds,
		self.handle,
		&req,
		nil,
	)
	return call_err == nil && r.value
}

@(private = "file")
abi_resources_create_mesh :: proc(
	backend: ^mln_plugin.Resources,
	desc: ^mln_plugin.Mesh_Desc,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	self := container_of(backend, Abi_Resources, "resources_backend")
	wire_desc: mln_plugin_abi.Wire_Mesh_Desc
	defer mln_plugin_abi.wire_mesh_desc_destroy(&wire_desc)
	wire_desc.program_handle = downcast_program(desc.program) or_return
	if desc.paint_attributes != nil {
		wire_desc.paint_attributes_handle = downcast_paint_attributes(desc.paint_attributes) or_return
	}
	wire_desc.vertex_bindings = make([dynamic]mln_plugin_abi.Wire_Vertex_Binding, 0, len(desc.vertex_bindings))
	for &b in desc.vertex_bindings {
		append(&wire_desc.vertex_bindings, vertex_binding_to_wire(&b) or_return)
	}
	wire_desc.instance_bindings = make([dynamic]mln_plugin_abi.Wire_Vertex_Binding, 0, len(desc.instance_bindings))
	for &b in desc.instance_bindings {
		append(&wire_desc.instance_bindings, vertex_binding_to_wire(&b) or_return)
	}
	wire_desc.indexes_handle = downcast_index_buffer(desc.indexes) or_return
	wire_desc.vertex_count = u32_argument(desc.vertex_count, "vertex_count") or_return
	wire_desc.texture_handles = make([dynamic]Maybe(u64), mln_plugin.MAX_TEXTURES)
	for binding in desc.textures {
		texture_handle := downcast_texture(binding.texture) or_return
		// In bounds: `program_texture_slot` returns no slot past the maximum.
		slot := &wire_desc.texture_handles[u32(binding.slot)]
		if slot^ != nil {
			return {}, mln_plugin.error_invalid_argumentf("mesh_desc.textures binds slot %d twice", u32(binding.slot))
		}
		slot^ = texture_handle
	}
	wire_desc.projection_variant = projection_variant_to_wire(desc.projection_variant)
	wire_desc.extra_defines = make([dynamic]string, 0, len(desc.extra_defines))
	for define in desc.extra_defines {
		append(&wire_desc.extra_defines, strings.clone(define))
	}
	wire_desc.color_mode = color_mode_to_wire(desc.color_mode)
	wire_desc.cull_face_mode = cull_face_mode_to_wire(desc.cull_face_mode)
	wire_desc.draw_mode = draw_mode_to_wire(desc.draw_mode)
	wire_desc.ranges = make([dynamic]mln_plugin_abi.Wire_Draw_Range, 0, len(desc.ranges))
	for range in desc.ranges {
		append(&wire_desc.ranges, draw_range_to_wire(range))
	}
	info := host_call_value(
		self.host,
		mln_plugin_abi.Mesh_Info_Reply,
		.Resources_Create_Mesh,
		self.handle,
		&wire_desc,
		nil,
	) or_return
	return abi_mesh_create(self.host, info.handle, info.seq), nil
}

// `texture` nil clears the slot.
@(private = "file")
abi_resources_mesh_set_texture :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	slot: mln_plugin.Texture_Slot,
	texture: ^mln_plugin.Texture,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	req: mln_plugin_abi.Mesh_Set_Texture_Req
	req.mesh_handle = downcast_mesh(mesh) or_return
	if texture != nil {
		req.texture_handle = downcast_texture(texture) or_return
	}
	req.slot = u32(slot)
	return host_call_wire(self.host, .Resources_Mesh_Set_Texture, self.handle, &req, nil)
}

@(private = "file")
abi_resources_mesh_set_sampler :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	slot: mln_plugin.Texture_Slot,
	sampler: mln_plugin.Sampler_State,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	mesh_handle := downcast_mesh(mesh) or_return
	req := mln_plugin_abi.Mesh_Set_Sampler_Req {
		mesh_handle = mesh_handle,
		slot        = u32(slot),
		sampler     = sampler_state_to_wire(sampler),
	}
	return host_call_wire(self.host, .Resources_Mesh_Set_Sampler, self.handle, &req, nil)
}

@(private = "file")
abi_resources_mesh_set_paint :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	paint: ^mln_plugin.Paint_Attributes,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	mesh_handle := downcast_mesh(mesh) or_return
	paint_handle := downcast_paint_attributes(paint) or_return
	req := mln_plugin_abi.Mesh_Set_Paint_Req {
		mesh_handle  = mesh_handle,
		paint_handle = paint_handle,
	}
	return host_call_wire(self.host, .Resources_Mesh_Set_Paint, self.handle, &req, nil)
}

@(private = "file")
abi_resources_mesh_bind_vertices :: proc(
	backend: ^mln_plugin.Resources,
	mesh: ^mln_plugin.Mesh,
	binding: ^mln_plugin.Vertex_Binding,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	mesh_handle := downcast_mesh(mesh) or_return
	wire_binding := vertex_binding_to_wire(binding) or_return
	req := mln_plugin_abi.Mesh_Bind_Vertices_Req {
		mesh_handle = mesh_handle,
		binding     = wire_binding,
	}
	defer mln_plugin_abi.mesh_bind_vertices_req_destroy(&req)
	return host_call_wire(self.host, .Resources_Mesh_Bind_Vertices, self.handle, &req, nil)
}

@(private = "file")
abi_resources_apply_ground_heights :: proc(
	backend: ^mln_plugin.Resources,
	heights: ^mln_plugin.Ground_Heights,
	mesh: ^mln_plugin.Mesh,
	frame: ^mln_plugin.Frame,
	tile_id: mln_plugin.Tile_Id,
	attribute_name: string,
	centers: [][2]i16,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Resources, "resources_backend")
	gh_handle := downcast_ground_heights(heights) or_return
	mesh_handle := downcast_mesh(mesh) or_return
	frame_handle := downcast_frame(frame) or_return
	req := mln_plugin_abi.Ground_Heights_Apply_Req {
		mesh_handle      = mesh_handle,
		resources_handle = self.handle,
		frame_handle     = frame_handle,
		tile_id          = tile_id_to_wire(tile_id),
		attribute_name   = attribute_name, // Borrowed for the call.
	}
	if !mln_plugin.frame_info(frame).has_ground {
		return host_call_wire(self.host, .Ground_Heights_Apply, gh_handle, &req, nil)
	}
	payload := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&payload)
	reserve(&payload, len(centers) * 4)
	for pt in centers {
		bytes := transmute([4]u8)[2]i16le{i16le(pt.x), i16le(pt.y)}
		append(&payload, ..bytes[:])
	}
	return host_call_wire(self.host, .Ground_Heights_Apply, gh_handle, &req, payload[:])
}

// Draws and draw group

@(private)
Abi_Draw_Group :: struct {
	draw_group_backend: mln_plugin.Draw_Group,
	host:               Host_Client,
	draws_handle:       u64, // Borrowed: valid until the host's call returns.
	// nil: the main group; `mln_plugin_abi.SHADOW_DRAW_GROUP`: the shadow
	// casters' group; else an offscreen target's.
	target_handle:      Maybe(u64),
}

@(private = "file", rodata)
abi_draw_group_vtable := mln_plugin.Draw_Group_VTable {
	push          = abi_draw_group_push,
	push_at       = abi_draw_group_push_at,
	set_block     = abi_draw_group_set_block,
	set_composite = abi_draw_group_set_composite,
}

// The group of a sprite's frame, which `draws_handle` names itself.
@(private, require_results)
abi_draw_group_make_sprite :: proc(host: Host_Client, draws_handle: u64) -> Abi_Draw_Group {
	return {draw_group_backend = {vtable = &abi_draw_group_vtable}, host = host, draws_handle = draws_handle}
}

// Queues one draw, with `blocks` one after the other as its payload.
@(private = "file")
abi_draw_group_push_impl :: proc(
	self: ^Abi_Draw_Group,
	mesh: ^mln_plugin.Mesh,
	tile: Maybe(mln_plugin_abi.Tile_Draw_At),
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	mesh_handle := downcast_mesh(mesh) or_return
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	abi_err(
		mln_plugin_abi.encode_draws_push_req_into(
			(^[dynamic]u8)(&req_buf),
			self.target_handle,
			mesh_handle,
			tile,
			draw_options_to_wire(options),
			blocks,
		),
	) or_return
	switch len(blocks) {
	case 0:
		return host_client_call_ignoring_reply(self.host, .Draws_Push, self.draws_handle, req_buf[:], nil)
	case 1:
		return host_client_call_ignoring_reply(self.host, .Draws_Push, self.draws_handle, req_buf[:], blocks[0])
	case:
		total_len := 0
		for block in blocks {
			total_len += len(block)
		}
		payload := mln_plugin_abi.scratch_buf_take()
		defer mln_plugin_abi.scratch_buf_destroy(&payload)
		reserve(&payload, total_len)
		for block in blocks {
			append(&payload, ..block)
		}
		return host_client_call_ignoring_reply(self.host, .Draws_Push, self.draws_handle, req_buf[:], payload[:])
	}
}

@(private = "file")
abi_draw_group_push :: proc(
	backend: ^mln_plugin.Draw_Group,
	mesh: ^mln_plugin.Mesh,
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Draw_Group, "draw_group_backend")
	return abi_draw_group_push_impl(self, mesh, nil, options, blocks)
}

@(private = "file")
abi_draw_group_push_at :: proc(
	backend: ^mln_plugin.Draw_Group,
	mesh: ^mln_plugin.Mesh,
	tile_id: mln_plugin.Tile_Id,
	projection: ^mln_plugin.Projection_Ubo,
	options: mln_plugin.Draw_Options,
	blocks: [][]u8,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Draw_Group, "draw_group_backend")
	tile := mln_plugin_abi.Tile_Draw_At {
		tile_id    = tile_id_to_wire(tile_id),
		projection = projection_ubo_to_wire(projection),
	}
	return abi_draw_group_push_impl(self, mesh, tile, options, blocks)
}

@(private = "file")
abi_draw_group_set_block :: proc(
	backend: ^mln_plugin.Draw_Group,
	program: ^mln_plugin.Program,
	buffer_name: string,
	bytes_: []u8,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Draw_Group, "draw_group_backend")
	program_handle := downcast_program(program) or_return
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	abi_err(
		mln_plugin_abi.encode_draws_set_block_req_into(
			(^[dynamic]u8)(&req_buf),
			self.target_handle,
			program_handle,
			buffer_name,
		),
	) or_return
	return host_client_call_ignoring_reply(self.host, .Draws_Set_Block, self.draws_handle, req_buf[:], bytes_)
}

@(private = "file")
abi_draw_group_set_composite :: proc(
	backend: ^mln_plugin.Draw_Group,
	composite: mln_plugin.Composite,
) -> mln_plugin.Error {
	self := container_of(backend, Abi_Draw_Group, "draw_group_backend")
	req := mln_plugin_abi.Draws_Set_Composite_Req {
		target_handle = self.target_handle,
		composite     = composite_to_wire(composite),
	}
	return host_call_wire(self.host, .Draws_Set_Composite, self.draws_handle, &req, nil)
}

@(private)
Abi_Draws :: struct {
	draws_backend: mln_plugin.Draws,
	host:          Host_Client,
	handle:        u64, // Borrowed: valid until the host's call returns.
	main_group:    Abi_Draw_Group,
	shadow_group:  Abi_Draw_Group,
	target_group:  Abi_Draw_Group, // the one the last `target` call lent
}

@(private = "file", rodata)
abi_draws_vtable := mln_plugin.Draws_VTable {
	main   = abi_draws_main,
	shadow = abi_draws_shadow,
	target = abi_draws_target,
	lend   = abi_draws_lend,
}

@(private, require_results)
abi_draws_make :: proc(host: Host_Client, handle: u64) -> Abi_Draws {
	group := Abi_Draw_Group {
		draw_group_backend = {vtable = &abi_draw_group_vtable},
		host = host,
		draws_handle = handle,
	}
	draws := Abi_Draws {
		draws_backend = {vtable = &abi_draws_vtable},
		host = host,
		handle = handle,
		main_group = group,
		shadow_group = group,
		target_group = group,
	}
	draws.shadow_group.target_handle = mln_plugin_abi.SHADOW_DRAW_GROUP
	return draws
}

// The result borrows `backend`.
@(private = "file")
abi_draws_main :: proc(backend: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
	self := container_of(backend, Abi_Draws, "draws_backend")
	return &self.main_group.draw_group_backend
}

// The result borrows `backend`.
@(private = "file")
abi_draws_shadow :: proc(backend: ^mln_plugin.Draws) -> ^mln_plugin.Draw_Group {
	self := container_of(backend, Abi_Draws, "draws_backend")
	return &self.shadow_group.draw_group_backend
}

// The result borrows `backend`: it is valid until the next `target`. The main
// group for another host's target.
@(private = "file")
abi_draws_target :: proc(backend: ^mln_plugin.Draws, target: ^mln_plugin.Target) -> ^mln_plugin.Draw_Group {
	self := container_of(backend, Abi_Draws, "draws_backend")
	self.target_group.target_handle = nil
	if handle, err := downcast_target(target); err == nil {
		self.target_group.target_handle = handle
	}
	return &self.target_group.draw_group_backend
}

@(private = "file")
abi_draws_lend :: proc(backend: ^mln_plugin.Draws, at: mln_plugin.Lend_At) -> mln_plugin.Error {
	self := container_of(backend, Abi_Draws, "draws_backend")
	req := mln_plugin_abi.lend_at_pod_to_bytes(lend_at_to_pod(at))
	return host_client_call_ignoring_reply(self.host, .Draws_Lend, self.handle, req[:], nil)
}

// Context downcasting helpers: the host's handle, or an error for an object
// another host lent.

@(private = "file")
downcast_resources :: proc(res: ^mln_plugin.Resources) -> (handle: u64, err: mln_plugin.Error) {
	if res == nil || res.vtable != &abi_resources_vtable {
		return 0, mln_plugin.error_invalid_argument("resources handle does not belong to the Plugin ABI host")
	}
	return container_of(res, Abi_Resources, "resources_backend").handle, nil
}

@(private = "file")
downcast_evaluated :: proc(layer: ^mln_plugin.Evaluated_Layer) -> (handle: u64, err: mln_plugin.Error) {
	if layer == nil || layer.vtable != &abi_evaluated_layer_vtable {
		return 0, mln_plugin.error_invalid_argument("evaluated layer handle does not belong to the Plugin ABI host")
	}
	return container_of(layer, Abi_Evaluated_Layer, "evaluated_layer_backend").handle, nil
}

@(private = "file")
downcast_frame :: proc(frame: ^mln_plugin.Frame) -> (handle: u64, err: mln_plugin.Error) {
	if frame == nil || frame.vtable != &abi_frame_vtable {
		return 0, mln_plugin.error_invalid_argument("frame handle does not belong to the Plugin ABI host")
	}
	return container_of(frame, Abi_Frame, "frame_backend").handle, nil
}
