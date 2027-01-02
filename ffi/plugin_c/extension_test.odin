#+test
#+private file
package mln_ffi_plugin_c

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

@(test)
extension__tests__member_value_lookup_rejects_mismatched_registration_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	handle := insert_member_value(42, support.erased_make(u32(123)))
	matched := lookup_member_value({registration_id = 42, value_handle = handle})
	value, ok := support.arc_erased_get(matched, u32)
	if testing.expect(t, ok) {
		testing.expect_value(t, value^, 123)
	}
	support.arc_release(matched)

	mismatched := lookup_member_value({registration_id = 99, value_handle = handle})
	testing.expect(t, mismatched == nil, "colliding handle from another registration must not resolve")

	remove_member_value(handle)
	testing.expect(t, lookup_member_value({registration_id = 42, value_handle = handle}) == nil)
}

// What the types of extension.odin, layer.odin, layer_handles.odin,
// layer_context.odin and layer_query.odin release when they are destroyed, over
// a host of the test's own.

// One call the guest made to a `Fake_Host`.
Fake_Call :: struct {
	op:     mln_plugin_abi.Host_Op,
	handle: u64,
}

// A plugin host that answers registrations, the calls that create a handle and
// those that read a context, and refuses the others. It must not move while a
// client of it lives.
Fake_Host :: struct {
	ctx:          runtime.Context, // the test's
	refuses:      bool, // every call
	calls:        [dynamic]Fake_Call, // Owned.
	// The callbacks the last registration or after-GPU push passed.
	callbacks:    mln_plugin_abi.Registration_Callbacks,
	// What it answers a member lookup with.
	member_value: mln_plugin_abi.Member_Value_Ref,
	// The payload of the last `.Tile_Paint_Attributes`: its first `map_keys_len`
	// bytes.
	map_keys:     [16]u8,
	map_keys_len: int,
	// The request and payload of the last feature-transform edit, their first
	// `request_len` and `payload_len` bytes.
	request:      [64]u8,
	request_len:  int,
	payload:      [64]u8,
	payload_len:  int,
}

// What `Fake_Host` answers the calls that create a handle with.
COMPILED_EXPR :: 31
TARGET_TEXTURE :: mln_plugin_abi.Texture_Info_Reply {
	handle = 32,
	id     = 5,
}
AFTER_GPU_CLONE :: 33
WEAK_RESOURCE :: 34
PAINT_ATTRIBUTES :: 35

// The handles of the contexts it answers another context's metadata with.
CONTEXT_TILE :: 41
CONTEXT_GEOMETRY :: 42
CONTEXT_LAYER :: 43

fake_host_client :: proc(host: ^Fake_Host) -> Host_Client {
	host.ctx = context
	host.calls = make([dynamic]Fake_Call)
	return {context_ = host, call = fake_host_call}
}

fake_host_call :: proc "c" (
	host_context: rawptr,
	opcode: u32,
	handle: u64,
	request: mln_plugin_abi.Buffer_View,
	payload: mln_plugin_abi.Buffer_View,
	out_reply: ^mln_plugin_abi.Reply_Writer,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	host := (^Fake_Host)(host_context)
	context = host.ctx
	op := mln_plugin_abi.Host_Op(opcode)
	append(&host.calls, Fake_Call{op, handle})
	if host.refuses {
		return .Invalid_State
	}
	#partial switch op {
	case .Register_Layer, .Register_Member, .Register_Feature_Transform:
		runtime.mem_copy(&host.callbacks, payload.data, size_of(host.callbacks))
		return reply_u64(out_reply, 7)
	case .After_Gpu_Push:
		runtime.mem_copy(&host.callbacks, payload.data, size_of(host.callbacks))
	case .Expr_Compile:
		return reply_u64(out_reply, COMPILED_EXPR)
	case .Target_Texture:
		return reply_wire(out_reply, Maybe(mln_plugin_abi.Texture_Info_Reply)(TARGET_TEXTURE))
	case .After_Gpu_Clone:
		return reply_u64(out_reply, AFTER_GPU_CLONE)
	case .Loaded_Resource_Downgrade:
		return reply_u64(out_reply, WEAK_RESOURCE)
	case .Weak_Resource_Is_Alive:
		return reply_wire(out_reply, mln_plugin_abi.Bool_Reply{true})
	case .Loaded_Resource_Buffer:
		return reply_wire(out_reply, mln_plugin_abi.Bool_Reply{true}, {1, 2, 3})
	case .Loaded_Resource_Image:
		meta := mln_plugin_abi.Decoded_Image_Meta {
			width  = 1,
			height = 1,
			alpha  = .Straight,
		}
		return reply_wire(out_reply, Maybe(mln_plugin_abi.Decoded_Image_Meta)(meta), {4, 5, 6, 7})
	case .Evaluated_Layer_Id:
		return reply_wire(out_reply, mln_plugin_abi.String_Reply{"roads"})
	case .Evaluated_Layer_Paint, .Tile_Build_Cx_Eval_Layout:
		return reply_wire(out_reply, mln_plugin_abi.Property_Value_Reply(string("round")))
	case .Evaluated_Layer_Member:
		return reply_wire(out_reply, mln_plugin_abi.Optional_Member_Value_Reply{host.member_value})
	case .Frame_Collision_Shapes:
		return reply_wire(out_reply, one_of(mln_plugin_abi.Wire_Collision_Shape{placed = true}))
	case .Update_Cx_Info:
		reply := mln_plugin_abi.Update_Cx_Info_Reply {
			source_max_zoom = 14,
			tile_handles    = one_of(u64(CONTEXT_TILE)),
		}
		return reply_wire(out_reply, reply)
	case .Prepare_Cx_Info:
		reply := mln_plugin_abi.Prepare_Cx_Info_Reply {
			resources_handle = 5,
			tile_handles     = one_of(u64(CONTEXT_TILE)),
			picked_tiles     = one_of(mln_plugin_abi.Wire_Tile_Id{canonical_z = 3}),
		}
		return reply_wire(out_reply, reply)
	case .Prepare_Cx_Style_Image:
		info := mln_plugin_abi.Wire_Style_Image_Info {
			width       = 1,
			height      = 1,
			pixel_ratio = 1,
		}
		return reply_wire(out_reply, Maybe(mln_plugin_abi.Wire_Style_Image_Info)(info), {1, 2, 3, 4})
	case .Tile_Info:
		return reply_wire(out_reply, mln_plugin_abi.Tile_Info_Reply{geometry_handle = CONTEXT_GEOMETRY})
	case .Tile_Raster_Info:
		meta := mln_plugin_abi.Raster_Tile_Meta {
			image_id = 6,
			width    = 1,
			height   = 1,
		}
		return reply_wire(out_reply, Maybe(mln_plugin_abi.Raster_Tile_Meta)(meta), {5, 6, 7, 8})
	case .Tile_Paint_Attributes:
		host.map_keys_len = copy(host.map_keys[:], ([^]u8)(payload.data)[:payload.size])
		return reply_wire(out_reply, Maybe(u64)(PAINT_ATTRIBUTES))
	case .Tile_Geometry_Info:
		reply := mln_plugin_abi.Tile_Geometry_Info_Reply {
			vertex_streams = one_of(mln_plugin_abi.Vertex_Stream_Info{count = 4, stride = 8}),
			index_counts   = one_of(u32(6)),
			draw_ranges    = one_of(mln_plugin_abi.Wire_Draw_Range{index_count = 6}),
		}
		return reply_wire(out_reply, reply, {9})
	case .Tile_Build_Cx_Info:
		return reply_wire(
			out_reply,
			mln_plugin_abi.Tile_Build_Cx_Info_Reply{layer_handles = one_of(u64(CONTEXT_LAYER))},
		)
	case .Tile_Build_Cx_Eval_Layout_Resource:
		return reply_wire(out_reply, Maybe(u64)(8), {1, 2})
	case .Hit_Cx_Info:
		reply := mln_plugin_abi.Hit_Cx_Info_Reply {
			evaluated_handle = CONTEXT_LAYER,
			query_geometry   = one_of(mln_plugin_abi.Wire_Point_I16{1, 2}),
			screen_geometry  = one_of(mln_plugin_abi.Wire_Screen_Point{3, 4}),
		}
		return reply_wire(out_reply, reply)
	case .Frame_Query_Cx_Info:
		reply := mln_plugin_abi.Frame_Query_Cx_Info_Reply {
			evaluated_handle = CONTEXT_LAYER,
			geometry         = one_of(mln_plugin_abi.Wire_Screen_Point{3, 4}),
		}
		return reply_wire(out_reply, reply)
	case .Style_View_Layers:
		// It refuses `.Style_View_Layer_Infos`, as an older host does.
		ids := make([dynamic]string, context.temp_allocator)
		append(&ids, "water", "roads")
		return reply_wire(out_reply, ids)
	case .Style_View_Root_Member, .Style_View_Layer_Member:
		return reply_wire(out_reply, mln_plugin_abi.Optional_Member_Value_Reply{host.member_value})
	case .Transform_Cx_Info:
		reply := mln_plugin_abi.Transform_Cx_Info_Reply {
			tile_id = {canonical_z = 3},
			zoom = 3.5,
			feature_count = 2,
			aux_feature_count = 1,
		}
		return reply_wire(out_reply, reply, {7})
	case .Transform_Cx_Load_Feature, .Transform_Cx_Load_Aux_Feature:
		reply := mln_plugin_abi.Wire_Transform_Feature_Info {
			feature_index = 1,
			feature_type  = .Polygon,
			ring_count    = 2,
			id            = mln_plugin_abi.Wire_Feature_Id(string("a-feature")),
			bounds        = [4]i16{0, -1, 2, 3},
		}
		return reply_wire(out_reply, reply)
	case .Transform_Cx_Feature_Ring:
		// The first ring has two points, the second none, and there is no third.
		req, err := mln_plugin_abi.decode_wire(mln_plugin_abi.U32_Req, ([^]u8)(request.data)[:request.size])
		if err != nil || req.value > 1 {
			return .Not_Found
		}
		points := []u8{1, 0, 0xff, 0xff, 2, 0, 3, 0}
		return reply_wire(out_reply, mln_plugin_abi.Bool_Reply{true}, points if req.value == 0 else nil)
	case .Transform_Plan_Attach, .Transform_Builder_Drop_Feature, .Transform_Builder_Replace_Geometry:
		host.request_len = copy(host.request[:], ([^]u8)(request.data)[:request.size])
		host.payload_len = copy(host.payload[:], ([^]u8)(payload.data)[:payload.size])
	case .Vertex_Buffer_Release,
	     .Index_Buffer_Release,
	     .Texture_Release,
	     .Target_Release,
	     .Paint_Attributes_Release,
	     .Mesh_Release,
	     .Ground_Heights_Release,
	     .After_Gpu_Release,
	     .Loaded_Resource_Release,
	     .Weak_Resource_Release,
	     .Compiled_Expr_Release:
	case:
		return .Unsupported
	}
	return .Ok
}

view_of :: proc(bytes_: []u8) -> mln_plugin_abi.Buffer_View {
	return {data = raw_data(bytes_), size = uint(len(bytes_))}
}

reply_u64 :: proc(out_reply: ^mln_plugin_abi.Reply_Writer, value: u64) -> mln_plugin_abi.Status {
	if out_reply == nil {
		return .Ok
	}
	bytes_ := mln_plugin_abi.encode_u64(value)
	return out_reply.write(out_reply.context_, view_of(bytes_[:]), {})
}

reply_wire :: proc(out_reply: ^mln_plugin_abi.Reply_Writer, value: $T, payload: []u8 = nil) -> mln_plugin_abi.Status {
	if out_reply == nil {
		return .Ok
	}
	value := value
	bytes_, err := mln_plugin_abi.encode_wire(&value, context.temp_allocator)
	if err != nil {
		return .Native_Error
	}
	return out_reply.write(out_reply.context_, view_of(bytes_[:]), view_of(payload))
}

// A list of one item, in temp memory.
one_of :: proc(item: $T) -> [dynamic]T {
	return slice.clone_to_dynamic([]T{item}, context.temp_allocator)
}

// The guest's reply to one call, or 0 when it is empty.
Guest_Answer :: struct {
	status: mln_plugin_abi.Status,
	value:  u64,
}

// Calls the registration the host holds, as the host does. Its replies are one
// `u64` or empty.
call_guest :: proc(
	t: ^testing.T,
	host: ^Fake_Host,
	op: mln_plugin_abi.Guest_Op,
	handle: u64,
	request: []u8 = nil,
	payload: []u8 = nil,
	loc := #caller_location,
) -> Guest_Answer {
	Collected :: struct {
		ctx:   runtime.Context,
		reply: [dynamic]u8,
	}
	collected := Collected {
		ctx   = context,
		// Not temp memory: the guest frees what this call puts there.
		reply = make([dynamic]u8),
	}
	defer delete(collected.reply)
	writer := mln_plugin_abi.Reply_Writer {
		context_ = &collected,
		write = proc "c" (
			context_: rawptr,
			reply: mln_plugin_abi.Buffer_View,
			payload: mln_plugin_abi.Buffer_View,
		) -> mln_plugin_abi.Status {
			collected := (^Collected)(context_)
			context = collected.ctx
			append(&collected.reply, ..([^]u8)(reply.data)[:reply.size])
			return .Ok
		},
	}
	status := host.callbacks.invoke(
		host.callbacks.user_data,
		u32(op),
		handle,
		view_of(request),
		view_of(payload),
		&writer,
		nil,
	)
	if len(collected.reply) == 0 {
		return {status, 0}
	}
	value, err := mln_plugin_abi.decode_u64(collected.reply[:])
	testing.expect(t, err == nil, loc = loc)
	return {status, value}
}

// Expects the calls the guest made since the previous `expect_calls`, in order.
expect_calls :: proc(t: ^testing.T, host: ^Fake_Host, expected: []Fake_Call, loc := #caller_location) {
	if testing.expect_value(t, len(host.calls), len(expected), loc) {
		for call, i in expected {
			testing.expect_value(t, host.calls[i], call, loc)
		}
	}
	clear(&host.calls)
}

// A style member that compiles its JSON, and the value it parses: both count
// their drops.
Counted_Member :: struct {
	dropped:        ^int,
	values_dropped: ^int,
}

Counted_Member_Value :: struct {
	expr:    mln_plugin.Compiled_Expr(f32),
	dropped: ^int,
}

@(rodata)
counted_member_type := mln_plugin.Style_Member_Type(Counted_Member) {
	name = "org.example:counted",
	place = proc(member: ^Counted_Member) -> mln_plugin.Member_Place {return .Root},
	parse = proc(
		member: ^Counted_Member,
		json_: string,
		cx: ^mln_plugin.Expr_Compile_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: support.Erased,
		err: mln_plugin.Error,
	) {
		expr := mln_plugin.expr_compile_cx_compile_f32(cx, json_) or_return
		return support.erased_make(
				Counted_Member_Value{expr, member.values_dropped},
				proc(value: ^Counted_Member_Value) {
					mln_plugin.compiled_expr_destroy(&value.expr)
					value.dropped^ += 1
				},
				allocator,
			),
			nil
	},
	destroy = proc(member: ^Counted_Member) {member.dropped^ += 1},
}

@(test)
port__extension__a_member_and_its_values_are_dropped_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	values_dropped: int

	refused: int
	host.refuses = true
	testing.expect(
		t,
		plugin_registrar_register_member(
			&registrar,
			Counted_Member{&refused, &values_dropped},
			&counted_member_type,
		) !=
		nil,
	)
	testing.expect_value(t, refused, 1)

	taken: int
	host.refuses = false
	testing.expect(
		t,
		plugin_registrar_register_member(&registrar, Counted_Member{&taken, &values_dropped}, &counted_member_type) ==
		nil,
	)
	clear(&host.calls)

	request := mln_plugin_abi.member_parse_req_pod_to_bytes({compile_cx = 9})
	parsed := call_guest(t, &host, .Member_Parse, 7, request[:], transmute([]u8)string("1"))
	testing.expect_value(t, parsed.status, mln_plugin_abi.Status.Ok)
	expect_calls(t, &host, {{.Expr_Compile, 9}})

	// The value outlives its handle while a context pins it.
	members := member_borrow_cache_make()
	defer member_borrow_cache_destroy(&members)
	value := lookup_member_value({registration_id = 7, value_handle = parsed.value})
	if !testing.expect(t, value != nil) do return
	pinned, ok := &member_borrow_cache_pin_and_borrow(&members, value).(Counted_Member_Value)
	if testing.expect(t, ok) {
		testing.expect_value(t, downcast_compiled_expr(&pinned.expr), COMPILED_EXPR)
	}
	destroyed := call_guest(t, &host, .Member_Destroy_Value, parsed.value)
	testing.expect_value(t, destroyed, Guest_Answer{.Ok, 0})
	testing.expect_value(t, values_dropped, 0)
	expect_calls(t, &host, {})

	member_borrow_cache_destroy(&members)
	testing.expect_value(t, values_dropped, 1)
	expect_calls(t, &host, {{.Compiled_Expr_Release, COMPILED_EXPR}})

	testing.expect_value(t, taken, 0)
	host.callbacks.release_user_data(host.callbacks.user_data)
	testing.expect_value(t, taken, 1)
}

// A feature transform that counts its drops.
Counted_Transform :: struct {
	dropped: ^int,
}

@(test)
port__extension__a_feature_transform_is_dropped_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	table := mln_plugin.Feature_Transform_Type(Counted_Transform) {
		name = "org.example.counted",
		plan = proc(transform: ^Counted_Transform, style: ^mln_plugin.Style_View, plan: ^mln_plugin.Transform_Plan) {},
		transform = proc(
			transform: ^Counted_Transform,
			cx: ^mln_plugin.Feature_Transform_Cx,
			out: ^mln_plugin.Feature_Transform_Builder,
		) -> mln_plugin.Error {return nil},
		destroy = proc(transform: ^Counted_Transform) {transform.dropped^ += 1},
	}
	nameless := table
	nameless.name = ""

	unnamed: int
	testing.expect(
		t,
		plugin_registrar_register_feature_transform(&registrar, Counted_Transform{&unnamed}, &nameless) != nil,
	)
	testing.expect_value(t, unnamed, 1)
	expect_calls(t, &host, {})

	refused: int
	host.refuses = true
	testing.expect(
		t,
		plugin_registrar_register_feature_transform(&registrar, Counted_Transform{&refused}, &table) != nil,
	)
	testing.expect_value(t, refused, 1)

	taken: int
	host.refuses = false
	testing.expect(
		t,
		plugin_registrar_register_feature_transform(&registrar, Counted_Transform{&taken}, &table) == nil,
	)
	testing.expect_value(t, taken, 0)
	host.callbacks.release_user_data(host.callbacks.user_data)
	testing.expect_value(t, taken, 1)
}

// A feature transform that checks what it reads of `host`'s style and tile.
Checking_Transform :: struct {
	t:    ^testing.T,
	host: ^Fake_Host,
}

// Expects `req` and `payload` to be what the last edit sent.
expect_sent :: proc(self: ^Checking_Transform, req: ^$Req, payload: string, loc := #caller_location) {
	host := self.host
	bytes_, err := mln_plugin_abi.encode_wire(req, context.temp_allocator)
	testing.expect(self.t, err == nil, loc = loc)
	testing.expect_value(self.t, string(host.request[:host.request_len]), string(bytes_[:]), loc)
	testing.expect_value(self.t, string(host.payload[:host.payload_len]), payload, loc)
}

@(rodata)
checking_transform_type := mln_plugin.Feature_Transform_Type(Checking_Transform) {
	name = "org.example.checking",
	plan = proc(self: ^Checking_Transform, style: ^mln_plugin.Style_View, plan: ^mln_plugin.Transform_Plan) {
		t := self.t
		testing.expect_value(t, mln_plugin.style_view_layer_count(style), 2)
		testing.expect_value(t, mln_plugin.style_view_layer_id(style, 1) or_else "none", "roads")
		testing.expect_value(t, mln_plugin.style_view_layer_type(style, 1) or_else "none", "")
		testing.expect(t, testkit.maybe(mln_plugin.style_view_layer_source(style, 1)) == nil)
		testing.expect(t, testkit.maybe(mln_plugin.style_view_layer_source_layer(style, 1)) == nil)
		testing.expect(t, mln_plugin.style_view_layer_visible(style, 1))
		min_zoom, max_zoom, ok := mln_plugin.style_view_layer_zoom_range(style, 1)
		testing.expect(t, ok)
		testing.expect_value(t, min_zoom, 0)
		testing.expect_value(t, max_zoom, 24)
		for index in ([]int{-1, 2}) {
			testing.expect(t, testkit.maybe(mln_plugin.style_view_layer_id(style, index)) == nil)
			testing.expect(t, !mln_plugin.style_view_layer_visible(style, index))
			_, _, in_range := mln_plugin.style_view_layer_zoom_range(style, index)
			testing.expect(t, !in_range)
		}
		root := mln_plugin.style_view_root_member(style, u32, "org.example:weight")
		member := mln_plugin.style_view_layer_member(style, u32, 1, "org.example:weight")
		if testing.expect(t, root != nil && root == member) {
			testing.expect_value(t, root^, 5)
		}
		testing.expect(t, mln_plugin.style_view_layer_member(style, u32, -1, "org.example:weight") == nil)
		testing.expect(t, mln_plugin.style_view_root_member(style, f32, "org.example:weight") == nil)

		attach_req := mln_plugin_abi.Transform_Plan_Attach_Req {
			target_layer = "roads",
			aux          = mln_plugin_abi.Wire_Transform_Aux_Source{"osm", "water"},
			empty_aux    = .Run,
		}
		aux := mln_plugin.Transform_Aux_Source{"osm", "water"}
		testing.expect(t, mln_plugin.transform_plan_attach(plan, "roads", aux, {1, 2}, .Run) == nil)
		expect_sent(self, &attach_req, "\x01\x02")
		attach_req.aux = string("water")
		attach_req.empty_aux = .Pass_Through
		testing.expect(t, mln_plugin.transform_plan_attach(plan, "roads", string("water"), nil, .Pass_Through) == nil)
		expect_sent(self, &attach_req, "")
	},
	transform = proc(
		self: ^Checking_Transform,
		cx: ^mln_plugin.Feature_Transform_Cx,
		out: ^mln_plugin.Feature_Transform_Builder,
	) -> mln_plugin.Error {
		t := self.t
		testing.expect_value(t, mln_plugin.feature_transform_cx_tile_id(cx), mln_plugin.Tile_Id{canonical_z = 3})
		testing.expect_value(t, mln_plugin.feature_transform_cx_zoom(cx), 3.5)
		testing.expect_value(t, string(mln_plugin.feature_transform_cx_config(cx)), "\x07")
		testing.expect_value(t, mln_plugin.feature_transform_cx_feature_count(cx), 2)
		testing.expect_value(t, mln_plugin.feature_transform_cx_aux_feature_count(cx), 1)

		// A plugin may want the feature in temp memory too.
		for allocator in ([]runtime.Allocator{context.allocator, context.temp_allocator}) {
			info := mln_plugin.feature_transform_cx_load_feature(cx, 1, allocator) or_return
			defer mln_plugin.transform_feature_info_destroy(&info, allocator)
			testing.expect_value(t, info.feature_index, 1)
			testing.expect_value(t, info.feature_type, mln_plugin.Feature_Type.Polygon)
			testing.expect_value(t, info.ring_count, 2)
			id, _ := info.id.?
			testing.expect_value(t, id.(string) or_else "none", "a-feature")
			testing.expect_value(t, info.bounds.? or_else {}, [4]i16{0, -1, 2, 3})
		}
		aux := mln_plugin.feature_transform_cx_load_aux_feature(cx, 0) or_return
		mln_plugin.transform_feature_info_destroy(&aux)
		_, index_err := mln_plugin.feature_transform_cx_load_aux_feature(cx, -1)
		if testing.expect(t, index_err != nil) {
			testing.expect_value(t, index_err.message, "aux feature index exceeds u32::MAX")
		}

		ring, ok := mln_plugin.feature_transform_cx_feature_ring(cx, 0)
		testing.expect(t, ok)
		if testing.expect_value(t, len(ring), 2) {
			testing.expect_value(t, ring[0], [2]i16{1, -1})
			testing.expect_value(t, ring[1], [2]i16{2, 3})
		}
		empty, empty_some := mln_plugin.feature_transform_cx_feature_ring(cx, 1)
		testing.expect(t, empty_some && len(empty) == 0)
		_, none := mln_plugin.feature_transform_cx_feature_ring(cx, 2)
		testing.expect(t, !none)

		mln_plugin.feature_transform_builder_drop_feature(out, 1) or_return
		drop_req := mln_plugin_abi.U32_Req{1}
		expect_sent(self, &drop_req, "")
		mln_plugin.feature_transform_builder_replace_geometry(out, 0, .Polygon, {ring[:1], nil, ring[1:]}) or_return
		lengths := make([dynamic]u32, context.temp_allocator)
		append(&lengths, 1, 0, 1)
		replace_req := mln_plugin_abi.Transform_Builder_Replace_Geometry_Req {
			feature_index = 0,
			feature_type  = .Polygon,
			ring_lengths  = lengths,
		}
		expect_sent(self, &replace_req, "\x01\x00\xff\xff\x02\x00\x03\x00")
		return mln_plugin.feature_transform_builder_drop_feature(out, -1)
	},
}

@(test)
port__extension__a_feature_transform_reads_the_style_and_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	host.member_value = {
		registration_id = 7,
		value_handle    = insert_member_value(7, support.erased_make(u32(5))),
	}
	defer remove_member_value(host.member_value.value_handle)
	testing.expect(
		t,
		plugin_registrar_register_feature_transform(
			&registrar,
			Checking_Transform{t, &host},
			&checking_transform_type,
		) ==
		nil,
	)
	defer host.callbacks.release_user_data(host.callbacks.user_data)

	plan := mln_plugin_abi.feature_transform_plan_req_pod_to_bytes({style_view = 51, plan = 52})
	planned := call_guest(t, &host, .Feature_Transform_Plan, 0, plan[:])
	testing.expect_value(t, planned.status, mln_plugin_abi.Status.Ok)
	expect_calls(
		t,
		&host,
		{
			{.Register_Feature_Transform, 0},
			{.Style_View_Layer_Infos, 51},
			{.Style_View_Layers, 51},
			{.Style_View_Root_Member, 51},
			{.Style_View_Layer_Member, 51},
			{.Style_View_Root_Member, 51},
			{.Transform_Plan_Attach, 52},
			{.Transform_Plan_Attach, 52},
		},
	)

	// The transform's last edit fails, on its index.
	run := mln_plugin_abi.feature_transform_run_req_pod_to_bytes({cx = 53, builder = 54})
	ran := call_guest(t, &host, .Feature_Transform_Run, 0, run[:])
	testing.expect_value(t, ran.status, mln_plugin_abi.Status.Invalid_Argument)
	expect_calls(
		t,
		&host,
		{
			{.Transform_Cx_Info, 53},
			{.Transform_Cx_Load_Feature, 53},
			{.Transform_Cx_Load_Feature, 53},
			{.Transform_Cx_Load_Aux_Feature, 53},
			{.Transform_Cx_Feature_Ring, 53},
			{.Transform_Cx_Feature_Ring, 53},
			{.Transform_Cx_Feature_Ring, 53},
			{.Transform_Builder_Drop_Feature, 54},
			{.Transform_Builder_Replace_Geometry, 54},
		},
	)
	unsupported := call_guest(t, &host, .Layer_Evaluate, 0)
	testing.expect_value(t, unsupported.status, mln_plugin_abi.Status.Unsupported)
}

// What became of a counted layer plugin, its instances and their tile
// resources: how many of each were dropped.
Layer_Drops :: struct {
	plugins:        int,
	instances:      int,
	tile_resources: int,
}

Counted_Layer :: struct {
	drops:      ^Layer_Drops,
	init_fails: bool,
}

Counted_Layer_Instance :: struct {
	drops: ^Layer_Drops,
}

Counted_Tile_Resources :: struct {
	drops: ^Layer_Drops,
}

@(rodata)
counted_layer_instance_type := mln_plugin.Layer_Instance_Type(Counted_Layer_Instance, Counted_Tile_Resources) {
	evaluate = proc(instance: ^Counted_Layer_Instance, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
		return {}
	},
	create_tile_resources = proc(
		instance: ^Counted_Layer_Instance,
		cx: ^mln_plugin.Tile_Cx,
		previous: ^Counted_Tile_Resources,
	) -> (
		resources: Maybe(Counted_Tile_Resources),
		err: mln_plugin.Error,
	) {
		return Counted_Tile_Resources{instance.drops}, nil
	},
	destroy = proc(instance: ^Counted_Layer_Instance) {instance.drops.instances += 1},
	destroy_tile_resources = proc(resources: ^Counted_Tile_Resources) {resources.drops.tile_resources += 1},
}

@(test)
port__layer__a_plugin_its_instances_and_tile_resources_are_dropped_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	table := mln_plugin.Layer_Plugin_Type(Counted_Layer, Counted_Layer_Instance, Counted_Tile_Resources) {
		instance_type = &counted_layer_instance_type,
		desc = proc(plugin: ^Counted_Layer) -> mln_plugin.Layer_Desc {return {name = "org.example.counted"}},
		init = proc(plugin: ^Counted_Layer, host: ^mln_plugin.Host) -> mln_plugin.Error {
			return plugin.init_fails ? mln_plugin.error_unsupported("no programs") : nil
		},
		create_instance = proc(
			plugin: ^Counted_Layer,
			evaluated: ^mln_plugin.Evaluated_Layer,
		) -> (
			instance: Counted_Layer_Instance,
			err: mln_plugin.Error,
		) {
			return {plugin.drops}, nil
		},
		destroy = proc(plugin: ^Counted_Layer) {plugin.drops.plugins += 1},
	}

	uninitialized: Layer_Drops
	testing.expect(t, plugin_registrar_register_layer(&registrar, Counted_Layer{&uninitialized, true}, &table) != nil)
	testing.expect_value(t, uninitialized, Layer_Drops{plugins = 1})
	expect_calls(t, &host, {})

	refused: Layer_Drops
	host.refuses = true
	testing.expect(t, plugin_registrar_register_layer(&registrar, Counted_Layer{&refused, false}, &table) != nil)
	testing.expect_value(t, refused, Layer_Drops{plugins = 1})

	drops: Layer_Drops
	host.refuses = false
	testing.expect(t, plugin_registrar_register_layer(&registrar, Counted_Layer{&drops, false}, &table) == nil)

	create_instance := mln_plugin_abi.layer_create_instance_req_pod_to_bytes({evaluated = 1})
	first := call_guest(t, &host, .Layer_Create_Instance, 0, create_instance[:])
	second := call_guest(t, &host, .Layer_Create_Instance, 0, create_instance[:])
	testing.expect_value(t, first.status, mln_plugin_abi.Status.Ok)
	testing.expect_value(t, second.status, mln_plugin_abi.Status.Ok)
	testing.expect(t, first.value != 0 && second.value != 0 && first.value != second.value)

	req := mln_plugin_abi.Layer_Create_Tile_Resources_Req_Pod {
		tile_cx   = 2,
		evaluated = 1,
		frame     = 3,
		tile      = 4,
		resources = 5,
	}
	create_tile_resources := mln_plugin_abi.layer_create_tile_resources_req_pod_to_bytes(&req)
	tiles: [3]Guest_Answer
	for &tile, i in tiles {
		instance := i < 2 ? first.value : second.value
		tile = call_guest(t, &host, .Layer_Create_Tile_Resources, instance, create_tile_resources[:])
		testing.expect_value(t, tile.status, mln_plugin_abi.Status.Ok)
		testing.expect(t, tile.value != 0)
	}
	testing.expect_value(t, drops, Layer_Drops{})

	// The host destroys a tile's resources, once however often it asks.
	for _ in 0 ..< 2 {
		done := call_guest(t, &host, .Layer_Destroy_Tile_Resources, tiles[0].value)
		testing.expect_value(t, done, Guest_Answer{.Ok, 0})
		testing.expect_value(t, drops, Layer_Drops{tile_resources = 1})
	}

	// An instance takes its tiles' resources with it, and no other's.
	done := call_guest(t, &host, .Layer_Destroy_Instance, first.value)
	testing.expect_value(t, done, Guest_Answer{.Ok, 0})
	testing.expect_value(t, drops, Layer_Drops{instances = 1, tile_resources = 2})
	unknown := call_guest(t, &host, .Layer_Create_Tile_Resources, first.value, create_tile_resources[:])
	testing.expect_value(t, unknown.status, mln_plugin_abi.Status.Invalid_Argument)
	done = call_guest(t, &host, .Layer_Destroy_Tile_Resources, tiles[2].value)
	testing.expect_value(t, done, Guest_Answer{.Ok, 0})
	testing.expect_value(t, drops, Layer_Drops{instances = 1, tile_resources = 3})

	// The registration takes the rest.
	host.callbacks.release_user_data(host.callbacks.user_data)
	testing.expect_value(t, drops, Layer_Drops{plugins = 1, instances = 2, tile_resources = 3})
}

@(test)
port__layer__handles__a_handle_releases_its_host_handle_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)

	vertices := abi_vertex_buffer_create(client, 11)
	handle, err := downcast_vertex_buffer(vertices)
	testing.expect(t, err == nil)
	testing.expect_value(t, handle, 11)
	mln_plugin.vertex_buffer_destroy(vertices)
	expect_calls(t, &host, {{.Vertex_Buffer_Release, 11}})

	indexes := abi_index_buffer_create(client, 12)
	handle, err = downcast_index_buffer(indexes)
	testing.expect(t, err == nil)
	testing.expect_value(t, handle, 12)
	mln_plugin.index_buffer_destroy(indexes)
	expect_calls(t, &host, {{.Index_Buffer_Release, 12}})

	// Clones of a texture share one host handle.
	texture := abi_texture_from_info(client, {handle = 13, id = 6})
	testing.expect_value(t, mln_plugin.texture_id(texture), 6)
	clone := mln_plugin.texture_clone(texture)
	mln_plugin.texture_destroy(texture)
	expect_calls(t, &host, {})
	handle, err = downcast_texture(clone)
	testing.expect(t, err == nil)
	testing.expect_value(t, handle, 13)
	mln_plugin.texture_destroy(clone)
	expect_calls(t, &host, {{.Texture_Release, 13}})

	target := abi_target_create(client, 14)
	handle, err = downcast_target(target)
	testing.expect(t, err == nil)
	testing.expect_value(t, handle, 14)
	attachment := mln_plugin.target_texture(target)
	if testing.expect(t, attachment != nil) {
		testing.expect_value(t, mln_plugin.texture_id(attachment), TARGET_TEXTURE.id)
	}
	mln_plugin.texture_destroy(attachment)
	mln_plugin.target_destroy(target)
	expect_calls(t, &host, {{.Target_Texture, 14}, {.Texture_Release, TARGET_TEXTURE.handle}, {.Target_Release, 14}})

	paint := abi_paint_attributes_create(client, 15)
	handle, err = downcast_paint_attributes(paint)
	testing.expect(t, err == nil)
	testing.expect_value(t, handle, 15)
	mln_plugin.paint_attributes_destroy(paint)
	expect_calls(t, &host, {{.Paint_Attributes_Release, 15}})

	mesh := abi_mesh_create(client, 16, -3)
	testing.expect_value(t, mln_plugin.mesh_seq(mesh), -3)
	handle, err = downcast_mesh(mesh)
	testing.expect(t, err == nil)
	testing.expect_value(t, handle, 16)
	mln_plugin.mesh_destroy(mesh)
	expect_calls(t, &host, {{.Mesh_Release, 16}})

	heights := abi_ground_heights_create(client, 17)
	handle, err = downcast_ground_heights(heights)
	testing.expect(t, err == nil)
	testing.expect_value(t, handle, 17)
	mln_plugin.ground_heights_destroy(heights)
	expect_calls(t, &host, {{.Ground_Heights_Release, 17}})
}

@(test)
port__layer__handles__a_loaded_resource_fetches_once_and_releases_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)

	meta := mln_plugin_abi.Loaded_Resource_Meta {
		handle       = 18,
		id           = 8,
		buffer_count = 2,
		image_count  = 1,
	}
	resource := abi_loaded_resource_from_meta(client, meta)
	testing.expect_value(t, mln_plugin.loaded_resource_id(resource), 8)
	testing.expect_value(t, mln_plugin.loaded_resource_buffer_count(resource), 2)
	testing.expect_value(t, mln_plugin.loaded_resource_image_count(resource), 1)
	for _ in 0 ..< 2 {
		testing.expect_value(t, string(mln_plugin.loaded_resource_buffer(resource, 1)), "\x01\x02\x03")
		image, ok := mln_plugin.loaded_resource_image(resource, 0)
		testing.expect(t, ok)
		testing.expect_value(t, image.width, 1)
		testing.expect_value(t, image.height, 1)
		testing.expect_value(t, image.alpha, mln_plugin.Image_Alpha.Straight)
		testing.expect_value(t, string(image.pixels), "\x04\x05\x06\x07")
	}
	testing.expect(t, mln_plugin.loaded_resource_buffer(resource, 2) == nil)
	testing.expect_value(t, testkit.maybe(mln_plugin.loaded_resource_image(resource, 1)) == nil, true)
	expect_calls(t, &host, {{.Loaded_Resource_Buffer, 18}, {.Loaded_Resource_Image, 18}})

	// The weak reference has a host handle of its own, which its clones share.
	weak, err := mln_plugin.loaded_resource_downgrade(resource)
	testing.expect(t, err == nil)
	mln_plugin.loaded_resource_destroy(resource)
	expect_calls(t, &host, {{.Loaded_Resource_Downgrade, 18}, {.Loaded_Resource_Release, 18}})
	clone := mln_plugin.weak_resource_clone(&weak)
	mln_plugin.weak_resource_destroy(&weak)
	testing.expect_value(t, clone.id, 8)
	testing.expect(t, mln_plugin.weak_resource_is_alive(&clone))
	mln_plugin.weak_resource_destroy(&clone)
	expect_calls(t, &host, {{.Weak_Resource_Is_Alive, WEAK_RESOURCE}, {.Weak_Resource_Release, WEAK_RESOURCE}})
}

@(test)
port__layer__handles__an_after_gpu_reference_drops_its_callbacks_and_handle_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	backend := abi_after_gpu_ref_make(client, 19)
	borrowed := &backend.after_gpu_ref_backend

	counted_callback :: proc(dropped: ^int) -> support.Task(mln_plugin.Gpu_End) {
		return support.task_make(
			dropped,
			proc(dropped: ^^int, end: mln_plugin.Gpu_End) {},
			proc(dropped: ^^int) {dropped^^ += 1},
		)
	}

	pushed: int
	testing.expect(t, mln_plugin.after_gpu_ref_push(borrowed, counted_callback(&pushed)) == nil)
	testing.expect_value(t, pushed, 0)
	host.callbacks.release_user_data(host.callbacks.user_data)
	testing.expect_value(t, pushed, 1)
	expect_calls(t, &host, {{.After_Gpu_Push, 19}})

	owned, err := mln_plugin.after_gpu_ref_clone_handle(borrowed)
	testing.expect(t, err == nil)
	refused: int
	host.refuses = true
	testing.expect(t, mln_plugin.after_gpu_push(owned, counted_callback(&refused)) != nil)
	testing.expect_value(t, refused, 1)
	host.refuses = false
	clone := mln_plugin.after_gpu_clone(owned)
	mln_plugin.after_gpu_destroy(owned)
	mln_plugin.after_gpu_destroy(clone)
	expect_calls(
		t,
		&host,
		{{.After_Gpu_Clone, 19}, {.After_Gpu_Push, AFTER_GPU_CLONE}, {.After_Gpu_Release, AFTER_GPU_CLONE}},
	)
}

@(test)
port__layer__handles__a_foreign_handle_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	Foreign :: struct {
		vertex_buffer_handle: mln_plugin.Vertex_Buffer,
	}
	@(static, rodata)
	vtable := mln_plugin.Vertex_Buffer_VTable {
		destroy = proc(handle: ^mln_plugin.Vertex_Buffer) {},
	}
	other := Foreign{{&vtable}}
	vertices := &other.vertex_buffer_handle
	defer mln_plugin.vertex_buffer_destroy(vertices)
	_, err := downcast_vertex_buffer(vertices)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.message, "vertex buffer was not created by the Plugin ABI host")
	}
}

@(test)
port__layer__context__an_evaluated_layer_keeps_what_it_lends_until_it_is_destroyed :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	Counted_Value :: struct {
		dropped: ^int,
	}
	dropped: int
	value := support.erased_make(Counted_Value{&dropped}, proc(value: ^Counted_Value) {value.dropped^ += 1})
	host.member_value = {
		registration_id = 7,
		value_handle    = insert_member_value(7, value),
	}

	layer := abi_evaluated_layer_make(client, 21)
	defer abi_evaluated_layer_destroy(&layer)
	backend := &layer.evaluated_layer_backend
	testing.expect_value(t, layer.handle, 21)
	expect_calls(t, &host, {})
	for _ in 0 ..< 2 {
		testing.expect_value(t, backend->id(), "roads")
	}
	expect_calls(t, &host, {{.Evaluated_Layer_Id, 21}})

	// An error is not kept, and a string stays put however many follow.
	host.refuses = true
	_, err := backend->paint_str(0)
	testing.expect(t, err != nil)
	host.refuses = false
	first, first_err := backend->paint_str(0)
	testing.expect(t, first_err == nil)
	clear(&host.calls)
	SLOTS :: 64
	for _ in 0 ..< 2 {
		for slot in u32(0) ..< SLOTS {
			text, text_err := backend->paint_str(slot)
			testing.expect(t, text_err == nil)
			testing.expect_value(t, text, "round")
			testing.expect_value(t, raw_data(text) == raw_data(first), slot == 0)
		}
	}
	testing.expect_value(t, len(host.calls), SLOTS - 1)
	clear(&host.calls)

	// The member value outlives its handle while the layer pins it.
	member := backend->member_any("org.example:counted")
	counted, ok := &member.(Counted_Value)
	if testing.expect(t, ok) {
		testing.expect(t, counted.dropped == &dropped)
	}
	expect_calls(t, &host, {{.Evaluated_Layer_Member, 21}})
	remove_member_value(host.member_value.value_handle)
	testing.expect(t, backend->member_any("org.example:counted") == nil)
	testing.expect_value(t, dropped, 0)
	for _ in 0 ..< 2 {
		abi_evaluated_layer_destroy(&layer)
		testing.expect_value(t, dropped, 1)
	}
}

// The leak check of the run is what tells that each context frees what it read.
@(test)
port__layer__context__a_context_asks_once_and_frees_what_it_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)

	prepare, resources_handle := abi_prepare_cx_read_make(client, 22)
	testing.expect_value(t, resources_handle, 5)
	expect_calls(t, &host, {{.Prepare_Cx_Info, 22}, {.Tile_Info, CONTEXT_TILE}})
	backend := &prepare.prepare_cx_read_backend
	testing.expect_value(t, backend->tile_count(), 1)
	picked := backend->picked_tiles(context.allocator)
	defer delete(picked, context.allocator)
	if testing.expect_value(t, len(picked), 1) {
		testing.expect_value(t, picked[0], mln_plugin.Tile_Id{canonical_z = 3})
	}
	tile := backend->tile(0)
	if testing.expect(t, tile != nil) {
		geometry := tile->geometry()
		if testing.expect(t, geometry != nil) {
			stream := mln_plugin.Vertex_Stream_Id(0)
			testing.expect_value(t, geometry->vertex_count(stream), 4)
			testing.expect_value(t, len(geometry->draw_ranges()), 1)
			testing.expect_value(t, string(geometry->metadata()), "\x09")
		}
		for _ in 0 ..< 2 {
			raster, has_raster := tile->raster_info()
			testing.expect(t, has_raster)
			testing.expect_value(t, raster.image_id, 6)
			testing.expect_value(t, string(raster.pixels), "\x05\x06\x07\x08")
		}
	}
	testing.expect(t, backend->tile(1) == nil)
	expect_calls(t, &host, {{.Tile_Geometry_Info, CONTEXT_GEOMETRY}, {.Tile_Raster_Info, CONTEXT_TILE}})
	pixels := backend->style_image_pixels("marker")
	_ = backend->style_image_pixels("marker")
	testing.expect_value(t, string(pixels), "\x01\x02\x03\x04")

	update := abi_update_cx_read_make(client, 23, CONTEXT_LAYER)
	testing.expect_value(t, update.update_cx_read_backend->tile_count(), 1)
	testing.expect_value(t, testkit.maybe(update.update_cx_read_backend->source_max_zoom()), 14)

	// The host refuses the frame's metadata, then answers its shapes.
	frame := abi_frame_make(client, 24)
	testing.expect_value(t, frame.handle, 24)
	testing.expect_value(t, frame.frame_backend->info().pixel_ratio, 1)
	testing.expect_value(t, frame.frame_backend->light().intensity, 0.5)
	testing.expect_value(t, frame.frame_backend->collision_shape_count(), 1)

	build := abi_tile_build_cx_make(client, 25)
	testing.expect_value(t, mln_plugin.tile_build_cx_layer_count(&build.tile_build_cx_backend), 1)
	for _ in 0 ..< 2 {
		text, err := mln_plugin.tile_build_cx_eval_layout_str(&build.tile_build_cx_backend, 0, 1, true)
		testing.expect(t, err == nil)
		testing.expect_value(t, text, "round")
		layout, layout_err := mln_plugin.tile_build_cx_eval_layout_resource(&build.tile_build_cx_backend, 0, 1, true)
		testing.expect(t, layout_err == nil)
		resource, has_resource := layout.?
		testing.expect(t, has_resource)
		testing.expect_value(t, resource.id, 8)
		testing.expect_value(t, string(resource.bytes), "\x01\x02")
	}

	hit := abi_hit_cx_make(client, 26)
	info := mln_plugin.hit_cx_info(&hit.hit_cx_backend)
	testing.expect_value(t, len(info.query_geometry), 1)
	testing.expect_value(t, len(info.screen_geometry), 1)

	query := abi_frame_query_cx_read_make(client, 27)
	geometry := query.frame_query_cx_read_backend->geometry()
	testing.expect_value(t, len(geometry), 1)

	clear(&host.calls)
	for _ in 0 ..< 2 {
		abi_prepare_cx_read_destroy(&prepare)
		abi_update_cx_read_destroy(&update)
		abi_frame_destroy(&frame)
		abi_tile_build_cx_destroy(&build)
		abi_hit_cx_destroy(&hit)
		abi_frame_query_cx_read_destroy(&query)
	}
	expect_calls(t, &host, {})
}

@(test)
port__layer__context__a_foreign_frame_or_layer_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	resources := abi_resources_make(client, 28)
	backend := &resources.resources_backend
	heights := abi_ground_heights_create(client, 17)
	defer mln_plugin.ground_heights_destroy(heights)
	mesh := abi_mesh_create(client, 16, 0)
	defer mln_plugin.mesh_destroy(mesh)

	@(static, rodata)
	foreign_frame_vtable := mln_plugin.Frame_VTable{}
	foreign_frame := mln_plugin.Frame{&foreign_frame_vtable}
	err := backend->apply_ground_heights(heights, mesh, &foreign_frame, {}, "a", nil)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.message, "frame handle does not belong to the Plugin ABI host")
	}

	// Its own tile takes only its own resources and layer.
	tile := abi_tile_make(client, CONTEXT_TILE)
	defer abi_tile_destroy(&tile)
	@(static, rodata)
	foreign_layer_vtable := mln_plugin.Evaluated_Layer_VTable{}
	foreign_layer := mln_plugin.Evaluated_Layer{&foreign_layer_vtable}
	testing.expect(t, tile.tile_backend->paint_attributes(backend, &foreign_layer) == nil)
	expect_calls(t, &host, {{.Tile_Info, CONTEXT_TILE}})
}

// The host decodes the payload as a `Wire` list of `u32` and string pairs: the
// count, then each slot and key.
@(test)
port__layer__context__paint_attributes_sends_its_map_keys :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	tile := abi_tile_make(client, CONTEXT_TILE)
	defer abi_tile_destroy(&tile)
	layer := abi_evaluated_layer_make(client, CONTEXT_LAYER)
	defer abi_evaluated_layer_destroy(&layer)
	resources := abi_resources_make(client, 5)
	lent := &resources.resources_backend
	evaluated := &layer.evaluated_layer_backend
	clear(&host.calls)

	paint := tile.tile_backend->paint_attributes_with_keys(lent, evaluated, {{3, "ab"}, {300, ""}})
	testing.expect(t, paint != nil)
	testing.expect_value(t, string(host.map_keys[:host.map_keys_len]), "\x02\x03\x02ab\xac\x02\x00")
	mln_plugin.paint_attributes_destroy(paint)

	scalar := tile.tile_backend->paint_attributes(lent, evaluated)
	testing.expect(t, scalar != nil)
	testing.expect_value(t, host.map_keys_len, 0)
	mln_plugin.paint_attributes_destroy(scalar)
	expect_calls(
		t,
		&host,
		{
			{.Tile_Paint_Attributes, CONTEXT_TILE},
			{.Paint_Attributes_Release, PAINT_ATTRIBUTES},
			{.Tile_Paint_Attributes, CONTEXT_TILE},
			{.Paint_Attributes_Release, PAINT_ATTRIBUTES},
		},
	)
}

// `testdata/layer-01/replay.txt` is the transcript of plugins that call every
// method the SDK gives them, over a host that answers each call with a canned
// reply, with none, with one of another type, with an error or without a reply.
// The test's plugins make the same calls: each must reach the host as the
// oracle's did, and what comes of its reply must read the same.
//
// The transcript's lines (`> ` a host call and its reply, `: ` what the plugin
// saw, `@ ` a guest call and `= ` its answer, `x ` a release) are described in
// testdata/layer-01/README.md.
Replay :: struct {
	t:         ^testing.T,
	ctx:       runtime.Context, // the test's
	lines:     []string,
	at:        int, // the next line
	failed:    bool, // a line differed; the rest is not compared
	// Whether the plugin runs with `context.allocator` set to temp memory.
	temp:      bool,
	handles:   [dynamic]u64, // Owned: those the guest gave the host.
	callbacks: [dynamic]mln_plugin_abi.Registration_Callbacks, // Owned.
}

// What the plugin's procs allocate from.
replay_allocator :: proc(r: ^Replay) -> runtime.Allocator {
	return context.temp_allocator if r.temp else r.ctx.allocator
}

replay_fail :: proc(r: ^Replay, got: string, loc := #caller_location) {
	if r.failed {
		return
	}
	r.failed = true
	expected := r.lines[r.at] if r.at < len(r.lines) else "the end"
	testing.expectf(r.t, false, "line %d (temp %v)\n got: %s\nwant: %s", r.at + 1, r.temp, got, expected, loc = loc)
}

// Expects the next line to be `got`.
replay_expect :: proc(r: ^Replay, got: string, loc := #caller_location) {
	if !r.failed && r.at < len(r.lines) && r.lines[r.at] == got {
		r.at += 1
		return
	}
	replay_fail(r, got, loc)
}

// The bytes a token of the transcript says: hexadecimal, `<Hn>` the guest's
// handle n and `<Vn>` its `Wire` encoding. In temp memory.
replay_bytes :: proc(r: ^Replay, token: string) -> []u8 {
	bytes_ := make([dynamic]u8, context.temp_allocator)
	digit :: proc(c_: u8) -> u8 {return c_ - '0' if c_ <= '9' else c_ - 'a' + 10}
	for i := 0; i < len(token) && token != "-"; {
		if token[i] != '<' {
			append(&bytes_, digit(token[i]) << 4 | digit(token[i + 1]))
			i += 2
			continue
		}
		end := i + strings.index_byte(token[i:], '>')
		n, _ := strconv.parse_int(token[i + 2:end])
		value := r.handles[n]
		if token[i + 1] == 'H' {
			le := mln_plugin_abi.encode_u64(value)
			append(&bytes_, ..le[:])
		} else {
			encoded, _ := mln_plugin_abi.encode_wire(&value, context.temp_allocator)
			append(&bytes_, ..encoded[:])
		}
		i = end + 1
	}
	return bytes_[:]
}

replay_handle :: proc(r: ^Replay, token: string) -> u64 {
	if token[0] == '<' {
		value, _ := mln_plugin_abi.decode_u64(replay_bytes(r, token))
		return value
	}
	value, _ := strconv.parse_u64(token)
	return value
}

// The host's side of a call: expects it to be the transcript's, then answers as
// that says.
replay_host_call :: proc "c" (
	host_context: rawptr,
	opcode: u32,
	handle: u64,
	request: mln_plugin_abi.Buffer_View,
	payload: mln_plugin_abi.Buffer_View,
	out_reply: ^mln_plugin_abi.Reply_Writer,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	r := (^Replay)(host_context)
	context = r.ctx
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	bytes_of :: proc(view: mln_plugin_abi.Buffer_View) -> []u8 {return ([^]u8)(view.data)[:view.size]}
	if r.failed {
		return .Native_Error
	}
	got := fmt.tprintf("> %d %d %s %s", opcode, handle, hex_text(bytes_of(request)), hex_text(bytes_of(payload)))
	if r.at >= len(r.lines) || !strings.has_prefix(r.lines[r.at], "> ") {
		replay_fail(r, got)
		return .Native_Error
	}
	fields := strings.split_n(r.lines[r.at], " ", 10, context.temp_allocator)
	op, _ := mln_plugin_abi.host_op_from_u32(opcode)
	#partial switch op {
	case .Register_Layer,
	     .Register_Expression,
	     .Register_Projection,
	     .Register_Member,
	     .Register_Feature_Transform,
	     .After_Gpu_Push:
		// The callbacks, and a push's id, are the process's.
		sent := hex_text(bytes_of(request)) if op != .After_Gpu_Push else "*"
		got = fmt.tprintf("> %d %d %s *", opcode, handle, sent)
		if payload.size != size_of(mln_plugin_abi.Registration_Callbacks) {
			replay_fail(r, "callbacks of another size")
			return .Native_Error
		}
		if fields[6] == "0" {
			append(&r.callbacks, (^mln_plugin_abi.Registration_Callbacks)(payload.data)^)
		}
	}
	if got != strings.join(fields[:5], " ", context.temp_allocator) {
		replay_fail(r, got)
		return .Native_Error
	}
	r.at += 1
	status, _ := strconv.parse_int(fields[6])
	if len(fields) > 9 {
		n := copy(out_diagnostic.message[:], fields[9])
		out_diagnostic.message[n] = 0
	}
	if fields[7] != "~" && out_reply != nil {
		written := out_reply.write(
			out_reply.context_,
			view_of(replay_bytes(r, fields[7])),
			view_of(replay_bytes(r, fields[8])),
		)
		testing.expect_value(r.t, written, mln_plugin_abi.Status.Ok)
	}
	return mln_plugin_abi.Status(status)
}

hex_text :: proc(bytes_: []u8) -> string {
	if len(bytes_) == 0 {
		return "-"
	}
	b := strings.builder_make(0, 2 * len(bytes_), context.temp_allocator)
	for byte_ in bytes_ {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

// Runs the next guest call of the transcript and expects its answer.
replay_invoke :: proc(r: ^Replay) {
	Answer :: struct {
		r:       ^Replay,
		replied: bool,
		reply:   [dynamic]u8,
		payload: [dynamic]u8,
	}
	fields := strings.split(r.lines[r.at], " ", context.temp_allocator)
	r.at += 1
	index, _ := strconv.parse_int(fields[1])
	op, _ := strconv.parse_u64(fields[2])
	answer := Answer {
		r       = r,
		reply   = make([dynamic]u8),
		payload = make([dynamic]u8),
	}
	defer delete(answer.reply)
	defer delete(answer.payload)
	writer := mln_plugin_abi.Reply_Writer {
		context_ = &answer,
		write = proc "c" (
			context_: rawptr,
			reply: mln_plugin_abi.Buffer_View,
			payload: mln_plugin_abi.Buffer_View,
		) -> mln_plugin_abi.Status {
			answer := (^Answer)(context_)
			context = answer.r.ctx
			answer.replied = true
			append(&answer.reply, ..([^]u8)(reply.data)[:reply.size])
			append(&answer.payload, ..([^]u8)(payload.data)[:payload.size])
			return .Ok
		},
	}
	diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
	callbacks := r.callbacks[index]
	status := callbacks.invoke(
		callbacks.user_data,
		u32(op),
		replay_handle(r, fields[3]),
		view_of(replay_bytes(r, fields[4])),
		view_of(replay_bytes(r, fields[5])),
		&writer,
		&diagnostic,
	)
	reply := hex_text(answer.reply[:]) if answer.replied else "~"
	if !r.failed && r.at < len(r.lines) && strings.has_prefix(r.lines[r.at], "= 0 <H") {
		value, err := mln_plugin_abi.decode_u64(answer.reply[:])
		testing.expect(r.t, err == nil && value != 0)
		reply = fmt.tprintf("<H%d>", len(r.handles))
		append(&r.handles, value)
	}
	message := string(cstring(&diagnostic.message[0]))
	got := fmt.tprintf("= %d %s %s %s", status, reply, hex_text(answer.payload[:]), message)
	replay_expect(r, strings.trim_right(got, " "))
}

// Writes `value` as the transcript does: floats by their bits, a struct's fields
// in order, an enum by its number, a set by its bits, a union's variant by its
// index and a nil `Maybe` as `none`.
//
// It writes a point as `{x y}` and any other array as `[..]`; `is_array` says
// that a pair of numbers is no point.
show :: proc(b: ^strings.Builder, value: any, is_array := false) {
	base := reflect.any_base(value)
	info := type_info_of(base.id)
	#partial switch v in info.variant {
	case ^runtime.Type_Info_Boolean:
		strings.write_string(b, "true" if (^bool)(base.data)^ else "false")
	case ^runtime.Type_Info_Integer:
		if v.signed {
			n, _ := reflect.as_i64(base)
			strings.write_i64(b, n)
		} else {
			n, _ := reflect.as_u64(base)
			strings.write_u64(b, n)
		}
	case ^runtime.Type_Info_Float:
		if info.size == size_of(f32) {
			fmt.sbprintf(b, "f%08x", (^u32)(base.data)^)
		} else {
			fmt.sbprintf(b, "f%016x", (^u64)(base.data)^)
		}
	case ^runtime.Type_Info_Enum:
		n, _ := reflect.as_i64(base)
		strings.write_i64(b, n)
	case ^runtime.Type_Info_Bit_Set:
		// Each set of the SDK has 32 bits.
		strings.write_u64(b, u64((^u32)(base.data)^))
	case ^runtime.Type_Info_Pointer:
		strings.write_u64(b, u64(uintptr((^rawptr)(base.data)^)))
	case ^runtime.Type_Info_String:
		fmt.sbprintf(b, "'%s'", (^string)(base.data)^)
	case ^runtime.Type_Info_Struct:
		strings.write_byte(b, '{')
		for i in 0 ..< reflect.struct_field_count(base.id) {
			if i != 0 {
				strings.write_byte(b, ' ')
			}
			field := reflect.struct_field_at(base.id, i)
			is_pair := field.name == "translate" || field.name == "anchor" || field.name == "pixels_to_gl_units"
			show(b, reflect.struct_field_value(base, field), is_pair)
		}
		strings.write_byte(b, '}')
	case ^runtime.Type_Info_Union:
		payload := reflect.get_union_variant(base)
		if payload.id == nil {
			strings.write_string(b, "none")
			return
		}
		if len(v.variants) > 1 {
			tag := reflect.get_union_variant_raw_tag(base)
			fmt.sbprintf(b, "#%d", tag if v.no_nil else tag - 1)
		}
		show(b, payload)
	case ^runtime.Type_Info_Array, ^runtime.Type_Info_Slice, ^runtime.Type_Info_Dynamic_Array:
		is_point := !is_array && (base.id == [2]f32 || base.id == [2]f64 || base.id == [2]i16)
		strings.write_byte(b, '{' if is_point else '[')
		for i in 0 ..< reflect.length(base) {
			if i != 0 {
				strings.write_byte(b, ' ')
			}
			show(b, reflect.index(base, i))
		}
		strings.write_byte(b, '}' if is_point else ']')
	case:
		fmt.sbprintf(b, "%v?", value.id)
	}
}

// Expects the plugin to have seen `value`, or `err`, under `label`.
tr :: proc(r: ^Replay, label: string, value: any, err: mln_plugin.Error = nil, loc := #caller_location) {
	b := strings.builder_make(r.ctx.allocator)
	defer strings.builder_destroy(&b)
	fmt.sbprintf(&b, ": %s ", label)
	if err == nil {
		show(&b, value)
	} else {
		// The transcript numbers the statuses that have a name from 0.
		code := i32(err.status)
		#partial switch err.status {
		case .Invalid_Argument,
		     .Invalid_State,
		     .Wrong_Thread,
		     .Unsupported,
		     .Native_Error,
		     .Cancelled,
		     .Busy,
		     .Target_Lost:
			code = -1 - code
		case .Not_Found, .Already_Exists:
			code = -2 - code
		case:
			code += 100
		}
		fmt.sbprintf(&b, "error %d %s", code, err.message)
	}
	replay_expect(r, strings.to_string(b), loc)
}

// `tr` of a result that is only an error, `ok` for none.
tr_ok :: proc(r: ^Replay, label: string, err: mln_plugin.Error, loc := #caller_location) {
	if err != nil {
		tr(r, label, nil, err, loc)
		return
	}
	replay_expect(r, fmt.tprintf(": %s ok", label), loc)
}

// `tr` of an optional slice, nil for none.
tr_slice :: proc(r: ^Replay, label: string, value: []$T, loc := #caller_location) {
	tr(r, label, Maybe([]T)(value) if raw_data(value) != nil else nil, loc = loc)
}

// `tr` of the id of the texture `value`, which this destroys first.
tr_texture :: proc(
	r: ^Replay,
	label: string,
	value: ^mln_plugin.Texture,
	err: mln_plugin.Error = nil,
	loc := #caller_location,
) {
	if value != nil && err == nil {
		id := mln_plugin.texture_id(value)
		mln_plugin.texture_destroy(value)
		tr(r, label, id, loc = loc)
		return
	}
	tr(r, label, Maybe(u64)(nil), err, loc)
}

HUGE :: 1 << 32
REPLAY_TILE :: mln_plugin.Tile_Id{9, -1, 8, 70, 90}
REPLAY_COLOR :: mln_plugin.Color{0.1, 0.2, 0.3, 0.4}
REPLAY_VEC2 :: [2]f32{0.5, -0.25}
REPLAY_PLACE :: mln_plugin.Lat_Lng{10.5, 20.25}
REPLAY_POINT :: [2]i16{-7, 300}
REPLAY_RANGE :: mln_plugin.Draw_Range{1, 2, -3, 4, 5}

// A program descriptor with every kind of buffer, attribute and source, or with
// nothing but its name.
replay_create_program :: proc(
	creator: ^$C,
	create: proc(creator: ^C, desc: ^mln_plugin.Program_Desc) -> (^mln_plugin.Program, mln_plugin.Error),
	full: bool,
) -> (
	^mln_plugin.Program,
	mln_plugin.Error,
) {
	if !full {
		return create(creator, &{name = "empty", projection = .Own})
	}
	members := []mln_plugin.Block_Member {
		{"a", mln_plugin.Block_Member_Type_Float{}, 0},
		{"b", mln_plugin.Block_Member_Type_Int{}, 4},
		{"c", mln_plugin.Block_Member_Type_Uint{}, 8},
		{"d", mln_plugin.Block_Member_Type_Vec2{}, 16},
		{"e", mln_plugin.Block_Member_Type_Vec3{}, 32},
		{"f", mln_plugin.Block_Member_Type_Vec4{}, 48},
		{"g", mln_plugin.Block_Member_Type_Mat4{}, 64},
		{"h", u32(3), 128},
	}
	attributes: [len(mln_plugin.Attribute_Format)]mln_plugin.Attribute_Desc
	for &attribute, i in attributes {
		attribute = {"a_any", mln_plugin.Attribute_Format(i), mln_plugin.Variants_All{}}
	}
	all := mln_plugin.Variants_All{}
	return create(
		creator,
		&{
			name = "program",
			buffers = {
				{"uniform", .Uniform, 1, .Vertex, all, mln_plugin.Block_Desc{"Block", 176, members}, 0},
				{"draw", .Draw_Uniform, 2, .Fragment, mln_plugin.Variants_Standing{}, nil, 0},
				{"storage", .Storage, 3, .Both, mln_plugin.Variants_Per_Vertex{}, nil, 48},
				{"uints", .Vertices_Uint, 4, .Vertex, string("HAS_X"), nil, 0},
				{"floats", .Vertices_Float, 5, .Vertex, all, nil, 0},
			},
			paint_params = .Both,
			projection = .Per_Draw,
			attributes = attributes[:],
			instance_attributes = {mln_plugin.attribute_desc_standing("a_instance", .Float3)},
			textures = {
				{"filtered", .Filtered, .Fragment, all},
				{"unfiltered", .Unfiltered, .Fragment, mln_plugin.Variants_Standing{}},
				{"texels", .Texels, .Fragment, all},
				{"depth", .Depth_Compare, .Fragment, string("HAS_\"Y\"")},
			},
			properties = {"fill-color", "fill-opacity"},
			wgsl = mln_plugin.Wgsl_Source{"wgsl v", "wgsl f", "wgsl p"},
			msl = mln_plugin.Msl_Source{"vertexMain", "fragmentMain", "msl\n\"s\"", true},
			hlsl = mln_plugin.Hlsl_Source{"hlsl s", "hlsl v", "hlsl f"},
			spirv = {3, 2, 35, 7},
			glsl_es = mln_plugin.Glsl_Es_Source {
				vertex = "glsl v",
				fragment = "glsl f",
				member_precisions = {{"B", .Low, {"x", "y"}}, {"C", .Medium, {}}},
				attribute_precisions = {{.High, {"a_pos"}}},
				highp_samplers = {"u_image"},
			},
		},
	)
}

// What the style member parses.
Parsed :: struct {
	text:   string, // Owned, from `allocator`.
	number: mln_plugin.Compiled_Expr(f32),
	color:  mln_plugin.Compiled_Expr(mln_plugin.Color),
	vec2:   mln_plugin.Compiled_Expr([2]f32),
}

Replay_Member :: struct {
	r:     ^Replay,
	place: mln_plugin.Member_Place,
}

@(rodata)
replay_member_type := mln_plugin.Style_Member_Type(Replay_Member) {
	name = "org.example:parsed",
	place = proc(member: ^Replay_Member) -> mln_plugin.Member_Place {return member.place},
	parse = proc(
		member: ^Replay_Member,
		json_: string,
		cx: ^mln_plugin.Expr_Compile_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: support.Erased,
		err: mln_plugin.Error,
	) {
		tr(member.r, "parse", json_)
		// The test's allocator, which tells what is not freed.
		context.allocator = member.r.ctx.allocator
		number := mln_plugin.expr_compile_cx_compile_f32(cx, "[\"zoom\"]") or_return
		color := mln_plugin.expr_compile_cx_compile_color(cx, "\"red\"") or_return
		vec2 := mln_plugin.expr_compile_cx_compile_vec2(cx, "[1,2]") or_return
		parsed := Parsed{strings.clone(json_, support.process_allocator()), number, color, vec2}
		return support.erased_make(parsed, proc(parsed: ^Parsed) {
					delete(parsed.text, support.process_allocator())
					mln_plugin.compiled_expr_destroy(&parsed.number)
					mln_plugin.compiled_expr_destroy(&parsed.color)
					mln_plugin.compiled_expr_destroy(&parsed.vec2)
				}, allocator), nil
	},
}

tr_parsed :: proc(r: ^Replay, label: string, parsed: ^Parsed, loc := #caller_location) {
	text: Maybe(string)
	if parsed != nil {
		text = parsed.text
	}
	tr(r, label, text, loc = loc)
}

replay_evaluated :: proc(r: ^Replay, e: ^mln_plugin.Evaluated_Layer) {
	tr(r, "id", mln_plugin.evaluated_layer_id(e))
	tr(r, "id", mln_plugin.evaluated_layer_id(e))
	tr(r, "is_constant", mln_plugin.evaluated_layer_paint_is_constant(e, 1))
	{v, err := mln_plugin.evaluated_layer_paint_f32(e, 2); tr(r, "f32", v, err)}
	{v, err := mln_plugin.evaluated_layer_paint_f32_constant_or(e, 3, 0.25); tr(r, "f32_or", v, err)}
	{v, err := mln_plugin.evaluated_layer_paint_bool(e, 4); tr(r, "bool", v, err)}
	{v, err := mln_plugin.evaluated_layer_paint_color(e, 5); tr(r, "color", v, err)}
	{v, err := mln_plugin.evaluated_layer_paint_color_constant_or(e, 6, REPLAY_COLOR); tr(r, "color_or", v, err)}
	{v, err := mln_plugin.evaluated_layer_paint_vec2(e, 7); tr(r, "vec2", v, err)}
	{v, err := mln_plugin.evaluated_layer_paint_lat_lng(e, 8); tr(r, "lat_lng", v, err)}
	{v, err := mln_plugin.evaluated_layer_paint_rotation_degrees(e, 9); tr(r, "rotation", v, err)}
	for _ in 0 ..< 2 {
		v, err := mln_plugin.evaluated_layer_paint_str(e, 10)
		tr(r, "str", v, err)
	}
	{v, err := mln_plugin.evaluated_layer_paint_enum(e, 11); tr(r, "enum", v, err)}
	m := mln_plugin.evaluated_layer_paint_map(e, 12)
	{
		keys, err := mln_plugin.paint_map_keys(m)
		tr(r, "keys", keys, err)
		for key in keys {
			delete(key)
		}
		delete(keys, context.allocator)
	}
	tr(r, "map_is_constant", mln_plugin.paint_map_is_constant(m, "one"))
	{v, err := mln_plugin.paint_map_f32(m, "one"); tr(r, "map_f32", v, err)}
	{v, err := mln_plugin.paint_map_bool(m, "one"); tr(r, "map_bool", v, err)}
	{v, err := mln_plugin.paint_map_color(m, "one"); tr(r, "map_color", v, err)}
	{v, err := mln_plugin.paint_map_vec2(m, "one"); tr(r, "map_vec2", v, err)}
	{v, err := mln_plugin.paint_map_lat_lng(m, "one"); tr(r, "map_lat_lng", v, err)}
	{v, err := mln_plugin.paint_map_rotation_degrees(m, "one"); tr(r, "map_rotation", v, err)}
	{
		v, err := mln_plugin.paint_map_string(m, "one")
		tr(r, "map_string", v, err)
		delete(v.? or_else "")
	}
	{v, err := mln_plugin.paint_map_enum_index(m, "é"); tr(r, "map_enum", v, err)}
	tr_parsed(r, "member", mln_plugin.evaluated_layer_member(e, "org.example:parsed", Parsed))
	other := mln_plugin.evaluated_layer_member(e, "org.example:parsed", u32)
	tr(r, "other_member", Maybe(u32)(other^) if other != nil else nil)
}

// Destroys `value`.
replay_loaded :: proc(r: ^Replay, resource: ^mln_plugin.Loaded_Resource) {
	if resource == nil {
		tr(r, "resource", Maybe(bool)(nil))
		return
	}
	defer mln_plugin.loaded_resource_destroy(resource)
	tr(r, "resource", mln_plugin.loaded_resource_id(resource))
	tr(r, "buffers", mln_plugin.loaded_resource_buffer_count(resource))
	for index in ([]int{0, 1, 0, 2}) {
		tr_slice(r, "buffer", mln_plugin.loaded_resource_buffer(resource, index))
	}
	tr(r, "images", mln_plugin.loaded_resource_image_count(resource))
	for index in ([]int{0, 1, 0, 2}) {
		tr(r, "image", testkit.maybe(mln_plugin.loaded_resource_image(resource, index)))
	}
	weak, err := mln_plugin.loaded_resource_downgrade(resource)
	if err != nil {
		tr(r, "downgrade", nil, err)
		return
	}
	// The transcript releases the weak reference first.
	defer mln_plugin.weak_resource_destroy(&weak)
	tr(r, "downgrade", weak.id)
	tr(r, "is_alive", mln_plugin.weak_resource_is_alive(&weak))
}

replay_geometry :: proc(r: ^Replay, g: ^mln_plugin.Tile_Geometry) {
	tr(r, "vertex_streams", mln_plugin.tile_geometry_vertex_stream_count(g))
	tr(r, "index_streams", mln_plugin.tile_geometry_index_stream_count(g))
	for index in ([]u32{0, 1, 2, max(u32)}) {
		tr(r, "vertex_count", mln_plugin.tile_geometry_vertex_count(g, mln_plugin.Vertex_Stream_Id(index)))
		tr(r, "vertex_stride", mln_plugin.tile_geometry_vertex_stride(g, mln_plugin.Vertex_Stream_Id(index)))
		tr(r, "index_count", mln_plugin.tile_geometry_index_count(g, mln_plugin.Index_Stream_Id(index)))
	}
	tr(r, "draw_ranges", mln_plugin.tile_geometry_draw_ranges(g))
	tr(r, "metadata", mln_plugin.tile_geometry_metadata(g))
	tr(r, "max_elevation", mln_plugin.tile_geometry_max_elevation(g))
	tr(r, "factor", mln_plugin.tile_geometry_binder_interpolation_factor(g, "roads", 2, 3.5))
	tr(r, "map_factor", mln_plugin.tile_geometry_binder_map_interpolation_factor(g, "roads", 3, "one", 4.5))
	tr(r, "max_f32", testkit.maybe(mln_plugin.tile_geometry_binder_statistics_max_f32(g, "roads", 4)))
}

replay_whole_tile :: proc(r: ^Replay, tile: ^mln_plugin.Tile) {
	tr(r, "tile", mln_plugin.tile_id(tile))
	tr(r, "draw_id", mln_plugin.Tile_Id(mln_plugin.tile_draw_id(tile)))
	tr(r, "shadow_only", mln_plugin.tile_shadow_only(tile))
	tr(r, "passes", mln_plugin.tile_render_passes(tile))
	tr(r, "opaque", mln_plugin.tile_has_data_for_pass(tile, .Opaque))
	tr(r, "translucent", mln_plugin.tile_has_data_for_pass(tile, .Translucent))
	if g := mln_plugin.tile_geometry(tile); g != nil {
		replay_geometry(r, g)
	} else {
		tr(r, "geometry", Maybe(bool)(nil))
	}
	vertices := mln_plugin.tile_geometry_vertices(tile, mln_plugin.Vertex_Stream_Id(1))
	tr(r, "vertices", vertices != nil)
	mln_plugin.vertex_buffer_destroy(vertices)
	indexes := mln_plugin.tile_geometry_indexes(tile, mln_plugin.Index_Stream_Id(2))
	tr(r, "indexes", indexes != nil)
	mln_plugin.index_buffer_destroy(indexes)
	tr(r, "raster", testkit.maybe(mln_plugin.tile_raster_info(tile)))
	tr(r, "raster", testkit.maybe(mln_plugin.tile_raster_info(tile)))
	replay_loaded(r, mln_plugin.tile_resource(tile, 3))
	tr(r, "placement_version", mln_plugin.tile_placement_version(tile))
	tr(r, "placement_states", mln_plugin.tile_placement_states(tile))
}

replay_view :: proc(r: ^Replay, v: ^mln_plugin.View) {
	tr(r, "view", mln_plugin.view_info(v))
	tr(r, "view", mln_plugin.view_info(v))
	tr(r, "eye", mln_plugin.view_eye_world(v))
	{
		World :: struct {
			x, y: f64,
		}
		x, y, err := mln_plugin.view_world_from_lat_lng(v, REPLAY_PLACE)
		tr(r, "world", World{x, y}, err)
	}
	{value, err := mln_plugin.view_lat_lng_near_center(v, REPLAY_PLACE); tr(r, "near", value, err)}
	tr(r, "ground_meters", mln_plugin.view_ground_meters_per_world_unit_at(v, REPLAY_PLACE))
	{value, err := mln_plugin.view_world_copies(v); tr(r, "copies", value, err); delete(value, context.allocator)}
	{
		value, err := mln_plugin.view_project_tile_point(v, mln_plugin.Draw_Tile_Id(REPLAY_TILE), 1, 2, 3)
		tr(r, "project", value, err)
	}
	tr(r, "scale_at", mln_plugin.view_map_aligned_scale_at(v, REPLAY_TILE, 4, 5))
	tr(r, "extrude", mln_plugin.view_globe_extrude_scale(v, REPLAY_TILE))
	{
		value, err := mln_plugin.view_tile_unit_translation(v, REPLAY_TILE, REPLAY_VEC2, .Viewport)
		tr(r, "translation", value, err)
	}
	{value, err := mln_plugin.view_tile_ground_frame(v, REPLAY_TILE, 6, 7); tr(r, "ground_frame", value, err)}
	tr(r, "height_meters", mln_plugin.view_height_meters_per_world_unit(v))
	tr(r, "height_meters", mln_plugin.view_height_meters_per_world_unit(v))
}

replay_whole_frame :: proc(r: ^Replay, f: ^mln_plugin.Frame) {
	tr(r, "frame", mln_plugin.frame_info(f))
	replay_view(r, mln_plugin.frame_view(f))
	tr(r, "light", mln_plugin.frame_light(f))
	{
		transform := mln_plugin.Tile_Transform{{1, 2}, .Viewport, .Near_Clipped, true, 0.75}
		value, err := mln_plugin.frame_tile_projection(f, mln_plugin.Draw_Tile_Id(REPLAY_TILE), transform)
		tr(r, "projection", value, err)
	}
	tr(r, "camera_relative", mln_plugin.frame_camera_relative_projection(f, {1, 2, 3}, true))
	tr(r, "ground_height", mln_plugin.frame_ground_height(f, mln_plugin.Draw_Tile_Id(REPLAY_TILE), 1.5, 2.5))
	tr_texture(r, "depth_texture", mln_plugin.frame_ground_depth_texture(f))
	if shadow, ok := mln_plugin.frame_shadow(f); ok {
		tr(r, "params", shadow.params)
		tr(r, "receiver", shadow.frame_receiver)
		{texture, err := mln_plugin.frame_shadow_map(&shadow); tr_texture(r, "map", texture, err)}
		transform := mln_plugin.Tile_Transform{{3, 4}, .Map, .Pixel_Aligned, false, 0.5}
		{
			value, err := mln_plugin.frame_shadow_caster_projection(
				&shadow,
				mln_plugin.Draw_Tile_Id(REPLAY_TILE),
				transform,
			)
			tr(r, "caster", value, err)
		}
		transform = mln_plugin.Tile_Transform{}
		value, err := mln_plugin.frame_shadow_tile_receiver(&shadow, mln_plugin.Draw_Tile_Id(REPLAY_TILE), transform)
		tr(r, "tile_receiver", value, err)
	} else {
		tr(r, "shadow", Maybe(bool)(nil))
	}
	for _ in 0 ..< 2 {
		shapes := make([dynamic]mln_plugin.Collision_Shape)
		defer delete(shapes)
		it := mln_plugin.frame_collision_shapes(f)
		for shape in mln_plugin.frame_collision_shapes_next(&it) {
			append(&shapes, shape)
		}
		tr(r, "shapes", shapes)
	}
}

replay_program :: proc(
	res: ^mln_plugin.Resources,
	full: bool = false,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	return replay_create_program(res, mln_plugin.resources_create_program, full)
}

// Destroys the buffer, then `tr_ok`.
tr_vertices :: proc(
	r: ^Replay,
	label: string,
	buffer: ^mln_plugin.Vertex_Buffer,
	err: mln_plugin.Error,
	loc := #caller_location,
) {
	buffer := buffer
	mln_plugin.vertex_buffer_destroy(buffer)
	tr_ok(r, label, err, loc)
}

// Destroys the buffer, then `tr_ok`.
tr_indexes :: proc(
	r: ^Replay,
	label: string,
	buffer: ^mln_plugin.Index_Buffer,
	err: mln_plugin.Error,
	loc := #caller_location,
) {
	buffer := buffer
	mln_plugin.index_buffer_destroy(buffer)
	tr_ok(r, label, err, loc)
}

tr_mesh :: proc(r: ^Replay, res: ^mln_plugin.Resources, desc: ^mln_plugin.Mesh_Desc, loc := #caller_location) {
	mesh, err := mln_plugin.resources_create_mesh(res, desc)
	seq := mln_plugin.mesh_seq(mesh) if err == nil else 0
	mln_plugin.mesh_destroy(mesh)
	tr(r, "mesh", seq, err, loc)
}

// The transcript's host answers every call that makes an object the next call
// needs, so an error here follows a line that differed.
replay_resources :: proc(r: ^Replay, res: ^mln_plugin.Resources, frame: ^mln_plugin.Frame) -> (err: mln_plugin.Error) {
	first, first_err := replay_program(res, full = true)
	defer mln_plugin.program_destroy(first)
	tr_ok(r, "program", first_err)
	{
		empty, empty_err := replay_program(res)
		mln_plugin.program_destroy(empty)
		tr_ok(r, "program", empty_err)
	}
	program := replay_program(res) or_return
	defer mln_plugin.program_destroy(program)
	{id, id_err := mln_plugin.program_buffer_id(program, "draw"); tr(r, "buffer_id", id, id_err)}
	{slot, slot_err := mln_plugin.program_texture_slot(program, "image-2"); tr(r, "texture_slot", slot, slot_err)}
	{slot, slot_err := mln_plugin.program_texture_slot(program, "image-3"); tr(r, "texture_slot", slot, slot_err)}

	{b, b_err := mln_plugin.resources_create_vertices(res, {1, 2, 3, 4}, 2, 2); tr_vertices(r, "vertices", b, b_err)}
	{b, b_err := mln_plugin.resources_create_vertices(res, nil, HUGE, 2); tr_vertices(r, "vertices", b, b_err)}
	{
		b, b_err := mln_plugin.resources_create_dynamic_vertices(res, {5, 6}, 1, 2)
		tr_vertices(r, "dynamic_vertices", b, b_err)
	}
	{
		b, b_err := mln_plugin.resources_create_dynamic_vertices(res, nil, HUGE, 2)
		tr_vertices(r, "dynamic_vertices", b, b_err)
	}
	vertices := mln_plugin.resources_create_vertices(res, {1, 2}, 1, 2) or_return
	defer mln_plugin.vertex_buffer_destroy(vertices)
	tr(r, "update_vertices", mln_plugin.resources_update_vertices(res, vertices, {7, 8}))
	{b, b_err := mln_plugin.resources_create_indexes(res, {1, 2, 770}); tr_indexes(r, "indexes", b, b_err)}
	{b, b_err := mln_plugin.resources_quad_indexes(res); tr_indexes(r, "quad_indexes", b, b_err)}
	indexes := mln_plugin.resources_quad_indexes(res) or_return
	defer mln_plugin.index_buffer_destroy(indexes)
	for format, i in mln_plugin.Texture_Format {
		sampler := mln_plugin.Sampler_State {
			filter         = .Nearest if i % 2 == 0 else .Linear,
			wrap_u         = .Repeat if i % 3 == 0 else .Clamp,
			wrap_v         = .Clamp if i < 3 else .Repeat,
			max_anisotropy = 4 + u8(i),
			mipmapped      = i % 4 == 1,
		}
		made, made_err := mln_plugin.resources_create_texture(res, format, sampler)
		tr_texture(r, "texture", made, made_err)
	}
	plain := mln_plugin.SAMPLER_STATE_DEFAULT
	texture := mln_plugin.resources_create_texture(res, .R8_Unorm, plain) or_return
	defer mln_plugin.texture_destroy(texture)
	other_texture := mln_plugin.resources_create_texture(res, .R8_Unorm, plain) or_return
	defer mln_plugin.texture_destroy(other_texture)
	tr_ok(r, "write", mln_plugin.resources_write_texture(res, texture, {1, 2}, 2, 1))
	tr_ok(r, "write_region", mln_plugin.resources_write_texture_region(res, texture, {3}, 5, 6, 7, 8))
	for channel_type in mln_plugin.Texture_Channel_Type {
		made, made_err := mln_plugin.resources_create_target(res, 64, 32, channel_type, REPLAY_COLOR)
		mln_plugin.target_destroy(made)
		tr_ok(r, "target", made_err)
	}
	target := mln_plugin.resources_create_target(res, 1, 2, .Float, REPLAY_COLOR) or_return
	defer mln_plugin.target_destroy(target)
	tr_ok(r, "set_size", mln_plugin.target_set_size(target, res, 3, 4))
	tr(r, "holds", mln_plugin.target_holds(target, res))
	tr_texture(r, "target_texture", mln_plugin.target_texture(target))

	unused := replay_program(res) or_return
	mln_plugin.program_destroy(unused)
	replay_meshes(r, res, program, vertices, indexes, texture, other_texture, frame) or_return
	return nil
}

replay_meshes :: proc(
	r: ^Replay,
	res: ^mln_plugin.Resources,
	program: ^mln_plugin.Program,
	vertices: ^mln_plugin.Vertex_Buffer,
	indexes: ^mln_plugin.Index_Buffer,
	texture: ^mln_plugin.Texture,
	other_texture: ^mln_plugin.Texture,
	frame: ^mln_plugin.Frame,
) -> (
	err: mln_plugin.Error,
) {
	attributes: [len(mln_plugin.Attribute_Format)]mln_plugin.Vertex_Attribute
	for &attribute, i in attributes {
		attribute = {"a_any", mln_plugin.Attribute_Format(i), 4}
	}
	bindings := []mln_plugin.Vertex_Binding{{vertices, 8, 3, attributes[:]}, {vertices, 12, 0, nil}}
	image_2 := mln_plugin.program_texture_slot(program, "image-2") or_return
	image_0 := mln_plugin.program_texture_slot(program, "image-0") or_return
	slots := []mln_plugin.Mesh_Desc_Texture{{image_2, texture}, {image_0, other_texture}}
	desc := mln_plugin.Mesh_Desc {
		program            = program,
		projection_variant = .Mercator,
		extra_defines      = {"ONE", "TWO=2"},
		color_mode         = .Alpha_Blended,
		cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
		draw_mode          = mln_plugin.Draw_Mode_Triangles{},
		vertex_bindings    = bindings,
		vertex_count       = 4,
		instance_bindings  = bindings[1:],
		indexes            = indexes,
		ranges             = {REPLAY_RANGE, mln_plugin.draw_range_indexes(6)},
		textures           = slots,
	}
	tr_mesh(r, res, &desc)
	desc.vertex_bindings = nil
	desc.instance_bindings = nil
	desc.extra_defines = nil
	desc.ranges = nil
	image_1 := mln_plugin.program_texture_slot(program, "image-1") or_return
	_ = mln_plugin.program_texture_slot(program, "image-1") or_return
	desc.textures = {{image_1, texture}, {image_1, other_texture}}
	tr_mesh(r, res, &desc)
	desc.vertex_count = HUGE
	tr_mesh(r, res, &desc)
	desc.vertex_count = 1
	desc.textures = slots
	Modes :: struct {
		color:   mln_plugin.Color_Mode,
		draw:    mln_plugin.Draw_Mode,
		side:    mln_plugin.Cull_Face_Side,
		variant: mln_plugin.Projection_Variant,
	}
	modes := []Modes {
		{.Destination_Over, mln_plugin.Draw_Mode_Triangle_Strip{}, .Front, .Globe},
		{.Unblended, mln_plugin.Draw_Mode_Triangle_Fan{}, .Front_And_Back, .Mercator_Standing},
		{.Additive, mln_plugin.Draw_Mode_Lines(1.5), .Back, .Globe_Standing},
		{.Disabled, mln_plugin.Draw_Mode_Line_Loop(2.5), .Back, .Mercator},
		{.Alpha_Blended, mln_plugin.Draw_Mode_Line_Strip(3.5), .Back, .Mercator},
		{.Alpha_Blended, mln_plugin.Draw_Mode_Points(4.5), .Back, .Mercator},
	}
	for mode in modes {
		desc.color_mode = mode.color
		desc.draw_mode = mode.draw
		desc.cull_face_mode = {true, mode.side, .Cw}
		desc.projection_variant = mode.variant
		tr_mesh(r, res, &desc)
	}
	mesh := mln_plugin.resources_create_mesh(res, &desc) or_return
	defer mln_plugin.mesh_destroy(mesh)
	image_1 = mln_plugin.program_texture_slot(program, "image-1") or_return
	tr_ok(r, "set_texture", mln_plugin.mesh_set_texture(mesh, res, image_1, texture))
	image_2 = mln_plugin.program_texture_slot(program, "image-2") or_return
	tr_ok(r, "set_texture", mln_plugin.mesh_set_texture(mesh, res, image_2, nil))
	image_1 = mln_plugin.program_texture_slot(program, "image-1") or_return
	tr_ok(r, "set_sampler", mln_plugin.mesh_set_sampler(mesh, res, image_1, mln_plugin.SAMPLER_STATE_DEFAULT))
	tr_ok(r, "bind", mln_plugin.mesh_bind_vertices(mesh, res, &bindings[0]))
	{
		heights, heights_err := mln_plugin.resources_create_ground_heights(res)
		mln_plugin.ground_heights_destroy(heights)
		tr_ok(r, "heights", heights_err)
	}
	heights := mln_plugin.resources_create_ground_heights(res) or_return
	defer mln_plugin.ground_heights_destroy(heights)
	centers := [][2]i16{REPLAY_POINT, {1, 2}}
	tr_ok(
		r,
		"apply",
		mln_plugin.ground_heights_apply(
			heights,
			mesh,
			res,
			frame,
			mln_plugin.Draw_Tile_Id(REPLAY_TILE),
			"a_height",
			centers,
		),
	)
	return nil
}

Replay_Layer :: struct {
	r:          ^Replay,
	index:      int,
	properties: [11]mln_plugin.Property_Desc, // of the first layer
	inner:      [2]mln_plugin.Property_Default, // what the last property maps to
}

Replay_Instance :: struct {
	r:           ^Replay,
	evaluations: u32,
}

Replay_Resources :: struct {
	value: u32,
}

@(rodata)
replay_variants := [2]string{"a", "b"}

replay_layer_make :: proc(r: ^Replay, index: int) -> (layer: Replay_Layer) {
	layer.r = r
	layer.index = index
	defaults := [11]mln_plugin.Property_Default {
		mln_plugin.Property_Default_Float(1.5),
		true,
		REPLAY_COLOR,
		mln_plugin.COLOR_NONE,
		REPLAY_VEC2,
		REPLAY_PLACE,
		mln_plugin.Property_Default_Rotation_Degrees(45),
		string("text"),
		mln_plugin.Property_Default_Enum{replay_variants[:], 1},
		mln_plugin.Property_Default_Resource{"https://example.org/x", mln_plugin.RESOURCE_USE_ALL, 4},
		false, // `init` sets it, once the layer stays put.
	}
	for &property, i in layer.properties {
		property = {
			name           = "property",
			scope          = .Paint if i % 2 == 0 else .Layout,
			data_driven    = i % 3 == 0,
			paint_lays_out = i % 4 == 0,
			attribute_name = "a_property" if i % 3 == 0 else "",
			default        = defaults[i],
			transitions    = i < 5,
		}
	}
	return layer
}

replay_layer_type := mln_plugin.Layer_Plugin_Type(Replay_Layer, Replay_Instance, Replay_Resources) {
	instance_type = &replay_instance_type,
	desc = proc(layer: ^Replay_Layer) -> mln_plugin.Layer_Desc {
		i := layer.index
		return {
			name = "layer",
			input = mln_plugin.Layer_Input(i),
			tile_order = mln_plugin.Tile_Order(i % 2),
			terrain_mode = mln_plugin.Terrain_Mode(i % 4),
			is_volume = i == 1,
			properties = layer.properties[:] if i == 0 else nil,
			reports_content_elevation = i == 2,
			reads_style_images = i == 3,
			participates_in_placement = i == 4,
		}
	},
	init = proc(layer: ^Replay_Layer, host: ^mln_plugin.Host) -> mln_plugin.Error {
		context.allocator = replay_allocator(layer.r)
		if layer.index == 0 {
			layer.inner[1] = mln_plugin.Property_Default_Resource{"", {.Layout}, 0}
			layer.inner[0] = &layer.inner[1]
			layer.properties[10].default = &layer.inner[0]
			program, err := replay_create_program(host, mln_plugin.host_create_program, true)
			mln_plugin.program_destroy(program)
			tr_ok(layer.r, "init", err)
		}
		return nil
	},
	create_instance = proc(
		layer: ^Replay_Layer,
		e: ^mln_plugin.Evaluated_Layer,
	) -> (
		instance: Replay_Instance,
		err: mln_plugin.Error,
	) {
		context.allocator = replay_allocator(layer.r)
		replay_evaluated(layer.r, e)
		return {r = layer.r}, nil
	},
	tile_fade_ns = proc(layer: ^Replay_Layer, e: ^mln_plugin.Evaluated_Layer) -> u64 {
		context.allocator = replay_allocator(layer.r)
		tr(layer.r, "id", mln_plugin.evaluated_layer_id(e))
		return 1 << 50
	},
	build_tile_geometry = proc(
		layer: ^Replay_Layer,
		cx: ^mln_plugin.Tile_Build_Cx,
		out: ^mln_plugin.Tile_Geometry_Builder,
	) -> mln_plugin.Error {
		context.allocator = replay_allocator(layer.r)
		replay_build(layer.r, cx)
		replay_build_out(layer.r, out)
		return mln_plugin.error_not_found("no geometry-é")
	},
	decode_resource = proc(
		layer: ^Replay_Layer,
		cx: ^mln_plugin.Resource_Decode_Cx,
		out: ^mln_plugin.Resource_Builder,
	) -> mln_plugin.Error {
		context.allocator = replay_allocator(layer.r)
		r := layer.r
		tr(r, "kind", mln_plugin.resource_decode_cx_kind(cx))
		tr(r, "url", mln_plugin.resource_decode_cx_url(cx))
		tr(r, "bytes", mln_plugin.resource_decode_cx_bytes(cx))
		tr_ok(r, "set_layout", mln_plugin.resource_builder_set_layout(out, {1, 2, 3}))
		{i, err := mln_plugin.resource_builder_add_buffer(out, {4, 5}); tr(r, "add_buffer", i, err)}
		{i, err := mln_plugin.resource_builder_add_encoded_image(out, {6}, .Premultiplied); tr(r, "add_image", i, err)}
		{i, err := mln_plugin.resource_builder_add_encoded_image(out, {7}, .Straight); tr(r, "add_image", i, err)}
		return nil
	},
	query_radius = proc(layer: ^Replay_Layer, g: ^mln_plugin.Tile_Geometry, e: ^mln_plugin.Evaluated_Layer) -> f32 {
		context.allocator = replay_allocator(layer.r)
		replay_geometry(layer.r, g)
		tr(layer.r, "id", mln_plugin.evaluated_layer_id(e))
		return 3.25
	},
}

replay_build :: proc(r: ^Replay, cx: ^mln_plugin.Tile_Build_Cx) {
	tr(r, "tile", mln_plugin.tile_build_cx_tile_id(cx))
	tr(r, "zoom", mln_plugin.tile_build_cx_zoom(cx))
	tr(r, "mode", mln_plugin.tile_build_cx_mode(cx))
	tr(r, "pixel_ratio", mln_plugin.tile_build_cx_pixel_ratio(cx))
	tr(r, "first_load", mln_plugin.tile_build_cx_first_load(cx))
	tr(r, "layers", mln_plugin.tile_build_cx_layer_count(cx))
	for index in 0 ..< 3 {
		id: Maybe(string)
		if e := mln_plugin.tile_build_cx_layer(cx, index); e != nil {
			id = mln_plugin.evaluated_layer_id(e)
		}
		tr(r, "layer", id)
	}
	{v, err := mln_plugin.tile_build_cx_eval_layout_f32(cx, 0, 1, true); tr(r, "f32", v, err)}
	{v, err := mln_plugin.tile_build_cx_eval_layout_bool(cx, 1, 2, false); tr(r, "bool", v, err)}
	{v, err := mln_plugin.tile_build_cx_eval_layout_color(cx, 2, 3, true); tr(r, "color", v, err)}
	{v, err := mln_plugin.tile_build_cx_eval_layout_vec2(cx, 3, 4, false); tr(r, "vec2", v, err)}
	{v, err := mln_plugin.tile_build_cx_eval_layout_lat_lng(cx, 4, 5, true); tr(r, "lat_lng", v, err)}
	{v, err := mln_plugin.tile_build_cx_eval_layout_rotation_degrees(cx, 5, 6, false); tr(r, "rotation", v, err)}
	for _ in 0 ..< 2 {
		v, err := mln_plugin.tile_build_cx_eval_layout_str(cx, 6, 7, true)
		tr(r, "str", v, err)
	}
	{v, err := mln_plugin.tile_build_cx_eval_layout_enum(cx, 7, 8, false); tr(r, "enum", v, err)}
	{v, err := mln_plugin.tile_build_cx_eval_layout_f32(cx, HUGE, 1, true); tr(r, "f32", v, err)}
	for layer in ([]int{1, HUGE}) {
		v, err := mln_plugin.tile_build_cx_eval_draw_resource(cx, layer, 2, true)
		tr(r, "draw_resource", v, err)
	}
	for layer in ([]int{3, 3, HUGE}) {
		v, err := mln_plugin.tile_build_cx_eval_layout_resource(cx, layer, 4, false)
		tr(r, "layout_resource", v, err)
	}
	tr(r, "features", mln_plugin.tile_build_cx_feature_count(cx))
	for index in ([]int{0, 1, 2, HUGE}) {
		info, err := mln_plugin.tile_build_cx_load_feature(cx, index)
		tr(r, "feature", info, err)
		mln_plugin.loaded_feature_info_destroy(&info)
	}
	for index in ([]int{0, 1, 2, HUGE}) {
		tr_slice(r, "ring", mln_plugin.tile_build_cx_feature_ring(cx, index))
	}
	{
		frames, err := mln_plugin.tile_build_cx_ground_frames(cx, {REPLAY_POINT, {1, 2}, {3, 4}})
		tr(r, "ground_frames", frames, err)
		delete(frames, context.allocator)
	}
	tr_ok(r, "populate", mln_plugin.tile_build_cx_populate_binders(cx, 5))
	tr_ok(r, "populate", mln_plugin.tile_build_cx_populate_binders(cx, HUGE))
	tr_ok(r, "index_feature", mln_plugin.tile_build_cx_index_current_feature(cx))
	tr_ok(r, "depend", mln_plugin.tile_build_cx_depend_on_image(cx, "marker"))
}

replay_build_out :: proc(r: ^Replay, out: ^mln_plugin.Tile_Geometry_Builder) {
	{
		stream, err := mln_plugin.tile_geometry_builder_add_vertices(out, {1, 2, 3, 4}, 2, 2)
		tr(r, "add_vertices", stream, err)
	}
	{stream, err := mln_plugin.tile_geometry_builder_add_vertices(out, nil, HUGE, 2)
		tr(r, "add_vertices", stream, err)}
	{stream, err := mln_plugin.tile_geometry_builder_add_indexes(out, {0, 1, 513}); tr(r, "add_indexes", stream, err)}
	tr_ok(r, "add_draw_range", mln_plugin.tile_geometry_builder_add_draw_range(out, REPLAY_RANGE))
	tr_ok(r, "set_metadata", mln_plugin.tile_geometry_builder_set_metadata(out, {9, 8}))
	tr_ok(r, "set_max_elevation", mln_plugin.tile_geometry_builder_set_max_elevation(out, 55.5))
	for cross_tile_key in ([]u64{0, 1 << 45}) {
		item := mln_plugin.Collision_Item{{1, 2}, 3, {4, 5, 6, 7}, 8, cross_tile_key, 9}
		tr_ok(r, "add_collision_item", mln_plugin.tile_geometry_builder_add_collision_item(out, item))
	}
}

replay_draw :: proc(r: ^Replay, group: ^mln_plugin.Draw_Group, mesh: ^mln_plugin.Mesh, program: ^mln_plugin.Program) {
	group := group
	projection := mln_plugin.Projection_Ubo {
		tile_mercator_coords  = {1, 2, 3, 4},
		clipping_plane        = {5, 6, 7, 8},
		projection_transition = 9,
		depth_offset          = 10,
		translate             = {11, 12},
		anchor                = {13, 14, 15, 16},
		anchor_angles         = {17, 18, 19, 20},
	}
	for i in 0 ..< 16 {
		projection.matrix_[i] = f32(i)
		projection.fallback_matrix[i] = f32(i) + 20
	}
	depths := []mln_plugin.Depth_Mode {
		mln_plugin.Depth_Mode_Layer{.L0, true},
		mln_plugin.Depth_Mode_Layer{.L1, false},
		mln_plugin.Depth_Mode_Layer{.L2, true},
		mln_plugin.Depth_Mode_Off{},
		mln_plugin.Depth_Mode_Volume{true},
	}
	blocks := [][]u8{{1, 2}, {3}, {4, 5, 6}}
	for depth, i in depths {
		options := mln_plugin.Draw_Options{-i64(i) - 1, i == 1, depth, i == 2}
		tr_ok(r, "push", mln_plugin.draw_group_push(group, mesh, options, blocks[:i % 4]))
	}
	plain: mln_plugin.Draw_Options
	tr_ok(
		r,
		"push_at",
		mln_plugin.draw_group_push_at(group, mesh, mln_plugin.Draw_Tile_Id(REPLAY_TILE), &projection, plain, {{7}}),
	)
	tr_ok(r, "set_block", mln_plugin.draw_group_set_block(group, program, "globals", {8, 9}))
	tr_ok(r, "set_composite", mln_plugin.draw_group_set_composite(group, {0.5, .Hue, true}))
}

@(rodata)
replay_instance_type := mln_plugin.Layer_Instance_Type(Replay_Instance, Replay_Resources) {
	evaluate              = replay_evaluate,
	update                = replay_update,
	create_tile_resources = replay_create_tile_resources,
	prepare               = replay_prepare,
	hit                   = replay_hit,
	hit_frame             = replay_hit_frame,
	lend                  = replay_lend,
}

replay_evaluate :: proc(self: ^Replay_Instance, cx: ^mln_plugin.Evaluate_Cx) -> mln_plugin.Evaluation {
	r := self.r
	context.allocator = replay_allocator(r)
	tr(r, "id", mln_plugin.evaluated_layer_id(mln_plugin.evaluate_cx_evaluated(cx)))
	tr(r, "time", testkit.maybe(mln_plugin.evaluate_cx_time_point_ns(cx)))
	constant := mln_plugin.compiled_expr_constant(f32(2))
	tr(r, "constant", mln_plugin.evaluate_cx_eval_expr_f32(cx, &constant, 1))
	parsed := mln_plugin.evaluated_layer_member(mln_plugin.evaluate_cx_evaluated(cx), "org.example:parsed", Parsed)
	if parsed != nil {
		tr(r, "eval_f32", mln_plugin.evaluate_cx_eval_expr_f32(cx, &parsed.number, 0.5))
		tr(r, "eval_color", mln_plugin.evaluate_cx_eval_expr_color(cx, &parsed.color, REPLAY_COLOR))
		tr(r, "eval_vec2", mln_plugin.evaluate_cx_eval_expr_vec2(cx, &parsed.vec2, REPLAY_VEC2))
	}
	self.evaluations += 1
	i := self.evaluations
	if i == 1 {
		return {passes = {.Translucent}}
	}
	return {
		passes = mln_plugin.RENDER_PASSES_ALL,
		solid_color = REPLAY_COLOR,
		drapes_by_bearing = i % 2 == 0,
		drapes_by_zoom = i % 3 == 0,
		needs_repaint = i % 4 == 0,
		repaint_after_ns = 1 << 46,
		reads_collision_shapes = i % 5 == 0,
		blend = mln_plugin.Layer_Blend(i % 6),
		casts_shadow = i % 4 == 1,
		placement = mln_plugin.Placement_Params {
			overlap = mln_plugin.Overlap_Mode(i % 3),
			ignore_placement = i % 2 == 0,
			pitch_with_map = i % 3 == 0,
			rotate_with_map = i % 3 == 1,
			translate_px = REPLAY_VEC2,
			translate_anchor = mln_plugin.Alignment(i % 2),
			box_scale = 1.5,
		},
	}
}

replay_update :: proc(self: ^Replay_Instance, cx: ^mln_plugin.Update_Cx) {
	r := self.r
	context.allocator = replay_allocator(r)
	tr(r, "id", mln_plugin.evaluated_layer_id(mln_plugin.update_cx_evaluated(cx)))
	tr(r, "source_max_zoom", testkit.maybe(mln_plugin.update_cx_source_max_zoom(cx)))
	tr(r, "tiles", mln_plugin.update_cx_tile_count(cx))
	for index in 0 ..< 3 {
		id: Maybe(mln_plugin.Tile_Id)
		if tile := mln_plugin.update_cx_tile(cx, index); tile != nil {
			id = mln_plugin.tile_id(tile)
		}
		tr(r, "tile", id)
	}
	tr_ok(
		r,
		"pick_tiles",
		mln_plugin.update_cx_pick_tiles(cx, {REPLAY_TILE, mln_plugin.tile_id_from_canonical(3, 2, 1)}),
	)
	tr_ok(r, "set_elevation_bounds", mln_plugin.update_cx_set_elevation_bounds(cx, -1.5, 2.5))
}

// Destroys `paint`, then `tr`s whether there was one.
tr_paint :: proc(r: ^Replay, paint: ^mln_plugin.Paint_Attributes, loc := #caller_location) {
	tr(r, "paint_attributes", paint != nil, loc = loc)
	mln_plugin.paint_attributes_destroy(paint)
}

// A mesh of `program`, which it borrows, with nothing to draw.
replay_empty_mesh :: proc(
	res: ^mln_plugin.Resources,
	program: ^mln_plugin.Program,
	indexes: ^mln_plugin.Index_Buffer,
	variant: mln_plugin.Projection_Variant,
	paint: ^mln_plugin.Paint_Attributes,
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	return mln_plugin.resources_create_mesh(
		res,
		&{
			program = program,
			projection_variant = variant,
			paint_attributes = paint,
			color_mode = .Alpha_Blended,
			cull_face_mode = mln_plugin.CULL_FACE_MODE_DISABLED,
			draw_mode = mln_plugin.Draw_Mode_Triangles{},
			indexes = indexes,
		},
	)
}

replay_create_tile_resources :: proc(
	self: ^Replay_Instance,
	cx: ^mln_plugin.Tile_Cx,
	previous: ^Replay_Resources,
) -> (
	resources: Maybe(Replay_Resources),
	err: mln_plugin.Error,
) {
	r := self.r
	context.allocator = replay_allocator(r)
	tr(r, "previous", Maybe(u32)(previous.value) if previous != nil else nil)
	next := previous.value + 1 if previous != nil else 1
	e := cx.evaluated
	tr(r, "id", mln_plugin.evaluated_layer_id(e))
	tr(r, "variant", cx.projection_variant)
	if next != 1 {
		return Maybe(Replay_Resources)(Replay_Resources{next}) if next != 3 else nil, nil
	}
	tile := cx.tile
	frame := cx.frame
	replay_whole_frame(r, frame)
	replay_whole_tile(r, tile)
	replay_loaded(r, mln_plugin.tile_cx_resource(cx, 4))
	replay_loaded(r, mln_plugin.tile_cx_paint_resource(cx, 5))
	res := cx.resources
	tr_paint(r, mln_plugin.tile_paint_attributes(tile, res, e))
	tr_paint(r, mln_plugin.tile_paint_attributes_with_keys(tile, res, e, {{3, "one"}, {300, ""}}))
	paint := mln_plugin.tile_paint_attributes(tile, res, e)
	defer mln_plugin.paint_attributes_destroy(paint)
	replay_resources(r, res, frame) or_return
	if paint != nil {
		program := replay_program(res) or_return
		defer mln_plugin.program_destroy(program)
		indexes := mln_plugin.resources_quad_indexes(res) or_return
		defer mln_plugin.index_buffer_destroy(indexes)
		mesh := replay_empty_mesh(res, program, indexes, .Mercator, paint) or_return
		defer mln_plugin.mesh_destroy(mesh)
		tr_ok(r, "set_paint", mln_plugin.mesh_set_paint(mesh, res, paint))
	}
	return Replay_Resources{next}, nil
}

replay_prepare :: proc(
	self: ^Replay_Instance,
	cx: ^mln_plugin.Prepare_Cx(Replay_Resources),
	draws: ^mln_plugin.Draws,
) {
	r := self.r
	context.allocator = replay_allocator(r)
	tr(r, "id", mln_plugin.evaluated_layer_id(cx.evaluated))
	tr(r, "frame", mln_plugin.frame_info(cx.frame))
	tr(r, "variant", cx.projection_variant)
	replay_loaded(r, mln_plugin.prepare_cx_paint_resource(cx, 6))
	tr(r, "tiles", mln_plugin.prepare_cx_tile_count(cx))
	for index in 0 ..< 3 {
		id: Maybe(mln_plugin.Tile_Id)
		if tile := mln_plugin.prepare_cx_tile(cx, index); tile != nil {
			id = mln_plugin.Tile_Id(mln_plugin.tile_draw_id(tile))
		}
		tr(r, "tile", id)
	}
	{
		resources, err := mln_plugin.prepare_cx_tile_resources(cx, REPLAY_TILE)
		value: Maybe(u32)
		if resources != nil {
			resources.value += 10
			value = resources.value
		}
		tr(r, "tile_resources", value, err)
	}
	{
		resources, res, err := mln_plugin.prepare_cx_tile_resources_and_allocator(cx, REPLAY_TILE)
		tr(r, "tile_resources", Maybe(u32)(resources.value) if resources != nil else nil, err)
		if err == nil {
			indexes, indexes_err := mln_plugin.resources_quad_indexes(res)
			tr_indexes(r, "quad_indexes", indexes, indexes_err)
		}
	}
	if cx.projection_variant != .Mercator {
		return
	}
	tr(r, "changes", mln_plugin.prepare_cx_take_tile_changes(cx, REPLAY_TILE))
	{
		picked := mln_plugin.prepare_cx_picked_tiles(cx)
		tr(r, "picked", picked)
		delete(picked, context.allocator)
	}
	tr_texture(r, "read_target", mln_plugin.prepare_cx_read_shared_target(cx, "glow"))
	tr(r, "destination", mln_plugin.prepare_cx_destination_info(cx))
	tr(r, "target_info", testkit.maybe(mln_plugin.prepare_cx_shared_target_info(cx, "glow")))
	tr(r, "image_version", mln_plugin.prepare_cx_style_image_version(cx))
	tr(r, "image_info", testkit.maybe(mln_plugin.prepare_cx_style_image_info(cx, "marker")))
	tr_texture(r, "image_texture", mln_plugin.prepare_cx_style_image_texture(cx, "marker"))
	tr_slice(r, "image_pixels", mln_plugin.prepare_cx_style_image_pixels(cx, "marker"))
	mln_plugin.prepare_cx_request_repaint(cx)
	mln_plugin.prepare_cx_request_repaint_after_ns(cx, 1 << 47)

	res := mln_plugin.prepare_cx_resources(cx)
	program, _ := replay_program(res)
	defer mln_plugin.program_destroy(program)
	indexes, _ := mln_plugin.resources_quad_indexes(res)
	defer mln_plugin.index_buffer_destroy(indexes)
	if r.failed {
		return
	}
	mesh, _ := replay_empty_mesh(res, program, indexes, .Globe, nil)
	defer mln_plugin.mesh_destroy(mesh)
	target, _ := mln_plugin.resources_create_target(res, 1, 2, .Float, REPLAY_COLOR)
	defer mln_plugin.target_destroy(target)
	// The transcript releases the indexes before the draws.
	mln_plugin.index_buffer_destroy(indexes)
	indexes = nil
	if r.failed {
		return
	}
	replay_draw(r, mln_plugin.draws_main(draws), mesh, program)
	replay_draw(r, mln_plugin.draws_shadow(draws), mesh, program)
	replay_draw(r, mln_plugin.draws_target(draws, target), mesh, program)
	for blend in mln_plugin.Layer_Blend {
		group := mln_plugin.draws_main(draws)
		tr_ok(r, "blend", mln_plugin.draw_group_set_composite(group, {0.25, blend, false}))
	}
	tr_ok(r, "lend", mln_plugin.draws_lend(draws, .Before_Passes))
	tr_ok(r, "lend", mln_plugin.draws_lend(draws, .Pass))
}

replay_hit :: proc(self: ^Replay_Instance, cx: ^mln_plugin.Hit_Cx) -> mln_plugin.Hit {
	r := self.r
	context.allocator = replay_allocator(r)
	tr(r, "info", mln_plugin.hit_cx_info(cx))
	tr(r, "id", mln_plugin.evaluated_layer_id(mln_plugin.hit_cx_evaluated(cx)))
	tr(r, "view", mln_plugin.view_info(mln_plugin.hit_cx_view(cx)))
	for index in ([]int{0, 1, 2, HUGE}) {
		tr_slice(r, "ring", mln_plugin.hit_cx_feature_ring(cx, index))
	}
	{v, err := mln_plugin.hit_cx_eval_paint_f32(cx, 1); tr(r, "paint_f32", v, err)}
	{v, err := mln_plugin.hit_cx_eval_paint_bool(cx, 2); tr(r, "paint_bool", v, err)}
	{v, err := mln_plugin.hit_cx_eval_paint_color(cx, 3); tr(r, "paint_color", v, err)}
	{v, err := mln_plugin.hit_cx_eval_paint_vec2(cx, 4); tr(r, "paint_vec2", v, err)}
	{v, err := mln_plugin.hit_cx_eval_paint_rotation_degrees(cx, 5); tr(r, "paint_rotation", v, err)}
	{v, err := mln_plugin.hit_cx_eval_paint_enum(cx, 6); tr(r, "paint_enum", v, err)}
	{v, err := mln_plugin.hit_cx_eval_paint_string(cx, 7); tr(r, "paint_string", v, err); delete(v)}
	{v, err := mln_plugin.hit_cx_eval_layout_f32(cx, 8); tr(r, "layout_f32", v, err)}
	{v, err := mln_plugin.hit_cx_eval_layout_bool(cx, 9); tr(r, "layout_bool", v, err)}
	{v, err := mln_plugin.hit_cx_eval_layout_color(cx, 10); tr(r, "layout_color", v, err)}
	{v, err := mln_plugin.hit_cx_eval_layout_vec2(cx, 11); tr(r, "layout_vec2", v, err)}
	{v, err := mln_plugin.hit_cx_eval_layout_rotation_degrees(cx, 12); tr(r, "layout_rotation", v, err)}
	{v, err := mln_plugin.hit_cx_eval_layout_enum(cx, 13); tr(r, "layout_enum", v, err)}
	{v, err := mln_plugin.hit_cx_eval_layout_string(cx, 14); tr(r, "layout_string", v, err); delete(v)}
	tr(r, "ground_height", mln_plugin.hit_cx_ground_height(cx, REPLAY_POINT))
	{
		v, err := mln_plugin.hit_cx_translated_query_geometry(cx, REPLAY_VEC2, .Viewport)
		tr(r, "translated", v, err)
		delete(v, context.allocator)
	}
	{v, err := mln_plugin.hit_cx_plane_geometry(cx, 1.5, REPLAY_VEC2, .Map); tr(r, "plane", v, err)
		delete(v, context.allocator)}
	tr(r, "viewport_point", testkit.maybe(mln_plugin.hit_cx_viewport_point(cx, 1, 2, 3)))
	tr(r, "scale_at", mln_plugin.hit_cx_map_aligned_scale_at(cx, 4, 5))
	tr(r, "scaled_size", mln_plugin.hit_cx_pitch_scaled_size(cx, 6, REPLAY_POINT, 7, .Map, .Viewport))
	tr(r, "shows", mln_plugin.hit_cx_shows(cx, 8, 9, 10))
	switch self.evaluations % 3 {
	case 0:
		return mln_plugin.Hit_Miss{}
	case 1:
		return mln_plugin.Hit_In_Place{}
	}
	return f64(6.5)
}

replay_hit_frame :: proc(self: ^Replay_Instance, cx: ^mln_plugin.Frame_Query_Cx) {
	r := self.r
	context.allocator = replay_allocator(r)
	tr(r, "id", mln_plugin.evaluated_layer_id(mln_plugin.frame_query_cx_evaluated(cx)))
	tr(r, "view", mln_plugin.view_info(mln_plugin.frame_query_cx_view(cx)))
	tr(r, "geometry", mln_plugin.frame_query_cx_geometry(cx))
	tr(r, "has_ground", mln_plugin.frame_query_cx_has_ground(cx))
	tr(r, "ground_height", mln_plugin.frame_query_cx_ground_height(cx, mln_plugin.Draw_Tile_Id(REPLAY_TILE), 1.5, 2.5))
	tr(
		r,
		"ground_visibility",
		mln_plugin.frame_query_cx_ground_visibility(cx, mln_plugin.Draw_Tile_Id(REPLAY_TILE), 3.5, 4.5, 5.5),
	)
	tr_ok(r, "push_json", mln_plugin.frame_query_cx_push_feature_json(cx, "{\"type\":\"Feature\"}"))
	tr_ok(r, "push_point", mln_plugin.frame_query_cx_push_point_feature(cx, REPLAY_PLACE))
}

replay_lend :: proc(self: ^Replay_Instance, params: ^mln_plugin.Lend_Parameters) {
	r := self.r
	context.allocator = replay_allocator(r)
	tr(r, "at", params.at)
	tr(r, "lend_frame", params.frame)
	tr(r, "stage", params.stage)
	after_gpu := params.after_gpu
	if after_gpu == nil {
		tr(r, "after_gpu", Maybe(bool)(nil))
		return
	}
	// The host runs the callbacks after this call: not temp memory.
	pushed := support.task_make(r, proc(r: ^^Replay, end: mln_plugin.Gpu_End) {
			tr(r^, "gpu_end", end)
			tr(r^, "now", testkit.maybe(clock_now_ns()))
		}, r.ctx.allocator)
	tr_ok(r, "push", mln_plugin.after_gpu_ref_push(after_gpu, pushed))
	owned, err := mln_plugin.after_gpu_ref_clone_handle(after_gpu)
	defer mln_plugin.after_gpu_destroy(owned)
	tr_ok(r, "clone", err)
	if err == nil {
		again := support.task_make(
			r,
			proc(r: ^^Replay, end: mln_plugin.Gpu_End) {tr(r^, "gpu_end", end)},
			r.ctx.allocator,
		)
		tr_ok(r, "push", mln_plugin.after_gpu_push(owned, again))
	}
}

Replay_Transform :: struct {
	r: ^Replay,
}

@(rodata)
replay_transform_type := mln_plugin.Feature_Transform_Type(Replay_Transform) {
	name = "org.example.transform",
	plan = proc(self: ^Replay_Transform, style: ^mln_plugin.Style_View, plan: ^mln_plugin.Transform_Plan) {
		r := self.r
		context.allocator = replay_allocator(r)
		tr(r, "root", mln_plugin.style_view_root_member(style, Parsed, "org.example:parsed") != nil)
		tr(r, "root", mln_plugin.style_view_root_member(style, u32, "org.example:parsed") != nil)
		tr(r, "layers", mln_plugin.style_view_layer_count(style))
		for index in 0 ..< 3 {
			tr(r, "id", testkit.maybe(mln_plugin.style_view_layer_id(style, index)))
			tr(r, "type", testkit.maybe(mln_plugin.style_view_layer_type(style, index)))
			tr(r, "source", testkit.maybe(mln_plugin.style_view_layer_source(style, index)))
			tr(r, "source_layer", testkit.maybe(mln_plugin.style_view_layer_source_layer(style, index)))
			tr(r, "visible", mln_plugin.style_view_layer_visible(style, index))
			Zooms :: struct {
				min_zoom, max_zoom: f32,
			}
			zooms: Maybe(Zooms)
			if min_zoom, max_zoom, ok := mln_plugin.style_view_layer_zoom_range(style, index); ok {
				zooms = Zooms{min_zoom, max_zoom}
			}
			tr(r, "zooms", zooms)
		}
		tr_parsed(r, "member", mln_plugin.style_view_layer_member(style, Parsed, 1, "org.example:parsed"))
		tr_parsed(r, "member", mln_plugin.style_view_layer_member(style, Parsed, HUGE, "org.example:parsed"))
		none := mln_plugin.Transform_Aux_None{}
		tr_ok(r, "attach", mln_plugin.transform_plan_attach(plan, "water", none, {1, 2}, .Pass_Through))
		tr_ok(r, "attach", mln_plugin.transform_plan_attach(plan, "water", string("roads"), nil, .Run))
		aux := mln_plugin.Transform_Aux_Source{"osm", "parks"}
		tr_ok(r, "attach", mln_plugin.transform_plan_attach(plan, "water", aux, {3}, .Run))
	},
	transform = proc(
		self: ^Replay_Transform,
		cx: ^mln_plugin.Feature_Transform_Cx,
		out: ^mln_plugin.Feature_Transform_Builder,
	) -> mln_plugin.Error {
		r := self.r
		context.allocator = replay_allocator(r)
		// `tr` of an optional ring.
		tr_ring :: proc(r: ^Replay, label: string, ring: [][2]i16, ok: bool) {
			tr(r, label, Maybe([][2]i16)(ring) if ok else nil)
		}
		tr(r, "tile", mln_plugin.feature_transform_cx_tile_id(cx))
		tr(r, "zoom", mln_plugin.feature_transform_cx_zoom(cx))
		tr(r, "config", mln_plugin.feature_transform_cx_config(cx))
		tr(r, "features", mln_plugin.feature_transform_cx_feature_count(cx))
		for index in ([]int{1, HUGE}) {
			info, err := mln_plugin.feature_transform_cx_load_feature(cx, index)
			tr(r, "feature", info, err)
			mln_plugin.transform_feature_info_destroy(&info)
		}
		tr_ring(r, "ring", mln_plugin.feature_transform_cx_feature_ring(cx, 2))
		tr_ring(r, "ring", mln_plugin.feature_transform_cx_feature_ring(cx, HUGE))
		tr(r, "aux_features", mln_plugin.feature_transform_cx_aux_feature_count(cx))
		for index in ([]int{3, HUGE}) {
			info, err := mln_plugin.feature_transform_cx_load_aux_feature(cx, index)
			tr(r, "aux_feature", info, err)
			mln_plugin.transform_feature_info_destroy(&info)
		}
		tr_ring(r, "aux_ring", mln_plugin.feature_transform_cx_aux_feature_ring(cx, 4))
		tr_ok(r, "drop", mln_plugin.feature_transform_builder_drop_feature(out, 5))
		tr_ok(r, "drop", mln_plugin.feature_transform_builder_drop_feature(out, HUGE))
		ring := [][2]i16{REPLAY_POINT, {1, 2}}
		rings := [][][2]i16{ring, nil, ring[1:]}
		for type in mln_plugin.Feature_Type {
			tr_ok(r, "replace", mln_plugin.feature_transform_builder_replace_geometry(out, 6, type, rings))
		}
		tr_ok(r, "replace", mln_plugin.feature_transform_builder_replace_geometry(out, HUGE, .Point, nil))
		return nil
	},
}

Replay_Expression :: struct {
	r:     ^Replay,
	index: int,
}

@(rodata)
replay_expression_type := mln_plugin.Expression_Plugin_Type(Replay_Expression) {
	name = "org.example:expression",
	overloads = proc(self: ^Replay_Expression, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
		context.allocator = allocator
		overloads := make([dynamic]mln_plugin.Expr_Overload_Desc)
		number := mln_plugin.Expr_Type_Number{}
		if self.index != 0 {
			types := make([dynamic]mln_plugin.Expr_Type)
			append(&types, number, mln_plugin.expr_type_array_n(number, 0 if self.index == 1 else HUGE))
			append(&overloads, mln_plugin.Expr_Overload_Desc{params = types, result = mln_plugin.Expr_Type_Null{}})
			return overloads[:]
		}
		types := make([dynamic]mln_plugin.Expr_Type)
		append(
			&types,
			mln_plugin.Expr_Type_Null{},
			mln_plugin.Expr_Type_Boolean{},
			number,
			mln_plugin.Expr_Type_String{},
			mln_plugin.Expr_Type_Color{},
			mln_plugin.Expr_Type_Object{},
			mln_plugin.Expr_Type_Value{},
			mln_plugin.expr_type_array(mln_plugin.expr_type_array_n(mln_plugin.Expr_Type_String{}, 3)),
		)
		all := mln_plugin.Expr_Overload_Desc {
			params = types,
			result = mln_plugin.Expr_Type_Value{},
		}
		varargs := mln_plugin.Expr_Overload_Desc {
			params = mln_plugin.Expr_Params_Varargs(number),
			result = mln_plugin.Expr_Type_Color{},
		}
		all.capabilities = mln_plugin.EXPR_CAPABILITIES_ALL
		varargs.capabilities = {.Host, .Feature}
		append(
			&overloads,
			all,
			varargs,
			mln_plugin.Expr_Overload_Desc {
				params = make([dynamic]mln_plugin.Expr_Type),
				result = mln_plugin.Expr_Type_Null{},
			},
		)
		return overloads[:]
	},
	evaluate = proc(
		self: ^Replay_Expression,
		overload_index: int,
		args: []mln_plugin.Expr_Arg,
		cx: ^mln_plugin.Expr_Eval_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: mln_plugin.Expr_Value,
		err: Maybe(string),
	) {
		r := self.r
		tr(r, "args", args)
		tr(r, "camera", Maybe(mln_plugin.Expr_Camera)(cx.camera^) if cx.camera != nil else nil)
		tr(r, "tile", cx.tile)
		switch overload_index {
		case 0:
			value = mln_plugin.Expr_Value_Null{}
		case 1:
			value = true
		case 2:
			value = f64(-2.5)
		case 3:
			value = mln_plugin.expr_value_from_string("text-é", allocator)
		case 4:
			value = REPLAY_COLOR
		case 5:
			value = mln_plugin.Expr_Value_Json(strings.clone("[1]", allocator))
		case:
			err = "no overload-é"
		}
		return value, err
	},
}

Replay_Projection :: struct {
	r:     ^Replay,
	wraps: bool,
}

@(rodata)
replay_projection_type := mln_plugin.Projection_Plugin_Type(Replay_Projection) {
	desc = proc(self: ^Replay_Projection) -> mln_plugin.Projection_Desc {
		desc := mln_plugin.Projection_Desc {
			name            = "test:projection",
			tile_matrix_set = {{-1.5, 2.5}, 3.5},
			valid_bounds    = {{-4.5, -5.5}, {6.5, 7.5}},
			latitude_range  = {-85.5, 86.5},
			meters_per_unit = 0.3048,
			wraps           = self.wraps,
			distance_metric = mln_plugin.Distance_Metric_Planar{},
		}
		if self.wraps {
			desc.distance_metric = mln_plugin.Distance_Metric_Spherical{1737.5}
		}
		return desc
	},
	forward_batch = proc(self: ^Replay_Projection, coords: []mln_plugin.Lat_Lng, out: []mln_plugin.Crs_Point) {
		tr(self.r, "coords", coords)
		finite := 0
		for point in out {
			finite += int(mln_plugin.crs_point_is_finite(point))
		}
		tr(self.r, "out", finite)
		for coord, i in coords {
			if i > 0 {
				out[i] = {coord.longitude + 1, coord.latitude + 2}
			}
		}
	},
	inverse_batch = proc(self: ^Replay_Projection, points: []mln_plugin.Crs_Point, out: []mln_plugin.Lat_Lng) {
		tr(self.r, "points", points)
		finite := 0
		for coord in out {
			finite += int(mln_plugin.lat_lng_is_finite(coord))
		}
		tr(self.r, "out", finite)
		for point, i in points {
			if i > 0 {
				out[i] = {point.y + 3, point.x + 4}
			}
		}
	},
	forward = proc(
		self: ^Replay_Projection,
		coord: mln_plugin.Lat_Lng,
	) -> (
		point: mln_plugin.Crs_Point,
		ok: bool,
	) {return {}, false},
	inverse = proc(
		self: ^Replay_Projection,
		point: mln_plugin.Crs_Point,
	) -> (
		coord: mln_plugin.Lat_Lng,
		ok: bool,
	) {return {}, false},
}

// The plugin library's entry point, which takes this package's registrar.
replay_entry :: proc(registrar: ^Plugin_Registrar, r: ^Replay) -> mln_plugin.Error {
	context.allocator = replay_allocator(r)
	tr(r, "config", registrar.config)
	{now, err := plugin_registrar_clock_now_ns(registrar); tr(r, "now", now, err)}
	plugin_registrar_register_member(registrar, Replay_Member{r, .Layer}, &replay_member_type) or_return
	for i in 0 ..< 7 {
		plugin_registrar_register_layer(registrar, replay_layer_make(r, i), &replay_layer_type) or_return
	}
	plugin_registrar_register_feature_transform(registrar, Replay_Transform{r}, &replay_transform_type) or_return
	plugin_registrar_register_expression(registrar, Replay_Expression{r, 0}, &replay_expression_type) or_return
	for i in 1 ..< 3 {
		err := plugin_registrar_register_expression(registrar, Replay_Expression{r, i}, &replay_expression_type)
		tr_ok(r, "expression", err)
	}
	plugin_registrar_register_projection(registrar, Replay_Projection{r, true}, &replay_projection_type) or_return
	plugin_registrar_register_projection(registrar, Replay_Projection{r, false}, &replay_projection_type) or_return
	return plugin_registrar_register_member(registrar, Replay_Member{r, .Root}, &replay_member_type)
}

replay_transcript :: proc(t: ^testing.T, text: string, temp: bool) {
	r := Replay {
		t         = t,
		ctx       = context,
		lines     = strings.split(strings.trim_right(text, "\n"), "\n"),
		temp      = temp,
		handles   = make([dynamic]u64),
		callbacks = make([dynamic]mln_plugin_abi.Registration_Callbacks),
	}
	defer delete(r.lines)
	defer delete(r.handles)
	defer delete(r.callbacks)
	host := mln_plugin_abi.Plugin_Host {
		size        = size_of(mln_plugin_abi.Plugin_Host),
		abi_version = mln_plugin_abi.ABI_VERSION,
		context_    = &r,
		call        = replay_host_call,
	}
	config := string("{\"a\":1}")
	diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
	status := run_native_entry(&host, nil, view_of(transmute([]u8)config), &diagnostic, replay_entry, &r)
	testing.expect_value(t, status, mln_plugin_abi.Status.Ok)
	for !r.failed && r.at < len(r.lines) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		line := r.lines[r.at]
		switch line[0] {
		case '#':
			r.at += 1
		case '@':
			replay_invoke(&r)
		case 'x':
			r.at += 1
			index, _ := strconv.parse_int(line[2:])
			r.callbacks[index].release_user_data(r.callbacks[index].user_data)
		case:
			replay_fail(&r, "a guest call that returned")
		}
	}
}

@(test)
port__layer__a_plugin_calls_the_host_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	text, err := os.read_entire_file(testkit.package_file("testdata/layer-01/replay.txt"), context.allocator)
	defer delete(text)
	if !testing.expect(t, err == nil) do return
	replay_transcript(t, string(text), temp = false)
}

// A plugin may set `context.allocator` to temp memory, which a host's call frees
// before it returns.
@(test)
port__layer__a_plugin_that_allocates_in_temp_memory_calls_the_host_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	text, err := os.read_entire_file(testkit.package_file("testdata/layer-01/replay.txt"), context.allocator)
	defer delete(text)
	if !testing.expect(t, err == nil) do return
	replay_transcript(t, string(text), temp = true)
}

// Darwin's `malloc_statistics_t`: the C heap, which `support.heap_allocator()`
// and `support.process_allocator()` allocate from and core:testing's leak check
// doesn't see.
Malloc_Statistics :: struct {
	blocks_in_use:   u32,
	size_in_use:     uint,
	max_size_in_use: uint,
	size_allocated:  uint,
}

when ODIN_OS == .Darwin {
	foreign import libsystem "system:System"

	@(default_calling_convention = "c")
	foreign libsystem {
		// A nil `zone` sums every zone.
		malloc_zone_statistics :: proc(zone: rawptr, stats: ^Malloc_Statistics) ---
	}
}

// The transcript again, in every mode of the host: what a guest's callback
// allocates from the process allocator and what a reply is read into are freed.
// The test counts the blocks of a process of its own, as other tests allocate
// too.
@(test)
port__layer__a_plugin_leaks_no_block_of_the_heap :: proc(t: ^testing.T) {
	testkit.begin(t)
	when ODIN_OS == .Darwin {
		if !testkit.in_child_run() {
			run, ok := testkit.child_run(t, {#procedure})
			if !ok do return
			testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
			return
		}
		text, err := os.read_entire_file(testkit.package_file("testdata/layer-01/replay.txt"), context.allocator)
		defer delete(text)
		if !testing.expect(t, err == nil) do return
		round :: proc(t: ^testing.T, text: string) {
			replay_transcript(t, text, temp = false)
			support.run_thread_destructors()
		}
		ROUNDS :: 32
		round(t, string(text))
		before, after: Malloc_Statistics
		malloc_zone_statistics(nil, &before)
		for _ in 0 ..< ROUNDS {
			round(t, string(text))
		}
		malloc_zone_statistics(nil, &after)
		// A leak is at least one block a round.
		growth := int(after.blocks_in_use) - int(before.blocks_in_use)
		testing.expectf(t, growth < ROUNDS / 2, "%d blocks leaked in %d rounds", growth, ROUNDS)
	}
}

// A status keeps its code from the host to the plugin and back, the ones the SDK
// has no name for too.
@(test)
port__convert__a_status_round_trips :: proc(t: ^testing.T) {
	testkit.begin(t)
	for code in i32(-12) ..= 12 {
		testing.expect_value(t, i32(mln_plugin_abi.Status(mln_plugin.Status(mln_plugin_abi.Status(code)))), code)
	}
}

@(test)
port__layer__handles__every_foreign_handle_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_foreign :: proc(t: ^testing.T, handle: u64, err: mln_plugin.Error, what: string, loc := #caller_location) {
		testing.expect_value(t, handle, 0, loc)
		if testing.expect(t, err != nil, loc = loc) {
			testing.expect_value(t, err.message, fmt.tprintf("%s created by the Plugin ABI host", what), loc)
			invalid := err.status == .Invalid_Argument
			testing.expect(t, invalid, loc = loc)
		}
	}
	// Of an implementation of the test's own, whose slots nothing calls.
	{
		other: mln_plugin.Program
		handle, err := downcast_program(&other)
		expect_foreign(t, handle, err, "program was not")
	}
	{
		other: mln_plugin.Index_Buffer
		handle, err := downcast_index_buffer(&{&other})
		expect_foreign(t, handle, err, "index buffer was not")
	}
	{
		other: mln_plugin.Texture
		handle, err := downcast_texture(&other)
		expect_foreign(t, handle, err, "texture was not")
	}
	{
		other: mln_plugin.Target
		handle, err := downcast_target(&{&other})
		expect_foreign(t, handle, err, "target was not")
	}
	{
		other: mln_plugin.Paint_Attributes
		handle, err := downcast_paint_attributes(&{&other})
		expect_foreign(t, handle, err, "paint attributes were not")
	}
	{
		other: mln_plugin.Mesh
		handle, err := downcast_mesh(&{&other})
		expect_foreign(t, handle, err, "mesh was not")
	}
	{
		other: mln_plugin.Ground_Heights
		handle, err := downcast_ground_heights(&{&other})
		expect_foreign(t, handle, err, "ground heights were not")
	}
}

@(test)
port__extension__a_reference_without_a_registration_names_no_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	handle := insert_member_value(0, support.erased_make(u32(1)))
	defer remove_member_value(handle)
	testing.expect(t, lookup_member_value({registration_id = 0, value_handle = handle}) == nil)
	testing.expect(t, lookup_member_value({registration_id = 7, value_handle = 0}) == nil)
}

// An expression of another host has no handle to ask this one with.
@(test)
port__layer__context__a_foreign_expression_evaluates_to_its_fallback :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	cx := abi_evaluate_cx_make(client, 1, 2, nil)
	defer abi_evaluate_cx_destroy(&cx)
	backend := &cx.evaluate_cx_backend
	other: mln_plugin.Compiled_Expr_Handle
	number := mln_plugin.compiled_expr_from_handle(f32, &other)
	testing.expect_value(t, backend->eval_expr_f32(&number, 1.5), 1.5)
	color := mln_plugin.compiled_expr_from_handle(mln_plugin.Color, &other)
	testing.expect_value(t, backend->eval_expr_color(&color, REPLAY_COLOR), REPLAY_COLOR)
	vec2 := mln_plugin.compiled_expr_from_handle([2]f32, &other)
	testing.expect_value(t, backend->eval_expr_vec2(&vec2, REPLAY_VEC2), REPLAY_VEC2)
	expect_calls(t, &host, {})
}
