#+test
#+private file
package mln_ffi_plugin_c

import "base:runtime"
import "core:math"
import "core:testing"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
tests__clock_now_ns_is_none_outside_a_plugin_callback :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, testkit.maybe(clock_now_ns()), nil)
}

// When registrations, after-GPU callbacks and handles release what they hold,
// over a host of the test's own.

// One call the guest made to a `Fake_Host`.
Fake_Call :: struct {
	opcode: u32,
	handle: u64,
}

// A plugin host that answers every call alike. It must not move while a client
// of it lives.
Fake_Host :: struct {
	ctx:        runtime.Context, // the test's
	status:     mln_plugin_abi.Status,
	diagnostic: string, // what a failing call reports
	reply:      []u8, // what a succeeding call replies; nil: no reply
	calls:      [dynamic]Fake_Call, // Owned.
	// The callbacks the last registration or after-GPU push passed.
	callbacks:  mln_plugin_abi.Registration_Callbacks,
}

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
	append(&host.calls, Fake_Call{opcode, handle})
	if host.status != .Ok {
		n := copy(out_diagnostic.message[:len(out_diagnostic.message) - 1], host.diagnostic)
		out_diagnostic.message[n] = 0
		return host.status
	}
	if payload.size == size_of(host.callbacks) {
		runtime.mem_copy(&host.callbacks, payload.data, size_of(host.callbacks))
	}
	if host.reply != nil && out_reply != nil {
		return out_reply.write(out_reply.context_, view_of(host.reply), {})
	}
	return .Ok
}

view_of :: proc(bytes_: []u8) -> mln_plugin_abi.Buffer_View {
	return {data = raw_data(bytes_), size = uint(len(bytes_))}
}

// A guest registration that echoes the request, or fails `.Member_Parse`.
Echo_Reg :: struct {
	using arc:          support.Arc,
	guest_registration: Guest_Registration,
	state:              ^Echo_State,
}

Echo_State :: struct {
	client:   Host_Client,
	// Whether every invocation saw its registration's host as the active one.
	active:   bool,
	released: int,
}

@(rodata)
echo_reg_vtable := Guest_Registration_VTable {
	invoke = echo_reg_invoke,
}

echo_reg_create :: proc(state: ^Echo_State) -> ^Guest_Registration {
	reg := support.arc_create(Echo_Reg{state = state}, proc(self: ^Echo_Reg) {self.state.released += 1})
	reg.guest_registration = {
		owner  = &reg.arc,
		vtable = &echo_reg_vtable,
	}
	return &reg.guest_registration
}

echo_reg_invoke :: proc(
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
	state := container_of(self, Echo_Reg, "guest_registration").state
	current, ok := active_host.?
	state.active &&= ok && current == state.client && host == state.client
	if op == .Member_Parse {
		return {}, mln_plugin.error_unsupported("aé")
	}
	return guest_reply_from_slice(request), nil
}

// Counts what became of an after-GPU callback.
Callback_Counts :: struct {
	completed: int,
	lost:      int,
	released:  int,
}

counted_callback :: proc(counts: ^Callback_Counts) -> After_Gpu_Callback {
	return support.task_make(counts, proc(counts: ^^Callback_Counts, end: mln_plugin.Gpu_End) {
		switch end {
		case .Completed:
			counts^.completed += 1
		case .Context_Lost:
			counts^.lost += 1
		}
	}, proc(counts: ^^Callback_Counts) {counts^.released += 1})
}

@(test)
port__transport__a_registration_releases_its_handler_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)

	// The host refuses the registration: the guest still owns the handler.
	refused := Echo_State {
		client = client,
		active = true,
	}
	host.status = .Invalid_State
	host.diagnostic = "the builder is built"
	_, err := host_client_register(client, .Register_Expression, nil, echo_reg_create(&refused))
	if testing.expect(t, err != nil) {
		invalid_state := err.status == .Invalid_State
		testing.expect(t, invalid_state)
		testing.expect_value(t, err.message, "the builder is built")
	}
	testing.expect_value(t, refused.released, 1)

	// The host takes it: it releases the handler with the registration.
	taken := Echo_State {
		client = client,
		active = true,
	}
	host.status = .Ok
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	id, taken_err := host_client_register(client, .Register_Expression, nil, echo_reg_create(&taken))
	testing.expect(t, taken_err == nil)
	testing.expect_value(t, id, 7)
	testing.expect_value(t, taken.released, 0)

	Collected :: struct {
		ctx:   runtime.Context,
		count: int,
		bytes: [dynamic]u8,
	}
	collected := Collected {
		ctx   = context,
		bytes = make([dynamic]u8),
	}
	defer delete(collected.bytes)
	writer := mln_plugin_abi.Reply_Writer {
		context_ = &collected,
		write = proc "c" (
			context_: rawptr,
			reply: mln_plugin_abi.Buffer_View,
			payload: mln_plugin_abi.Buffer_View,
		) -> mln_plugin_abi.Status {
			collected := (^Collected)(context_)
			context = collected.ctx
			collected.count += 1
			append(&collected.bytes, ..([^]u8)(reply.data)[:reply.size])
			return .Ok
		},
	}
	request := [3]u8{1, 2, 3}
	callbacks := host.callbacks
	status := callbacks.invoke(
		callbacks.user_data,
		u32(mln_plugin_abi.Guest_Op.Expr_Eval),
		0,
		view_of(request[:]),
		{},
		&writer,
		nil,
	)
	testing.expect_value(t, status, mln_plugin_abi.Status.Ok)
	testing.expect_value(t, collected.count, 1)
	testing.expect_value(t, string(collected.bytes[:]), string(request[:]))
	testing.expect(t, taken.active)
	testing.expect_value(t, active_host, nil)
	testing.expect_value(t, taken.released, 0)

	// An op that this version does not know is no error of the plugin's.
	diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
	status = callbacks.invoke(callbacks.user_data, 0xffff, 0, {}, {}, &writer, &diagnostic)
	testing.expect_value(t, status, mln_plugin_abi.Status.Unsupported)
	testing.expect_value(t, diagnostic_text(&diagnostic), "")
	testing.expect_value(t, collected.count, 1)

	callbacks.release_user_data(callbacks.user_data)
	testing.expect_value(t, taken.released, 1)
}

@(test)
port__transport__a_diagnostic_is_cut_at_a_character_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	state := Echo_State {
		client = client,
		active = true,
	}
	_, err := host_client_register(client, .Register_Member, nil, echo_reg_create(&state))
	testing.expect(t, err == nil)

	// Room for two bytes and the NUL: the second would split the "é".
	diagnostic := mln_plugin_abi.Diagnostic {
		size = u32(offset_of(mln_plugin_abi.Diagnostic, message)) + 3,
	}
	diagnostic.message[1] = 0xff
	diagnostic.message[2] = 0xff
	callbacks := host.callbacks
	status := callbacks.invoke(
		callbacks.user_data,
		u32(mln_plugin_abi.Guest_Op.Member_Parse),
		0,
		{},
		{},
		nil,
		&diagnostic,
	)
	testing.expect_value(t, status, mln_plugin_abi.Status.Unsupported)
	testing.expect_value(t, diagnostic.message[0], 'a')
	testing.expect_value(t, diagnostic.message[1], 0)
	testing.expect_value(t, diagnostic.message[2], 0xff)

	// Room for no message at all.
	diagnostic.size -= 3
	diagnostic.message[0] = 'x'
	status = callbacks.invoke(
		callbacks.user_data,
		u32(mln_plugin_abi.Guest_Op.Member_Parse),
		0,
		{},
		{},
		nil,
		&diagnostic,
	)
	testing.expect_value(t, status, mln_plugin_abi.Status.Unsupported)
	testing.expect_value(t, diagnostic.message[0], 'x')

	callbacks.release_user_data(callbacks.user_data)
	testing.expect_value(t, state.released, 1)
}

@(test)
port__transport__an_after_gpu_callback_runs_or_is_discarded_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	gpu_end := u32(mln_plugin_abi.Guest_Op.Gpu_End)

	// The host runs it, then releases it.
	run: Callback_Counts
	testing.expect(t, host_client_push_after_gpu(client, 3, counted_callback(&run)) == nil)
	testing.expect_value(t, host.calls[0], Fake_Call{u32(mln_plugin_abi.Host_Op.After_Gpu_Push), 3})
	testing.expect_value(t, run, Callback_Counts{})
	callbacks := host.callbacks
	completed := [4]u8{1, 0, 0, 0}
	for _ in 0 ..< 2 {
		status := callbacks.invoke(callbacks.user_data, gpu_end, 0, view_of(completed[:]), {}, nil, nil)
		testing.expect_value(t, status, mln_plugin_abi.Status.Ok)
		testing.expect_value(t, run, Callback_Counts{completed = 1, released = 1})
	}
	callbacks.release_user_data(callbacks.user_data)
	testing.expect_value(t, run, Callback_Counts{completed = 1, released = 1})

	// The host releases it without running it.
	dropped: Callback_Counts
	testing.expect(t, host_client_push_after_gpu(client, 3, counted_callback(&dropped)) == nil)
	testing.expect_value(t, dropped, Callback_Counts{})
	host.callbacks.release_user_data(host.callbacks.user_data)
	testing.expect_value(t, dropped, Callback_Counts{released = 1})

	// The host refuses it: the guest still owns it.
	refused: Callback_Counts
	host.status = .Invalid_Argument
	testing.expect(t, host_client_push_after_gpu(client, 3, counted_callback(&refused)) != nil)
	testing.expect_value(t, refused, Callback_Counts{released = 1})
}

@(test)
port__program__dropping_a_program_releases_its_handle_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	reply := [8]u8{5, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	desc := mln_plugin.Program_Desc {
		name = "test",
	}
	program, err := create_program(client, &desc)
	testing.expect(t, err == nil)
	abi_program, ok := as_abi_program(program)
	if testing.expect(t, ok) {
		testing.expect_value(t, abi_program.handle, 5)
	}

	host.reply = nil
	mln_plugin.program_destroy(program)
	host_client_release_handle(client, .Program_Release, 0)
	if testing.expect_value(t, len(host.calls), 2) {
		testing.expect_value(t, host.calls[0], Fake_Call{u32(mln_plugin_abi.Host_Op.Program_Create), 0})
		testing.expect_value(t, host.calls[1], Fake_Call{u32(mln_plugin_abi.Host_Op.Program_Release), 5})
	}
}

// A plugin that counts its drops.
Counted_Plugin :: struct {
	dropped: ^int,
}

counted_plugin_destroy :: proc(plugin: ^Counted_Plugin) {
	plugin.dropped^ += 1
}

@(test)
port__expression__a_registration_drops_its_plugin_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	table := mln_plugin.Expression_Plugin_Type(Counted_Plugin) {
		name = "test.counted",
		overloads = proc(
			plugin: ^Counted_Plugin,
			allocator: runtime.Allocator,
		) -> []mln_plugin.Expr_Overload_Desc {return nil},
		evaluate = proc(
			plugin: ^Counted_Plugin,
			overload_index: int,
			args: []mln_plugin.Expr_Arg,
			cx: ^mln_plugin.Expr_Eval_Cx,
			allocator: runtime.Allocator,
		) -> (
			value: mln_plugin.Expr_Value,
			err: Maybe(string),
		) {return mln_plugin.Expr_Value_Null{}, nil},
		destroy = counted_plugin_destroy,
	}

	refused: int
	host.status = .Already_Exists
	testing.expect(t, plugin_registrar_register_expression(&registrar, Counted_Plugin{&refused}, &table) != nil)
	testing.expect_value(t, refused, 1)

	taken: int
	host.status = .Ok
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	testing.expect(t, plugin_registrar_register_expression(&registrar, Counted_Plugin{&taken}, &table) == nil)
	testing.expect_value(t, taken, 0)
	host.callbacks.release_user_data(host.callbacks.user_data)
	testing.expect_value(t, taken, 1)
}

@(test)
port__projection__a_registration_drops_its_plugin_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	table := mln_plugin.Projection_Plugin_Type(Counted_Plugin) {
		desc = proc(plugin: ^Counted_Plugin) -> mln_plugin.Projection_Desc {return {name = "test:counted"}},
		forward = proc(
			plugin: ^Counted_Plugin,
			coord: mln_plugin.Lat_Lng,
		) -> (
			point: mln_plugin.Crs_Point,
			ok: bool,
		) {return {}, false},
		inverse = proc(
			plugin: ^Counted_Plugin,
			point: mln_plugin.Crs_Point,
		) -> (
			coord: mln_plugin.Lat_Lng,
			ok: bool,
		) {return {}, false},
		destroy = counted_plugin_destroy,
	}

	refused: int
	host.status = .Already_Exists
	testing.expect(t, plugin_registrar_register_projection(&registrar, Counted_Plugin{&refused}, &table) != nil)
	testing.expect_value(t, refused, 1)

	taken: int
	host.status = .Ok
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	testing.expect(t, plugin_registrar_register_projection(&registrar, Counted_Plugin{&taken}, &table) == nil)
	testing.expect_value(t, taken, 0)
	host.callbacks.release_user_data(host.callbacks.user_data)
	testing.expect_value(t, taken, 1)
}

// What the adapters and the entry point answer the host with.

// What the guest answered one call with.
Guest_Answer :: struct {
	ctx:        runtime.Context, // the test's
	status:     mln_plugin_abi.Status,
	replies:    int,
	reply:      [dynamic]u8, // Owned.
	payload:    [dynamic]u8, // Owned.
	diagnostic: mln_plugin_abi.Diagnostic,
}

guest_answer_destroy :: proc(answer: ^Guest_Answer) {
	delete(answer.reply)
	delete(answer.payload)
}

guest_answer_write :: proc "c" (
	context_: rawptr,
	reply: mln_plugin_abi.Buffer_View,
	payload: mln_plugin_abi.Buffer_View,
) -> mln_plugin_abi.Status {
	answer := (^Guest_Answer)(context_)
	context = answer.ctx
	answer.replies += 1
	append(&answer.reply, ..([^]u8)(reply.data)[:reply.size])
	append(&answer.payload, ..([^]u8)(payload.data)[:payload.size])
	return .Ok
}

// Calls the registration `callbacks` as a host does. Free the answer with
// `guest_answer_destroy`.
invoke_guest :: proc(
	callbacks: ^mln_plugin_abi.Registration_Callbacks,
	op: mln_plugin_abi.Guest_Op,
	request: []u8,
	payload: []u8,
) -> Guest_Answer {
	answer := Guest_Answer {
		ctx        = context,
		reply      = make([dynamic]u8),
		payload    = make([dynamic]u8),
		diagnostic = mln_plugin_abi.DIAGNOSTIC_EMPTY,
	}
	writer := mln_plugin_abi.Reply_Writer {
		context_ = &answer,
		write    = guest_answer_write,
	}
	answer.status = callbacks.invoke(
		callbacks.user_data,
		u32(op),
		0,
		view_of(request),
		view_of(payload),
		&writer,
		&answer.diagnostic,
	)
	return answer
}

diagnostic_text :: proc(diagnostic: ^mln_plugin_abi.Diagnostic) -> string {
	return string(cstring(&diagnostic.message[0]))
}

// An expression plugin whose overload 0 sums its numbers, whose overload 1
// returns its string argument, and which fails otherwise.
@(rodata)
summing_type := mln_plugin.Expression_Plugin_Type(struct {}) {
	name = "test.sum",
	overloads = proc(plugin: ^struct{}, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
		overloads := make([dynamic]mln_plugin.Expr_Overload_Desc, allocator)
		append(
			&overloads,
			mln_plugin.Expr_Overload_Desc {
				params = mln_plugin.Expr_Params_Varargs(mln_plugin.Expr_Type_Number{}),
				result = mln_plugin.Expr_Type_Number{},
			},
		)
		return overloads[:]
	},
	evaluate = proc(
		plugin: ^struct{},
		overload_index: int,
		args: []mln_plugin.Expr_Arg,
		cx: ^mln_plugin.Expr_Eval_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: mln_plugin.Expr_Value,
		err: Maybe(string),
	) {
		switch overload_index {
		case 0:
			sum: f64
			for arg in args {
				sum += arg.(f64) or_else math.nan_f64()
			}
			if cx.camera != nil {
				sum += cx.camera.zoom
			}
			if tile, ok := cx.tile.?; ok {
				sum += f64(tile.x)
			}
			return sum, nil
		case 1:
			text := args[0].(mln_plugin.Expr_Arg_String) or_else ""
			return mln_plugin.expr_value_from_string(string(text), allocator), nil
		}
		return {}, "no such overload"
	},
}

// The reply to an evaluation of `overload_index` over `args`. Its strings are
// in temp memory.
evaluate_over_the_wire :: proc(
	t: ^testing.T,
	callbacks: ^mln_plugin_abi.Registration_Callbacks,
	overload_index: u32,
	args: []mln_plugin_abi.Wire_Expr_Arg,
	camera: Maybe(mln_plugin_abi.Wire_Expr_Camera) = nil,
	tile: Maybe(mln_plugin_abi.Wire_Canonical_Tile_Id) = nil,
) -> mln_plugin_abi.Expr_Eval_Reply {
	req := mln_plugin_abi.Expr_Eval_Req {
		overload_index = overload_index,
		args           = make([dynamic]mln_plugin_abi.Wire_Expr_Arg),
		camera         = camera,
		tile           = tile,
	}
	defer delete(req.args)
	append(&req.args, ..args)
	request, err := mln_plugin_abi.encode_wire(&req)
	defer delete(request)
	testing.expect(t, err == nil)
	answer := invoke_guest(callbacks, .Expr_Eval, request[:], nil)
	defer guest_answer_destroy(&answer)
	testing.expect_value(t, answer.status, mln_plugin_abi.Status.Ok)
	testing.expect_value(t, answer.replies, 1)
	testing.expect_value(t, len(answer.payload), 0)
	reply, reply_err := mln_plugin_abi.decode_wire(
		mln_plugin_abi.Expr_Eval_Reply,
		answer.reply[:],
		context.temp_allocator,
	)
	testing.expect(t, reply_err == nil)
	return reply
}

@(test)
port__expression__a_registration_evaluates_for_the_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	testing.expect(t, plugin_registrar_register_expression(&registrar, {}, &summing_type) == nil)
	callbacks := host.callbacks
	defer callbacks.release_user_data(callbacks.user_data)

	number :: proc(value: f64) -> mln_plugin_abi.Expr_Eval_Reply {
		return mln_plugin_abi.Expr_Eval_Reply_Ok(value)
	}
	testing.expect_value(t, evaluate_over_the_wire(t, &callbacks, 0, nil), number(0))
	testing.expect_value(t, evaluate_over_the_wire(t, &callbacks, 0, {f64(1), f64(2)}), number(3))
	// More arguments than fit on the stack.
	many: [9]mln_plugin_abi.Wire_Expr_Arg = f64(2)
	testing.expect_value(t, evaluate_over_the_wire(t, &callbacks, 0, many[:]), number(18))
	testing.expect_value(
		t,
		evaluate_over_the_wire(
			t,
			&callbacks,
			0,
			{f64(1)},
			mln_plugin_abi.Wire_Expr_Camera{zoom = 10},
			mln_plugin_abi.Wire_Canonical_Tile_Id{z = 9, x = 100, y = 5},
		),
		number(111),
	)
	testing.expect_value(
		t,
		evaluate_over_the_wire(t, &callbacks, 1, {mln_plugin_abi.Wire_Expr_Arg_String("héllo")}),
		mln_plugin_abi.Expr_Eval_Reply(
			mln_plugin_abi.Expr_Eval_Reply_Ok(mln_plugin_abi.Wire_Expr_Value_String("héllo")),
		),
	)
	testing.expect_value(
		t,
		evaluate_over_the_wire(t, &callbacks, 2, nil),
		mln_plugin_abi.Expr_Eval_Reply("no such overload"),
	)

	{
		answer := invoke_guest(&callbacks, .Expr_Eval, {0xff}, nil)
		defer guest_answer_destroy(&answer)
		testing.expect_value(t, answer.status, mln_plugin_abi.Status.Native_Error)
		testing.expect_value(t, answer.replies, 0)
		testing.expect_value(t, diagnostic_text(&answer.diagnostic), "wire decode failed: unexpected end of input")
	}
	{
		answer := invoke_guest(&callbacks, .Projection_Forward, nil, nil)
		defer guest_answer_destroy(&answer)
		testing.expect_value(t, answer.status, mln_plugin_abi.Status.Unsupported)
		testing.expect_value(t, diagnostic_text(&answer.diagnostic), "unsupported guest opcode for ExpressionPlugin")
	}
}

// Doubles both coordinates, swapped, and has no answer for a latitude or an x
// of 0.
swapping_forward :: proc(plugin: ^struct{}, coord: mln_plugin.Lat_Lng) -> (point: mln_plugin.Crs_Point, ok: bool) {
	if coord.latitude == 0 {
		return {}, false
	}
	return {coord.longitude * 2, coord.latitude * 2}, true
}

swapping_inverse :: proc(plugin: ^struct{}, point: mln_plugin.Crs_Point) -> (coord: mln_plugin.Lat_Lng, ok: bool) {
	if point.x == 0 {
		return {}, false
	}
	return {point.y / 2, point.x / 2}, true
}

@(test)
port__projection__a_registration_converts_batches_for_the_host :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	table := mln_plugin.Projection_Plugin_Type(struct {}) {
		desc = proc(plugin: ^struct{}) -> mln_plugin.Projection_Desc {return {name = "test:swapping"}},
		forward = swapping_forward,
		inverse = swapping_inverse,
	}
	testing.expect(t, plugin_registrar_register_projection(&registrar, {}, &table) == nil)
	callbacks := host.callbacks
	defer callbacks.release_user_data(callbacks.user_data)

	Batch :: struct {
		op:        mln_plugin_abi.Guest_Op,
		from, to_: [2]f64,
	}
	for batch in ([]Batch{{.Projection_Forward, {1, 2}, {4, 2}}, {.Projection_Inverse, {4, 2}, {1, 2}}}) {
		payload := mln_plugin_abi.encode_f64_pairs({batch.from, {0, 1}, batch.from})
		defer delete(payload)
		// Twice: the second batch reuses the thread's buffers.
		for _ in 0 ..< 2 {
			answer := invoke_guest(&callbacks, batch.op, nil, payload[:])
			defer guest_answer_destroy(&answer)
			testing.expect_value(t, answer.status, mln_plugin_abi.Status.Ok)
			testing.expect_value(t, len(answer.reply), 0)
			pairs, err := mln_plugin_abi.decode_f64_pairs(answer.payload[:])
			defer delete(pairs)
			testing.expect(t, err == nil)
			if testing.expect_value(t, len(pairs), 3) {
				testing.expect_value(t, pairs[0], batch.to_)
				testing.expect(t, math.is_nan(pairs[1][0]) && math.is_nan(pairs[1][1]))
				testing.expect_value(t, pairs[2], batch.to_)
			}
		}
		empty := invoke_guest(&callbacks, batch.op, nil, nil)
		defer guest_answer_destroy(&empty)
		testing.expect_value(t, empty.status, mln_plugin_abi.Status.Ok)
		testing.expect_value(t, empty.replies, 1)
		testing.expect_value(t, len(empty.payload), 0)
	}

	{
		answer := invoke_guest(&callbacks, .Projection_Forward, nil, {1, 2, 3})
		defer guest_answer_destroy(&answer)
		testing.expect_value(t, answer.status, mln_plugin_abi.Status.Native_Error)
		testing.expect_value(
			t,
			diagnostic_text(&answer.diagnostic),
			"invalid payload length 3: not a multiple of stride 16",
		)
	}
	{
		answer := invoke_guest(&callbacks, .Expr_Eval, nil, nil)
		defer guest_answer_destroy(&answer)
		testing.expect_value(t, answer.status, mln_plugin_abi.Status.Unsupported)
		testing.expect_value(t, diagnostic_text(&answer.diagnostic), "unsupported guest opcode for ProjectionPlugin")
	}
}

// A projection that notes the buffer of each batch, and calls the host's way into
// itself with `nested` points once.
Buffer_Probe :: struct {
	callbacks: mln_plugin_abi.Registration_Callbacks,
	outs:      [dynamic]rawptr, // Owned.
	nested:    int,
}

buffer_probe_batch :: proc(self: ^Buffer_Probe, points: int) {
	payload := make([]u8, points * 16)
	defer delete(payload)
	answer := invoke_guest(&self.callbacks, .Projection_Forward, nil, payload)
	guest_answer_destroy(&answer)
}

// The thread keeps the larger of two buffers that nested batches return, and none
// of more than 4096 points.
@(test)
port__projection__a_thread_keeps_its_largest_buffer_up_to_a_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	host: Fake_Host
	registrar := plugin_registrar_make(fake_host_client(&host), nil)
	defer delete(host.calls)
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	table := mln_plugin.Projection_Plugin_Type(^Buffer_Probe) {
		desc = proc(plugin: ^^Buffer_Probe) -> mln_plugin.Projection_Desc {return {name = "test:buffers"}},
		forward = proc(
			plugin: ^^Buffer_Probe,
			coord: mln_plugin.Lat_Lng,
		) -> (
			point: mln_plugin.Crs_Point,
			ok: bool,
		) {return {}, false},
		inverse = proc(
			plugin: ^^Buffer_Probe,
			point: mln_plugin.Crs_Point,
		) -> (
			coord: mln_plugin.Lat_Lng,
			ok: bool,
		) {return {}, false},
		forward_batch = proc(plugin: ^^Buffer_Probe, coords: []mln_plugin.Lat_Lng, out: []mln_plugin.Crs_Point) {
			self := plugin^
			append(&self.outs, raw_data(out))
			if nested := self.nested; nested != 0 {
				self.nested = 0
				buffer_probe_batch(self, nested)
			}
		},
	}
	probe := Buffer_Probe {
		outs   = make([dynamic]rawptr),
		nested = 2000,
	}
	defer delete(probe.outs)
	testing.expect(t, plugin_registrar_register_projection(&registrar, &probe, &table) == nil)
	probe.callbacks = host.callbacks
	defer probe.callbacks.release_user_data(probe.callbacks.user_data)

	// Ten points around 2000, whose buffer the next batch gets.
	buffer_probe_batch(&probe, 10)
	buffer_probe_batch(&probe, 1)
	// 3000 around 100, whose own buffer the next batch gets.
	probe.nested = 100
	buffer_probe_batch(&probe, 3000)
	buffer_probe_batch(&probe, 1)
	// The next batch doesn't get the buffer of 5000.
	buffer_probe_batch(&probe, 5000)
	buffer_probe_batch(&probe, 1)
	if !testing.expect_value(t, len(probe.outs), 8) do return
	testing.expect(t, probe.outs[0] != probe.outs[1] && probe.outs[2] == probe.outs[1])
	testing.expect(t, probe.outs[3] != probe.outs[4] && probe.outs[5] == probe.outs[3])
	testing.expect(t, probe.outs[7] != probe.outs[6])
}

// What an entry proc saw of its registrar.
Entered :: struct {
	count:  int,
	config: string, // Borrowed: the test's.
	now_ns: Maybe(i64), // the free `clock_now_ns` inside the entry proc
	fails:  bool,
}

Entry_Closure :: support.Closure(proc(env: rawptr, registrar: ^Plugin_Registrar) -> mln_plugin.Error)

@(test)
port__transport__an_entry_point_runs_its_closure_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	host: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	now := [8]u8{9, 0, 0, 0, 0, 0, 0, 0}
	host.reply = now[:]
	raw_host := mln_plugin_abi.Plugin_Host {
		size        = size_of(mln_plugin_abi.Plugin_Host),
		abi_version = mln_plugin_abi.ABI_VERSION,
		context_    = client.context_,
		call        = client.call,
	}
	entered: Entered
	config := "é{}"
	entry := Entry_Closure {
		call = proc(env: rawptr, registrar: ^Plugin_Registrar) -> mln_plugin.Error {
			entered := (^Entered)(env)
			entered.count += 1
			entered.config = plugin_registrar_config_str(registrar) or_return
			entered.now_ns = testkit.maybe(clock_now_ns())
			if entered.fails {
				return mln_plugin.error_already_exists("the plugin failed")
			}
			return nil
		},
		env = &entered,
	}

	Refusal :: struct {
		host:      ^mln_plugin_abi.Plugin_Host,
		user_data: rawptr,
		status:    mln_plugin_abi.Status,
		message:   string,
	}
	slot: Maybe(Entry_Closure)
	small, versioned, callless := raw_host, raw_host, raw_host
	small.size -= 1
	versioned.abi_version += 41
	callless.call = nil
	refusals := []Refusal {
		{nil, &slot, .Invalid_Argument, "mln_plugin_host pointer is null"},
		{&small, &slot, .Invalid_Argument, "mln_plugin_host.size is too small"},
		{&versioned, &slot, .Unsupported, "unsupported Plugin ABI version 41 (expected 0)"},
		{&callless, &slot, .Invalid_Argument, "mln_plugin_host.call is null"},
		{&raw_host, nil, .Invalid_Argument, "entry_point user_data is null"},
	}
	for refusal in refusals {
		slot = entry
		diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
		status := entry_point_closure_trampoline(refusal.host, refusal.user_data, {}, &diagnostic)
		testing.expect_value(t, status, refusal.status)
		testing.expect_value(t, diagnostic_text(&diagnostic), refusal.message)
		testing.expect_value(t, entered.count, 0)
	}

	slot = entry
	diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
	status := entry_point_closure_trampoline(&raw_host, &slot, view_of(transmute([]u8)config), &diagnostic)
	testing.expect_value(t, status, mln_plugin_abi.Status.Ok)
	testing.expect_value(t, diagnostic_text(&diagnostic), "")
	testing.expect_value(t, entered, Entered{count = 1, config = config, now_ns = 9})
	testing.expect_value(t, testkit.maybe(clock_now_ns()), nil)

	status = entry_point_closure_trampoline(&raw_host, &slot, {}, &diagnostic)
	testing.expect_value(t, status, mln_plugin_abi.Status.Invalid_State)
	testing.expect_value(t, diagnostic_text(&diagnostic), "entry_point closure already invoked")
	testing.expect_value(t, entered.count, 1)

	entered.fails = true
	slot = entry
	status = entry_point_closure_trampoline(&raw_host, &slot, {}, &diagnostic)
	testing.expect_value(t, status, mln_plugin_abi.Status.Already_Exists)
	testing.expect_value(t, diagnostic_text(&diagnostic), "the plugin failed")

	slot = entry
	status = entry_point_closure_trampoline(&raw_host, &slot, view_of({0xff}), &diagnostic)
	testing.expect_value(t, status, mln_plugin_abi.Status.Invalid_Argument)
	testing.expect_value(t, diagnostic_text(&diagnostic), "plugin config is not valid UTF-8")
}

@(test)
port__lib__a_registrar_parses_its_config :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse :: proc(config: string) -> (value: serde_json.Value, ok: bool, err: mln_plugin.Error) {
		registrar := plugin_registrar_make({}, transmute([]u8)config)
		return plugin_registrar_config_json(&registrar)
	}
	_, ok, err := parse("")
	testing.expect(t, !ok && err == nil)
	{
		value, value_ok, value_err := parse("[1, \"a\"]")
		defer serde_json.value_destroy(&value)
		testing.expect(t, value_ok && value_err == nil)
		text := serde_json.to_string(value)
		defer delete(text)
		testing.expect_value(t, text, "[1,\"a\"]")
	}
	_, ok, err = parse("{")
	testing.expect(t, !ok)
	if testing.expect(t, err != nil) {
		testing.expect_value(
			t,
			err.message,
			"invalid plugin config JSON: EOF while parsing an object at line 1 column 1",
		)
	}
}

// A host that writes its reply `writes` times, then returns `status`.
Late_Host :: struct {
	ctx:    runtime.Context, // the test's
	writes: int,
	status: mln_plugin_abi.Status,
	reply:  []u8,
}

late_host_call :: proc "c" (
	host_context: rawptr,
	opcode: u32,
	handle: u64,
	request: mln_plugin_abi.Buffer_View,
	payload: mln_plugin_abi.Buffer_View,
	out_reply: ^mln_plugin_abi.Reply_Writer,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	host := (^Late_Host)(host_context)
	context = host.ctx
	// The host's own temp memory, which it frees before it returns.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	for _ in 0 ..< host.writes {
		if status := out_reply.write(out_reply.context_, view_of(host.reply), view_of(host.reply)); status != .Ok {
			return status
		}
	}
	return host.status
}

@(test)
port__transport__a_reply_is_decoded_once_and_freed_when_the_host_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	host := Late_Host {
		ctx    = context,
		writes = 2,
	}
	client := Host_Client {
		context_ = &host,
		call     = late_host_call,
	}
	req := mln_plugin_abi.Name_Req {
		name = "a",
	}
	encoded, encode_err := mln_plugin_abi.encode_wire(&req)
	defer delete(encoded)
	testing.expect(t, encode_err == nil)
	host.reply = encoded[:]

	{
		reply, payload, err := host_client_call_wire(client, mln_plugin_abi.Name_Req, .Program_Buffer_Id, 0, &req, nil)
		defer mln_plugin_abi.name_req_destroy(&reply)
		defer delete(payload)
		testing.expect(t, err == nil)
		testing.expect_value(t, reply.name, "a")
		testing.expect_value(t, string(payload[:]), string(encoded[:]))
	}

	// The host fails after its reply.
	host.status = .Busy
	{
		reply, payload, err := host_client_call_wire_no_req(client, mln_plugin_abi.Name_Req, .Program_Buffer_Id, 0)
		defer mln_plugin_abi.name_req_destroy(&reply)
		testing.expect(t, payload == nil)
		if testing.expect(t, err != nil) {
			busy := err.status == .Busy
			testing.expect(t, busy)
			testing.expect_value(t, err.message, "")
		}
	}
	{
		payload, err := host_client_call_wire_no_reply(client, .Program_Buffer_Id, 0, &req, nil)
		testing.expect(t, payload == nil && err != nil)
	}
	{
		reply, err := host_client_call_raw(client, .Program_Buffer_Id, 0, nil, nil)
		testing.expect(t, reply.reply == nil && reply.payload == nil && err != nil)
	}

	// An error of the decoder outlives the host's temp memory.
	host.status = .Ok
	_, err := host_client_call_u64(client, .Program_Buffer_Id, 0, nil, nil)
	reused := make([]u8, 256, context.temp_allocator)
	for &byte_ in reused {
		byte_ = 'x'
	}
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.message, "invalid POD buffer length: expected at least 8, got 2")
	}

	// A host that succeeds without a reply gave an empty one.
	host.writes = 0
	_, err = host_client_call_u64(client, .Program_Buffer_Id, 0, nil, nil)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.message, "invalid POD buffer length: expected at least 8, got 0")
	}
}

// A host may call the guest inside a call of the guest's own: that call's temp
// memory and active host are its caller's again once it returns.
@(test)
port__transport__a_nested_guest_call_leaves_its_caller_as_it_was :: proc(t: ^testing.T) {
	testkit.begin(t)
	host, other: Fake_Host
	client := fake_host_client(&host)
	defer delete(host.calls)
	reply := [8]u8{7, 0, 0, 0, 0, 0, 0, 0}
	host.reply = reply[:]
	state := Echo_State {
		client = client,
		active = true,
	}
	_, err := host_client_register(client, .Register_Member, nil, echo_reg_create(&state))
	testing.expect(t, err == nil)
	callbacks := host.callbacks
	defer callbacks.release_user_data(callbacks.user_data)

	other_client := fake_host_client(&other)
	defer delete(other.calls)
	raw_host := mln_plugin_abi.Plugin_Host {
		size        = size_of(mln_plugin_abi.Plugin_Host),
		abi_version = mln_plugin_abi.ABI_VERSION,
		context_    = other_client.context_,
		call        = other_client.call,
	}
	Env :: struct {
		t:         ^testing.T,
		callbacks: ^mln_plugin_abi.Registration_Callbacks,
		outer:     Host_Client,
	}
	register :: proc(_: ^Plugin_Registrar, env: Env) -> mln_plugin.Error {
		kept := mln_plugin.error_native("kept")
		arena := (^runtime.Default_Temp_Allocator)(context.temp_allocator.data)
		used := arena.arena.total_used
		request: [256]u8
		// An error, whose text is in temp memory, and a reply.
		for op in ([]mln_plugin_abi.Guest_Op{.Member_Parse, .Expr_Eval}) {
			env.callbacks.invoke(env.callbacks.user_data, u32(op), 0, view_of(request[:]), {}, nil, nil)
			testing.expect_value(env.t, arena.arena.total_used, used)
			testing.expect_value(env.t, active_host, env.outer)
		}
		testing.expect_value(env.t, kept.message, "kept")
		return nil
	}
	env := Env{t, &callbacks, other_client}
	testing.expect_value(t, run_native_entry(&raw_host, nil, {}, nil, register, env), mln_plugin_abi.Status.Ok)
	testing.expect(t, state.active)
	testing.expect_value(t, active_host, nil)
}
