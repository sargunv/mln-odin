#+test
#+private file
package mln_ffi_c

// Unit and end-to-end tests for the memory-isolated Plugin ABI host.
//
// The guests here talk the raw Plugin ABI, as a plugin of another language
// does. The library frees a guest's user data on whichever thread lets go of it
// last, so user data and what it shares with its test are from
// `support.process_allocator()`, the allocator of `library_context()`, which
// every guest proc sets first. What a guest decodes, encodes and reads from the
// host's replies lives in temp memory.

@(require) import "core:fmt" // feature: plugins
@(require) import "core:math" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import "core:testing" // feature: plugins
@(require) import "core:thread" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_gfx "mln:gfx" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
@(require) import "mln:support" // feature: plugins
@(require) import "mln:support/testkit" // feature: plugins

when FEATURE_PLUGINS {
	// An atomic value behind a strong `^Shared(T)`. Crosses threads.
	Shared :: struct($T: typeid) {
		using arc: support.Arc,
		value:     T, // atomic
	}

	// Release it with `support.arc_release`.
	shared_create :: proc(value: $T) -> ^Shared(T) {
		return support.arc_create(Shared(T){value = value}, support.process_allocator())
	}

	shared_load :: proc(self: ^Shared($T)) -> T {
		return sync.atomic_load_explicit(&self.value, .Seq_Cst)
	}

	shared_store :: proc(self: ^Shared($T), value: T) {
		sync.atomic_store_explicit(&self.value, value, .Seq_Cst)
	}

	shared_add :: proc(self: ^Shared($T), value: T) {
		sync.atomic_add_explicit(&self.value, value, .Seq_Cst)
	}

	// A locked value behind a strong `^Locked(T)`. Crosses threads.
	Locked :: struct($T: typeid) {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		value:     T, // guarded by mutex
	}

	// The zero value of `T`, which owns nothing. Release it with
	// `support.arc_release`.
	locked_create :: proc($T: typeid) -> ^Locked(T) {
		return support.arc_create(Locked(T){}, support.process_allocator())
	}

	locked_get :: proc(self: ^Locked($T)) -> T {
		sync.mutex_lock(&self.mutex)
		defer sync.mutex_unlock(&self.mutex)
		return self.value
	}

	locked_set :: proc(self: ^Locked($T), value: T) {
		sync.mutex_lock(&self.mutex)
		defer sync.mutex_unlock(&self.mutex)
		self.value = value
	}

	// The ends that work heard of.
	Gpu_End_Log :: Locked([dynamic]mln_plugin_abi.Gpu_End_Pod)

	// Release it with `support.arc_release`.
	gpu_end_log_create :: proc() -> ^Gpu_End_Log {
		allocator := support.process_allocator()
		return support.arc_create(
			Gpu_End_Log{value = make([dynamic]mln_plugin_abi.Gpu_End_Pod, allocator)},
			proc(self: ^Gpu_End_Log) {
				delete(self.value)
				self.value = nil
			},
			allocator,
		)
	}

	// The logged ends, in temp memory.
	gpu_end_log_ends :: proc(self: ^Gpu_End_Log) -> []mln_plugin_abi.Gpu_End_Pod {
		sync.mutex_lock(&self.mutex)
		defer sync.mutex_unlock(&self.mutex)
		return slice.clone(self.value[:], context.temp_allocator)
	}

	@(test)
	plugin_host__tests__render_pass_flags_read_back_as_passes_and_unknown_flags_are_rejected :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := [4]mln_engine.Passes{{}, {.Opaque}, {.Translucent}, mln_engine.PASSES_ALL}
		for passes in cases {
			read, ok := passes_from_flags(passes_to_flags(passes))
			testing.expect(t, ok)
			testing.expect_value(t, read, passes)
		}
		for flags in ([2]u32{1 << 2, max(u32)}) {
			_, ok := passes_from_flags(flags)
			testing.expectf(t, !ok, "%x", flags)
		}
	}

	// Test harness helpers for talking the raw Plugin ABI directly

	// Free it with `reply_buffer_destroy`.
	Reply_Buffer :: struct {
		reply:   [dynamic]u8, // Owned.
		payload: [dynamic]u8, // Owned.
	}

	reply_buffer_destroy :: proc(self: ^Reply_Buffer) {
		delete(self.reply)
		delete(self.payload)
		self^ = {}
	}

	// `context_` is the `^Reply_Buffer` of `host_call`, during its call.
	capture_reply :: proc "c" (
		context_: rawptr,
		reply: mln_plugin_abi.Buffer_View,
		payload: mln_plugin_abi.Buffer_View,
	) -> mln_plugin_abi.Status {
		context = library_context()
		buf := (^Reply_Buffer)(context_)
		reply_buffer_destroy(buf)
		buf.reply = slice.clone_to_dynamic(view_bytes(reply))
		buf.payload = slice.clone_to_dynamic(view_bytes(payload))
		return .Ok
	}

	// Borrowed: valid as long as `view_`'s bytes are.
	view_bytes :: proc(view_: mln_plugin_abi.Buffer_View) -> []u8 {
		if view_.data == nil || view_.size == 0 {
			return nil
		}
		return ([^]u8)(view_.data)[:view_.size]
	}

	write_reply_out :: proc(
		out_reply: ^mln_plugin_abi.Reply_Writer,
		reply: []u8,
		payload: []u8,
	) -> mln_plugin_abi.Status {
		if out_reply == nil || out_reply.write == nil {
			return .Ok
		}
		return out_reply.write(
			out_reply.context_,
			mln_plugin_abi.buffer_view_from_slice(reply),
			mln_plugin_abi.buffer_view_from_slice(payload),
		)
	}

	// Writes nothing when `out_diagnostic` is nil.
	write_diag :: proc(out_diagnostic: ^mln_plugin_abi.Diagnostic, text: string) {
		if out_diagnostic == nil {
			return
		}
		len_ := copy(out_diagnostic.message[:len(out_diagnostic.message) - 1], text)
		out_diagnostic.message[len_] = 0
	}

	// The host's reply, in temp memory. When `status_` is not OK, `message_` is
	// the host's diagnostic, in temp memory too. No caller reads a reply's
	// payload.
	host_call :: proc(
		host: ^mln_plugin_abi.Plugin_Host,
		op: mln_plugin_abi.Host_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
		loc := #caller_location,
	) -> (
		reply: []u8,
		status_: mln_plugin_abi.Status,
		message_: string,
	) {
		fmt.assertf(host.call != nil, "host.call must be populated", loc = loc)
		buf: Reply_Buffer
		defer reply_buffer_destroy(&buf)
		writer := mln_plugin_abi.Reply_Writer {
			context_ = &buf,
			write    = capture_reply,
		}
		diag := mln_plugin_abi.DIAGNOSTIC_EMPTY
		status_ = host.call(
			host.context_,
			u32(op),
			handle,
			mln_plugin_abi.buffer_view_from_slice(req),
			mln_plugin_abi.buffer_view_from_slice(payload),
			&writer,
			&diag,
		)
		if status_ == .Ok {
			return slice.clone(buf.reply[:], context.temp_allocator), status_, ""
		}
		return nil, status_, strings.clone(message((^mln_diagnostic)(&diag)), context.temp_allocator)
	}

	// The reply of a call that must succeed.
	host_call_expect :: proc(
		host: ^mln_plugin_abi.Plugin_Host,
		op: mln_plugin_abi.Host_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
		what: string,
		loc := #caller_location,
	) -> []u8 {
		reply, status_, message_ := host_call(host, op, handle, req, payload, loc)
		fmt.assertf(status_ == .Ok, "%s: (%d, %q)", what, status_, message_, loc = loc)
		return reply
	}

	// The number that `bytes_` must hold.
	expect_u64 :: proc(bytes_: []u8, what: string, loc := #caller_location) -> u64 {
		value, err := mln_plugin_abi.decode_u64(bytes_)
		fmt.assertf(err == nil, "%s: %v", what, err, loc = loc)
		return value
	}

	// In temp memory.
	wire_bytes :: proc(value: ^$T, loc := #caller_location) -> []u8 {
		bytes_, err := mln_plugin_abi.encode_wire(value, context.temp_allocator)
		fmt.assertf(err == nil, "encode: %v", err, loc = loc)
		return bytes_[:]
	}

	// In temp memory.
	expect_wire :: proc($T: typeid, bytes_: []u8, what: string, loc := #caller_location) -> T {
		value, err := mln_plugin_abi.decode_wire(T, bytes_, context.temp_allocator)
		fmt.assertf(err == nil, "%s: %v", what, err, loc = loc)
		return value
	}

	// The JSON of `value`, in temp memory.
	json_bytes :: proc(value: ^$T, loc := #caller_location) -> []u8 {
		bytes_, err := mln_plugin_abi.encode_json(value, context.temp_allocator)
		fmt.assertf(err == nil, "json: %v", err, loc = loc)
		return bytes_[:]
	}

	// A copy of `items`, in temp memory.
	list_of :: proc(items: []$T) -> [dynamic]T {
		return slice.clone_to_dynamic(items, context.temp_allocator)
	}

	// The callbacks of a registration. The host takes `user_data` when it
	// accepts the registration.
	callbacks_of :: proc(
		invoke: mln_plugin_abi.Plugin_Invoke_Fn,
		user_data: rawptr,
		release_user_data: mln_plugin_abi.User_Data_Release_Fn,
	) -> mln_plugin_abi.Registration_Callbacks {
		return mln_plugin_abi.Registration_Callbacks {
			size = size_of(mln_plugin_abi.Registration_Callbacks),
			flags = 0,
			invoke = invoke,
			user_data = user_data,
			release_user_data = release_user_data,
		}
	}

	// The bytes of `callbacks`, which `HOST_OP_REGISTER_*` takes verbatim. Borrowed
	// from it.
	register_callbacks_payload :: proc(callbacks: ^mln_plugin_abi.Registration_Callbacks) -> []u8 {
		return slice.bytes_from_ptr(callbacks, size_of(mln_plugin_abi.Registration_Callbacks))
	}

	// The module borrows `user_data` and `config`.
	entry_module :: proc(entry: mln_plugin_entry_fn, user_data: rawptr, config: []u8) -> mln_plugin_module {
		return mln_plugin_module {
			size = size_of(mln_plugin_module),
			kind = .ENTRY_POINT,
			data = {
				entry_point = {
					entry = entry,
					user_data = user_data,
					config = {data = raw_data(config) if len(config) != 0 else nil, size = uint(len(config))},
				},
			},
		}
	}

	new_builder :: proc(loc := #caller_location) -> mln_registry_builder {
		builder := mln_registry_builder(NULL)
		status_ := _export_mln_registry_builder_create(true, &builder, nil)
		fmt.assertf(status_ == .OK, "mln_registry_builder_create(): %v", status_, loc = loc)
		return builder
	}

	// Builds and disposes of `builder`. The caller disposes of the registry and
	// releases the runtime.
	build_runtime :: proc(
		builder: mln_registry_builder,
		loc := #caller_location,
	) -> (
		registry: mln_registry,
		runtime_: mln_runtime_,
	) {
		status_ := _export_mln_registry_builder_build(builder, &registry, nil)
		fmt.assertf(status_ == .OK, "mln_registry_builder_build(): %v", status_, loc = loc)
		tests_dispose(builder)
		opts := sized(mln_runtime_options)
		opts.registry = registry
		status_ = _export_mln_runtime_create(&opts, &runtime_, nil)
		fmt.assertf(status_ == .OK, "mln_runtime_create(): %v", status_, loc = loc)
		return registry, runtime_
	}

	set_style :: proc(map_: mln_map, style_json: string, loc := #caller_location) {
		waiter := waiter_make()
		style := style_text(style_json)
		status_ := _export_mln_map_set_style(map_, &style, &waiter.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_set_style(): %v", status_, loc = loc)
		status_ = waiter_status(waiter)
		fmt.assertf(status_ == .OK, "the style: %v", status_, loc = loc)
	}

	attach_offscreen :: proc(map_: mln_map, width, height: u32, loc := #caller_location) {
		target := offscreen_target(width, height)
		opts := tests_attach_options()
		waiter := waiter_make()
		status_ := _export_mln_map_attach_target(map_, &target, 0, &opts, &waiter.descriptor, nil)
		fmt.assertf(status_ == .OK, "mln_map_attach_target(): %v", status_, loc = loc)
		status_ = waiter_status(waiter)
		fmt.assertf(status_ == .OK, "the attach: %v", status_, loc = loc)
	}

	render_once :: proc(map_: mln_map, token: u64, loc := #caller_location) {
		status_ := demand(map_, {.FORCE}, token)
		fmt.assertf(status_ == .OK, "mln_map_demand_frame(): %v", status_, loc = loc)
		disposition := wait_for_result(map_).disposition
		fmt.assertf(disposition == .RENDERED, "the frame: %v", disposition, loc = loc)
	}

	// A map of `runtime_` at a scale factor of 1.
	create_map_of :: proc(runtime_: mln_runtime_, loc := #caller_location) -> mln_map {
		options := tests_options(1.0)
		return create_map(runtime_, &options, loc)
	}

	// Loads `entry` with `user_data` into `builder`.
	load_entry :: proc(builder: mln_registry_builder, entry: mln_plugin_entry_fn, user_data: rawptr) -> mln_status {
		module := entry_module(entry, user_data, nil)
		return _export_mln_registry_builder_load_plugin(builder, &module, nil)
	}

	// Checks the first pixel of `map_`'s target.
	expect_pixel :: proc(t: ^testing.T, map_: mln_map, expected: [4]u8, what: string = "", loc := #caller_location) {
		pixel_ := read_pixel(map_)
		read, ok := pixel_.readback.?
		if testing.expect(t, ok, "read rendered pixel", loc = loc) {
			testing.expectf(t, read.color == expected, "%s: %v, not %v", what, read.color, expected, loc = loc)
		}
	}

	Feature_Count :: struct {
		status: mln_status,
		count:  uint,
	}

	// `user_data` is the sender that `channel_completion` boxed, and `result` the
	// host's.
	send_count :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
		context = library_context()
		sender := (^support.Sender(Feature_Count))(user_data)
		support.sender_send(sender^, Feature_Count{result.status, result.value_count})
	}

	// 1. Loader validation & entry modes

	failing_entry :: proc "c" (
		_: ^mln_plugin_host,
		_: rawptr,
		_: mln_buffer_view,
		out_diagnostic: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		write_diag((^mln_plugin_abi.Diagnostic)(out_diagnostic), "entry intentionally failed")
		return .INVALID_ARGUMENT
	}

	@(test)
	plugin_host__tests__load_plugin_validates_inputs_and_error_paths :: proc(t: ^testing.T) {
		testkit.begin(t)
		builder := new_builder()
		diag := sized(mln_diagnostic)
		load :: proc(builder: mln_registry_builder, module: mln_plugin_module) -> mln_status {
			module := module
			return _export_mln_registry_builder_load_plugin(builder, &module, nil)
		}

		// Null module pointer -> INVALID_ARGUMENT.
		status_ := _export_mln_registry_builder_load_plugin(builder, nil, &diag)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)

		// Unknown kind -> INVALID_ARGUMENT.
		bad_kind := entry_module(nil, nil, nil)
		bad_kind.kind = mln_plugin_module_kind(99)
		testing.expect_value(t, load(builder, bad_kind), mln_status.INVALID_ARGUMENT)

		// Null entry point -> INVALID_ARGUMENT.
		testing.expect_value(t, load(builder, entry_module(nil, nil, nil)), mln_status.INVALID_ARGUMENT)

		// WEB_MODULE on native -> UNSUPPORTED.
		web_mod := mln_plugin_module {
			size = size_of(mln_plugin_module),
			kind = .WEB_MODULE,
			data = {web_module = {module = 1}},
		}
		testing.expect_value(t, load(builder, web_mod), mln_status.UNSUPPORTED)

		// Empty LIBRARY_PATH -> INVALID_ARGUMENT; missing file -> NOT_FOUND.
		empty_lib := mln_plugin_module {
			size = size_of(mln_plugin_module),
			kind = .LIBRARY_PATH,
			data = {library_path = {path = view(""), symbol = view("")}},
		}
		testing.expect_value(t, load(builder, empty_lib), mln_status.INVALID_ARGUMENT)

		missing_lib := mln_plugin_module {
			size = size_of(mln_plugin_module),
			kind = .LIBRARY_PATH,
			data = {library_path = {path = view("/nonexistent/mln_plugin_does_not_exist.dylib"), symbol = view("")}},
		}
		testing.expect_value(t, load(builder, missing_lib), mln_status.NOT_FOUND)

		// Entry returning error propagates status and diagnostic.
		fail_mod := entry_module(failing_entry, nil, nil)
		diag = sized(mln_diagnostic)
		status_ = _export_mln_registry_builder_load_plugin(builder, &fail_mod, &diag)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
		msg := message(&diag)
		testing.expectf(t, strings.contains(msg, "entry intentionally failed"), "unexpected diagnostic: %s", msg)

		// Loading into an already-built builder returns INVALID_STATE.
		registry := mln_registry(NULL)
		testing.expect_value(t, _export_mln_registry_builder_build(builder, &registry, nil), mln_status.OK)
		testing.expect_value(t, load(builder, fail_mod), mln_status.INVALID_STATE)
		tests_dispose(builder)
		tests_dispose(registry)
	}

	// 2. Expression function plugin + invalidation + duplicate rejection

	Expr_Plugin_State :: struct {
		multiplier: u32, // atomic
		released:   ^Shared(bool), // Strong.
	}

	expr_plugin_state_destroy :: proc(self: ^Expr_Plugin_State) {
		support.arc_release(self.released)
		self^ = {}
	}

	release_expr_state :: proc "c" (ptr: rawptr) {
		context = library_context()
		if ptr == nil {
			return
		}
		// Boxed in `expr_plugin_entry`.
		state := (^Expr_Plugin_State)(ptr)
		shared_store(state.released, true)
		expr_plugin_state_destroy(state)
		free(state)
	}

	expr_plugin_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		_: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		if op, ok := mln_plugin_abi.guest_op_from_u32(opcode); !ok || op != .Expr_Eval {
			return .Invalid_Argument
		}
		state := (^Expr_Plugin_State)(plugin_data)
		req, err := mln_plugin_abi.decode_wire(
			mln_plugin_abi.Expr_Eval_Req,
			view_bytes(request),
			context.temp_allocator,
		)
		if err != nil {
			return .Invalid_Argument
		}
		n := 0.0
		if len(req.args) != 0 {
			n = req.args[0].(f64) or_else 0.0
		}
		reply: mln_plugin_abi.Expr_Eval_Reply
		if n < 0.0 {
			reply = "negative input rejected"
		} else {
			multiplier := sync.atomic_load_explicit(&state.multiplier, .Seq_Cst)
			reply = mln_plugin_abi.Expr_Eval_Reply_Ok(n * f64(multiplier))
		}
		return write_reply_out(out_reply, wire_bytes(&reply), nil)
	}

	Expr_Entry_Ctx :: struct {
		multiplier:         ^Shared(u32), // Strong.
		released:           ^Shared(bool), // Strong.
		duplicate_released: ^Shared(bool), // Strong.
	}

	expr_entry_ctx_destroy :: proc(self: ^Expr_Entry_Ctx) {
		support.arc_release(self.multiplier)
		support.arc_release(self.released)
		support.arc_release(self.duplicate_released)
		self^ = {}
	}

	expr_plugin_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		ctx := (^Expr_Entry_Ctx)(user_data)

		desc := mln_plugin_abi.Expr_Function_Desc_Json {
			name      = "test.scale",
			overloads = list_of(
				[]mln_plugin_abi.Expr_Overload_Desc_Json {
					{
						params = list_of([]mln_plugin_abi.Expr_Type_Json{mln_plugin_abi.Expr_Type_Json_Number{}}),
						result = mln_plugin_abi.Expr_Type_Json_Number{},
					},
				},
			),
		}
		desc_bytes := json_bytes(&desc)

		state := new_clone(
			Expr_Plugin_State{multiplier = shared_load(ctx.multiplier), released = support.arc_clone(ctx.released)},
		)
		cbs := callbacks_of(expr_plugin_invoke, state, release_expr_state)
		reply := host_call_expect(
			raw_host,
			.Register_Expression,
			0,
			desc_bytes,
			register_callbacks_payload(&cbs),
			"register test.scale",
		)
		assert(expect_u64(reply, "registration handle") != 0)

		// Duplicate registration must return ALREADY_EXISTS without invoking release_user_data.
		dup_state := new_clone(Expr_Plugin_State{multiplier = 1, released = support.arc_clone(ctx.duplicate_released)})
		dup_cbs := callbacks_of(expr_plugin_invoke, dup_state, release_expr_state)
		_, status_, message_ := host_call(
			raw_host,
			.Register_Expression,
			0,
			desc_bytes,
			register_callbacks_payload(&dup_cbs),
		)
		fmt.assertf(status_ == .Already_Exists, "duplicate expression must fail: (%d, %q)", status_, message_)
		assert(!shared_load(ctx.duplicate_released), "host must not release user_data on registration error")
		// The host did not take ownership.
		expr_plugin_state_destroy(dup_state)
		free(dup_state)
		return .OK
	}

	@(test)
	plugin_host__tests__expression_plugin_evaluates_errors_invalidates_and_releases :: proc(t: ^testing.T) {
		testkit.begin(t)
		ctx := Expr_Entry_Ctx {
			multiplier         = shared_create(u32(3)),
			released           = shared_create(false),
			duplicate_released = shared_create(false),
		}
		defer expr_entry_ctx_destroy(&ctx)
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, expr_plugin_entry, &ctx), mln_status.OK)
		registry, runtime_ := build_runtime(builder)

		// Evaluate `["test.scale", 7]` -> 21.0.
		opts := sized(mln_style_expression_options)
		opts.fields = {.REGISTRY}
		opts.registry = registry
		expr := mln_style_expression(NULL)
		out_buf: [64]u8
		out_len: uint
		testing.expect_value(
			t,
			_export_mln_style_expression_create(view(`["test.scale", 7]`), &opts, &expr, nil),
			mln_status.OK,
		)
		testing.expect_value(
			t,
			_export_mln_style_expression_evaluate(expr, nil, &out_buf[0], len(out_buf), &out_len, nil),
			mln_status.OK,
		)
		tests_dispose(expr)
		testing.expect_value(t, string(out_buf[:out_len]), "21.0")

		// Also test `mln_map_invalidate_expression_functions` through a live map.
		map_ := create_map_of(runtime_)
		set_style(map_, `{"version":8,"sources":{},"layers":[{"id":"bg","type":"background"}]}`)
		waiter := waiter_make()
		names := [1]mln_buffer_view{view("test.scale")}
		inv_status := _export_mln_map_invalidate_expression_functions(
			map_,
			&names[0],
			len(names),
			&waiter.descriptor,
			nil,
		)
		testing.expect_value(t, inv_status, mln_status.OK)
		testing.expect_value(t, waiter_status(waiter), mln_status.OK)

		release_map(map_)
		release(runtime_)
		tests_dispose(registry)
		testing.expect(t, shared_load(ctx.released), "expression plugin user_data must release when registry drops")
	}

	// 3. Projection plugin round-trip

	Projection_State :: struct {
		forward_calls: ^Shared(u32), // Strong.
		inverse_calls: ^Shared(u32), // Strong.
		released:      ^Shared(bool), // Strong.
	}

	projection_state_destroy :: proc(self: ^Projection_State) {
		support.arc_release(self.forward_calls)
		support.arc_release(self.inverse_calls)
		support.arc_release(self.released)
		self^ = {}
	}

	release_projection_state :: proc "c" (ptr: rawptr) {
		context = library_context()
		if ptr == nil {
			return
		}
		state := (^Projection_State)(ptr)
		shared_store(state.released, true)
		projection_state_destroy(state)
		free(state)
	}

	projection_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		_: u64,
		_: mln_plugin_abi.Buffer_View,
		payload: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		state := (^Projection_State)(plugin_data)
		pairs, err := mln_plugin_abi.decode_f64_pairs(view_bytes(payload), context.temp_allocator)
		if err != nil {
			return .Invalid_Argument
		}
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Invalid_Argument
		}
		#partial switch op {
		case .Projection_Forward:
			shared_add(state.forward_calls, 1)
			for &pair in pairs {
				lat, lng := pair[0], pair[1]
				pair = {lng * 1000.0, lat * 1000.0}
			}
		case .Projection_Inverse:
			shared_add(state.inverse_calls, 1)
			for &pair in pairs {
				x, y := pair[0], pair[1]
				pair = {y / 1000.0, x / 1000.0}
			}
		case:
			return .Invalid_Argument
		}
		out := mln_plugin_abi.encode_f64_pairs(pairs[:], context.temp_allocator)
		return write_reply_out(out_reply, nil, out[:])
	}

	Projection_Entry_Ctx :: struct {
		forward_calls: ^Shared(u32), // Strong.
		inverse_calls: ^Shared(u32), // Strong.
		released:      ^Shared(bool), // Strong.
	}

	projection_entry_ctx_destroy :: proc(self: ^Projection_Entry_Ctx) {
		support.arc_release(self.forward_calls)
		support.arc_release(self.inverse_calls)
		support.arc_release(self.released)
		self^ = {}
	}

	projection_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		ctx := (^Projection_Entry_Ctx)(user_data)
		desc := mln_plugin_abi.Projection_Desc_Json {
			name = "test:planar",
			tile_matrix_set = {origin = {x = -180_000.0, y = 180_000.0}, extent_at_zoom0 = 360_000.0},
			valid_bounds = nil,
			latitude_range = {-85.0, 85.0},
			meters_per_unit = 1.0,
			wraps = false,
			distance_metric = mln_plugin_abi.Distance_Metric_Json_Planar{},
		}
		state := new_clone(
			Projection_State {
				forward_calls = support.arc_clone(ctx.forward_calls),
				inverse_calls = support.arc_clone(ctx.inverse_calls),
				released = support.arc_clone(ctx.released),
			},
		)
		cbs := callbacks_of(projection_invoke, state, release_projection_state)
		host_call_expect(
			raw_host,
			.Register_Projection,
			0,
			json_bytes(&desc),
			register_callbacks_payload(&cbs),
			"register test:planar",
		)
		return .OK
	}

	@(test)
	plugin_host__tests__projection_plugin_registers_projects_and_releases :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) {
			return
		}
		ctx := Projection_Entry_Ctx {
			forward_calls = shared_create(u32(0)),
			inverse_calls = shared_create(u32(0)),
			released      = shared_create(false),
		}
		defer projection_entry_ctx_destroy(&ctx)
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, projection_entry, &ctx), mln_status.OK)
		registry, runtime_ := build_runtime(builder)

		map_ := create_map_of(runtime_)
		set_style(
			map_,
			`{"version":8,"projection":{"type":"test:planar"},"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"blue"}}]}`,
		)
		attach_offscreen(map_, 16, 16)
		render_once(map_, 1)

		testing.expect(t, shared_load(ctx.forward_calls) > 0, "projection forward should be called during render")
		expected: [4]u8 = {0, 0, 255, 255} when FEATURE_LAYER_BACKGROUND else {0, 0, 0, 0}
		expect_pixel(t, map_, expected)

		release_map(map_)
		release(runtime_)
		tests_dispose(registry)
		testing.expect(t, shared_load(ctx.released), "projection user_data must release when registry drops")
	}

	// 4. Frame layer + shader program + resources + hit_frame + member + shared target

	// Only the MSL source goes into the program descriptors here.
	QUAD_MSL :: `
struct FragmentStage {
    float4 position [[position, invariant]];
    float4 color;
};

FragmentStage vertex vertexMain(thread const VertexStage vertx [[stage_in]] MLN_VERTEX_BINDINGS) {
    return {
        .position = float4(vertx.pos, 0.0, 1.0),
        .color = vertx.color,
    };
}

half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    return half4(in.color);
}
`

	// A program with a `pos` and a `color` attribute and the quad's shaders. In
	// temp memory.
	quad_program_desc :: proc(name: string) -> mln_plugin_abi.Program_Desc_Json {
		spirv: Maybe([dynamic]u8)
		when mln_gfx.FEATURE_SPIRV {
			spirv = slice.clone_to_dynamic(#load("../plugin_c/examples/quad.br"), context.temp_allocator)
		}
		return mln_plugin_abi.Program_Desc_Json {
			name = name,
			paint_params = .Vertex,
			projection = .None,
			attributes = list_of(
				[]mln_plugin_abi.Attribute_Desc_Json {
					{name = "pos", format = .Float2},
					{name = "color", format = .Float4},
				},
			),
			msl = mln_plugin_abi.Msl_Source_Json {
				vertex_main_function = "vertexMain",
				fragment_main_function = "fragmentMain",
				source = QUAD_MSL,
				fast_math = true,
			},
			spirv = spirv,
		}
	}

	Frame_Layer_Plugin :: struct {
		host:             mln_plugin_abi.Plugin_Host,
		program:          u64,
		member_eval_seen: ^Locked(Maybe(f32)), // Strong.
		hit_frame_called: ^Shared(bool), // Strong.
	}

	frame_layer_plugin_destroy :: proc(self: ^Frame_Layer_Plugin) {
		support.arc_release(self.member_eval_seen)
		support.arc_release(self.hit_frame_called)
		self^ = {}
	}

	Frame_Layer_Instance :: struct {
		vertices:        Maybe(u64),
		indices:         Maybe(u64),
		mesh:            Maybe(u64),
		evaluated_color: [4]f32,
	}

	frame_instances: struct {
		mutex:     sync.Mutex,
		// Guarded by mutex. Owned: from `support.process_allocator()`, and freed by the
		// one test that fills it.
		instances: [dynamic]Maybe(Frame_Layer_Instance),
	}

	member_values: struct {
		mutex:  sync.Mutex,
		// Guarded by mutex. Owned: from `support.process_allocator()`, and freed by the
		// one test that fills it.
		values: [dynamic]Maybe(u64),
	}

	// The index of the slot of `handle` in either list.
	slot_index :: proc(handle: u64) -> int {
		return int(handle - 1) if handle != 0 else 0
	}

	release_frame_layer_plugin :: proc "c" (ptr: rawptr) {
		context = library_context()
		if ptr == nil {
			return
		}
		// Boxed in `frame_layer_entry`.
		plugin := (^Frame_Layer_Plugin)(ptr)
		frame_layer_plugin_destroy(plugin)
		free(plugin)
	}

	release_host_slot :: proc "c" (ptr: rawptr) {
		context = library_context()
		free((^mln_plugin_abi.Plugin_Host)(ptr))
	}

	member_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		handle: u64,
		request: mln_plugin_abi.Buffer_View,
		payload: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		host := (^mln_plugin_abi.Plugin_Host)(plugin_data)
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Invalid_Argument
		}
		#partial switch op {
		case .Member_Parse:
			req, err := mln_plugin_abi.member_parse_req_pod_from_bytes(view_bytes(request))
			fmt.assertf(err == nil, "member parse req: %v", err)
			compile_req := mln_plugin_abi.Expr_Compile_Req {
				kind = .F32,
			}
			reply := host_call_expect(
				host,
				.Expr_Compile,
				req.compile_cx,
				wire_bytes(&compile_req),
				view_bytes(payload),
				"compile member expression",
			)
			compiled_handle := expect_u64(reply, "compiled handle")
			members := &member_values
			sync.mutex_lock(&members.mutex)
			defer sync.mutex_unlock(&members.mutex)
			append(&members.values, compiled_handle)
			value_handle := mln_plugin_abi.encode_u64(u64(len(members.values)))
			return write_reply_out(out_reply, value_handle[:], nil)
		case .Member_Destroy_Value:
			compiled: Maybe(u64)
			members := &member_values
			if sync.guard(&members.mutex) {
				if index := slot_index(handle); index < len(members.values) {
					compiled = members.values[index]
					members.values[index] = nil
				}
			}
			if compiled_handle, ok := compiled.?; ok {
				_, _, _ = host_call(host, .Compiled_Expr_Release, compiled_handle, nil, nil)
			}
			return .Ok
		case:
			return .Invalid_Argument
		}
	}

	// Answers `.Layer_Evaluate`.
	frame_layer_evaluate :: proc(
		plugin: ^Frame_Layer_Plugin,
		handle: u64,
		request: []u8,
		out_reply: ^mln_plugin_abi.Reply_Writer,
	) -> mln_plugin_abi.Status {
		req, err := mln_plugin_abi.layer_evaluate_req_pod_from_bytes(request)
		fmt.assertf(err == nil, "evaluate req: %v", err)
		paint_req := mln_plugin_abi.Evaluated_Paint_Req {
			slot  = 0,
			query = mln_plugin_abi.Evaluated_Paint_Query_Color{},
		}
		color_bytes := host_call_expect(
			&plugin.host,
			.Evaluated_Layer_Paint,
			req.evaluated,
			wire_bytes(&paint_req),
			nil,
			"read quad-color",
		)
		color_reply := expect_wire(mln_plugin_abi.Property_Value_Reply, color_bytes, "decode color")
		color_, is_color := color_reply.(mln_plugin_abi.Wire_Color)
		assert(is_color, "expected color property reply")

		// Read style extension member and evaluate its compiled expression.
		name_req := mln_plugin_abi.Name_Req {
			name = "test:weight",
		}
		mem_bytes := host_call_expect(
			&plugin.host,
			.Evaluated_Layer_Member,
			req.evaluated,
			wire_bytes(&name_req),
			nil,
			"read member",
		)
		mem := expect_wire(mln_plugin_abi.Optional_Member_Value_Reply, mem_bytes, "decode member")
		compiled: Maybe(u64)
		if mref, ok := mem.value.?; ok {
			members := &member_values
			if sync.guard(&members.mutex) {
				if index := slot_index(mref.value_handle); index < len(members.values) {
					compiled = members.values[index]
				}
			}
		}
		if compiled_handle, ok := compiled.?; ok {
			eval_req := mln_plugin_abi.Eval_Compiled_Expr_Req {
				expr_handle = compiled_handle,
				fallback    = f32(0.0),
			}
			val_bytes := host_call_expect(
				&plugin.host,
				.Evaluate_Cx_Eval_Expr,
				req.evaluate_cx,
				wire_bytes(&eval_req),
				nil,
				"eval compiled expr",
			)
			value, value_err := mln_plugin_abi.decode_wire(
				mln_plugin_abi.Compiled_Expr_Value,
				val_bytes,
				context.temp_allocator,
			)
			if v, is_f32 := value.(f32); value_err == nil && is_f32 {
				locked_set(plugin.member_eval_seen, v)
			}
		}

		frames := &frame_instances
		if sync.guard(&frames.mutex) {
			if index := slot_index(handle); index < len(frames.instances) {
				if inst, live := &frames.instances[index].?; live {
					inst.evaluated_color = {color_.r, color_.g, color_.b, color_.a}
				}
			}
		}
		result := mln_plugin_abi.Evaluation_Result_Pod {
			passes = mln_plugin_abi.RENDER_PASS_TRANSLUCENT,
		}
		result_bytes := mln_plugin_abi.evaluation_result_pod_to_bytes(&result)
		return write_reply_out(out_reply, result_bytes[:], nil)
	}

	// Makes the quad's buffers and mesh of `inst`, and tries the other resource
	// calls once: the first half of `frame_layer_prepare`.
	frame_layer_create_mesh :: proc(plugin: ^Frame_Layer_Plugin, inst: ^Frame_Layer_Instance, resources: u64) {
		host := &plugin.host
		c_ := inst.evaluated_color
		verts := [4][6]f32 {
			{-1.0, -1.0, c_[0], c_[1], c_[2], c_[3]},
			{1.0, -1.0, c_[0], c_[1], c_[2], c_[3]},
			{1.0, 1.0, c_[0], c_[1], c_[2], c_[3]},
			{-1.0, 1.0, c_[0], c_[1], c_[2], c_[3]},
		}
		vertices_req := mln_plugin_abi.Create_Vertices_Req {
			vertex_count = 4,
			stride       = 24,
			dynamic_     = false,
		}
		vb := host_call_expect(
			host,
			.Resources_Create_Vertices,
			resources,
			wire_bytes(&vertices_req),
			slice.to_bytes(verts[:]), // little-endian, as every macOS target is
			"create vertices",
		)
		vb_handle := expect_u64(vb, "vb handle")
		inst.vertices = vb_handle

		quad_indices := [6]u16{0, 1, 2, 0, 2, 3}
		index_bytes := mln_plugin_abi.encode_u16_slice(quad_indices[:], context.temp_allocator)
		ib := host_call_expect(host, .Resources_Create_Indexes, resources, nil, index_bytes[:], "create indices")
		ib_handle := expect_u64(ib, "ib handle")
		inst.indices = ib_handle

		// Smoke-test QuadIndexes + CreateTarget + TargetHolds + Release.
		quad_req := mln_plugin_abi.U32_Req {
			value = 1,
		}
		qb := host_call_expect(host, .Resources_Quad_Indexes, resources, wire_bytes(&quad_req), nil, "quad indexes")
		qh := expect_u64(qb, "quad handle")
		_, _, _ = host_call(host, .Index_Buffer_Release, qh, nil, nil)

		target_req := mln_plugin_abi.Create_Target_Req {
			width = 8,
			height = 8,
			channel_type = .Unsigned_Byte,
			clear_color = {r = 0.0, g = 0.0, b = 0.0, a = 0.0},
		}
		tb := host_call_expect(
			host,
			.Resources_Create_Target,
			resources,
			wire_bytes(&target_req),
			nil,
			"create target",
		)
		th := expect_u64(tb, "target handle")
		handle_req := mln_plugin_abi.Handle_Req {
			handle = th,
		}
		holds_bytes := host_call_expect(
			host,
			.Resources_Target_Holds,
			resources,
			wire_bytes(&handle_req),
			nil,
			"target holds",
		)
		holds := expect_wire(mln_plugin_abi.Bool_Reply, holds_bytes, "decode holds")
		assert(!holds.value, "freshly created target has not been drawn into yet")
		_, _, _ = host_call(host, .Target_Release, th, nil, nil)

		mesh_desc := mln_plugin_abi.Wire_Mesh_Desc {
			program_handle = plugin.program,
			projection_variant = .Mercator,
			paint_attributes_handle = nil,
			color_mode = .Alpha_Blended,
			cull_face_mode = {enabled = false, side = .Back, winding = .Ccw},
			draw_mode = mln_plugin_abi.Wire_Draw_Mode_Triangles{},
			vertex_bindings = list_of(
				[]mln_plugin_abi.Wire_Vertex_Binding {
					{
						buffer_handle = vb_handle,
						stride = 24,
						first_vertex = 0,
						attributes = list_of(
							[]mln_plugin_abi.Wire_Vertex_Attribute {
								{name = "pos", format = .Float2, offset = 0},
								{name = "color", format = .Float4, offset = 8},
							},
						),
					},
				},
			),
			vertex_count = 4,
			indexes_handle = ib_handle,
			ranges = list_of(
				[]mln_plugin_abi.Wire_Draw_Range {
					{first_index = 0, index_count = 6, base_vertex = 0, first_instance = 0, instance_count = 1},
				},
			),
		}
		mesh_bytes := host_call_expect(
			host,
			.Resources_Create_Mesh,
			resources,
			wire_bytes(&mesh_desc),
			nil,
			"create mesh",
		)
		mesh_info := expect_wire(mln_plugin_abi.Mesh_Info_Reply, mesh_bytes, "decode mesh info")
		inst.mesh = mesh_info.handle
	}

	// Answers `.Layer_Prepare`.
	frame_layer_prepare :: proc(plugin: ^Frame_Layer_Plugin, handle: u64, request: []u8) -> mln_plugin_abi.Status {
		req, err := mln_plugin_abi.layer_prepare_req_pod_from_bytes(request)
		fmt.assertf(err == nil, "prepare req: %v", err)
		info_bytes := host_call_expect(&plugin.host, .Prepare_Cx_Info, req.prepare_cx, nil, nil, "prepare_cx info")
		info := expect_wire(mln_plugin_abi.Prepare_Cx_Info_Reply, info_bytes, "decode prepare info")
		resources := info.resources_handle

		// Verify SharedTargetInfo sees the shared target declared by the style.
		name_req := mln_plugin_abi.Name_Req {
			name = "scratch",
		}
		st_bytes := host_call_expect(
			&plugin.host,
			.Prepare_Cx_Shared_Target_Info,
			req.prepare_cx,
			wire_bytes(&name_req),
			nil,
			"shared target info",
		)
		st := expect_wire(Maybe(mln_plugin_abi.Wire_Shared_Target_Info), st_bytes, "decode shared target info")
		assert(st != nil)

		mesh: u64
		frames := &frame_instances
		if sync.guard(&frames.mutex) {
			inst, live := &frames.instances[slot_index(handle)].?
			assert(live, "live instance")
			if inst.mesh == nil {
				frame_layer_create_mesh(plugin, inst, resources)
			}
			mesh = inst.mesh.?
		}

		draw_req := mln_plugin_abi.Draws_Push_Req {
			target_handle = nil,
			mesh_handle = mesh,
			tile = nil,
			options = {order = 0, opaque = false, depth = mln_plugin_abi.Wire_Depth_Mode_Off{}, clip = false},
		}
		host_call_expect(&plugin.host, .Draws_Push, req.draws, wire_bytes(&draw_req), nil, "draws push")
		return .Ok
	}

	frame_layer_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		handle: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		plugin := (^Frame_Layer_Plugin)(plugin_data)
		req_bytes := view_bytes(request)
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Ok
		}
		frames := &frame_instances
		#partial switch op {
		case .Layer_Create_Instance:
			req, err := mln_plugin_abi.layer_create_instance_req_pod_from_bytes(req_bytes)
			fmt.assertf(err == nil, "create instance req: %v", err)
			id_bytes := host_call_expect(
				&plugin.host,
				.Evaluated_Layer_Id,
				req.evaluated,
				nil,
				nil,
				"evaluated layer id",
			)
			id := expect_wire(mln_plugin_abi.String_Reply, id_bytes, "decode id")
			fmt.assertf(id.value == "plugin-quad", "the layer's id is %q", id.value)

			sync.mutex_lock(&frames.mutex)
			defer sync.mutex_unlock(&frames.mutex)
			append(&frames.instances, Frame_Layer_Instance{evaluated_color = {0.0, 1.0, 0.0, 1.0}})
			instance := mln_plugin_abi.encode_u64(u64(len(frames.instances)))
			return write_reply_out(out_reply, instance[:], nil)
		case .Layer_Destroy_Instance:
			sync.mutex_lock(&frames.mutex)
			defer sync.mutex_unlock(&frames.mutex)
			if index := slot_index(handle); index < len(frames.instances) {
				frames.instances[index] = nil
			}
		case .Layer_Evaluate:
			return frame_layer_evaluate(plugin, handle, req_bytes, out_reply)
		case .Layer_Prepare:
			return frame_layer_prepare(plugin, handle, req_bytes)
		case .Layer_Hit_Frame:
			req, err := mln_plugin_abi.layer_hit_frame_req_pod_from_bytes(req_bytes)
			fmt.assertf(err == nil, "hit frame req: %v", err)
			shared_store(plugin.hit_frame_called, true)
			feature := `{"type":"Feature","id":42,"geometry":{"type":"Point","coordinates":[0.0,0.0]},"properties":{"tag":"frame-hit"}}`
			host_call_expect(
				&plugin.host,
				.Frame_Query_Cx_Push_Feature_Json,
				req.frame_query_cx,
				nil,
				transmute([]u8)feature,
				"push frame feature",
			)
		}
		return .Ok
	}

	Frame_Layer_Entry_Ctx :: struct {
		member_eval_seen: ^Locked(Maybe(f32)), // Strong.
		hit_frame_called: ^Shared(bool), // Strong.
	}

	frame_layer_entry_ctx_destroy :: proc(self: ^Frame_Layer_Entry_Ctx) {
		support.arc_release(self.member_eval_seen)
		support.arc_release(self.hit_frame_called)
		self^ = {}
	}

	frame_layer_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)^
		ctx := (^Frame_Layer_Entry_Ctx)(user_data)

		// 1. Create the shader program.
		prog_desc := quad_program_desc("test.solid-quad")
		prog_reply := host_call_expect(&raw_host, .Program_Create, 0, json_bytes(&prog_desc), nil, "create program")
		program := expect_u64(prog_reply, "program handle")
		assert(program != 0)

		// 2. Register style extension member `test:weight`.
		member_desc := mln_plugin_abi.Member_Desc_Json {
			name  = "test:weight",
			place = .Layer,
		}
		member_host := new_clone(raw_host)
		member_cbs := callbacks_of(member_invoke, member_host, release_host_slot)
		host_call_expect(
			&raw_host,
			.Register_Member,
			0,
			json_bytes(&member_desc),
			register_callbacks_payload(&member_cbs),
			"register member",
		)

		// 3. Register frame layer type `test.frame-quad` with a color paint property.
		layer_desc := mln_plugin_abi.Layer_Desc_Json {
			name       = "test.frame-quad",
			input      = .Frame,
			properties = list_of(
				[]mln_plugin_abi.Property_Desc_Json {
					{
						name = "quad-color",
						scope = .Paint,
						data_driven = false,
						paint_lays_out = false,
						default = mln_plugin_abi.Property_Default_Json_Color {
							r = 0.0,
							g = 1.0,
							b = 0.0,
							a = 1.0,
							none = false,
						},
						transitions = false,
					},
				},
			),
		}
		layer_state := new_clone(
			Frame_Layer_Plugin {
				host = raw_host,
				program = program,
				member_eval_seen = support.arc_clone(ctx.member_eval_seen),
				hit_frame_called = support.arc_clone(ctx.hit_frame_called),
			},
		)
		layer_cbs := callbacks_of(frame_layer_invoke, layer_state, release_frame_layer_plugin)
		host_call_expect(
			&raw_host,
			.Register_Layer,
			0,
			json_bytes(&layer_desc),
			register_callbacks_payload(&layer_cbs),
			"register frame layer",
		)

		// Duplicate layer registration must return ALREADY_EXISTS.
		dup_cbs := callbacks_of(frame_layer_invoke, nil, nil)
		_, status_, message_ := host_call(
			&raw_host,
			.Register_Layer,
			0,
			json_bytes(&layer_desc),
			register_callbacks_payload(&dup_cbs),
		)
		fmt.assertf(status_ == .Already_Exists, "duplicate layer must fail: (%d, %q)", status_, message_)

		return .OK
	}

	@(test)
	plugin_host__tests__frame_layer_renders_with_program_member_target_and_hit_frame :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) {
			return
		}
		defer {
			frames, members := &frame_instances, &member_values
			if sync.guard(&frames.mutex) {
				delete(frames.instances)
				frames.instances = nil
			}
			if sync.guard(&members.mutex) {
				delete(members.values)
				members.values = nil
			}
		}
		ctx := Frame_Layer_Entry_Ctx {
			member_eval_seen = locked_create(Maybe(f32)),
			hit_frame_called = shared_create(false),
		}
		defer frame_layer_entry_ctx_destroy(&ctx)

		builder := new_builder()
		testing.expect_value(t, _export_mln_registry_builder_enable_experimental_style(builder, nil), mln_status.OK)
		testing.expect_value(t, load_entry(builder, frame_layer_entry, &ctx), mln_status.OK)
		registry, runtime_ := build_runtime(builder)

		map_ := create_map_of(runtime_)
		set_style(
			map_,
			`{
            "version": 8,
            "sources": {},
            "org.maplibre.mlnrs:targets": [{"id":"scratch"}],
            "layers": [
                {"id": "bg", "type": "background", "paint": {"background-color": "red"}},
                {"id": "plugin-quad", "type": "test.frame-quad", "test:weight": ["+", 2, 3], "paint": {"quad-color": "rgb(0, 255, 0)"}}
            ]
        }`,
		)
		attach_offscreen(map_, 16, 16)
		render_once(map_, 1)

		seen, ok := locked_get(ctx.member_eval_seen).?
		testing.expect(t, ok && seen == 5.0, "compiled member expression should evaluate to 5.0")
		expect_pixel(t, map_, {0, 255, 0, 255}, "plugin quad should paint green over red background")

		// Verify `hit_frame` via `mln_map_query_rendered_features`.
		completion, receiver := channel_completion(Feature_Count, send_count)
		defer support.receiver_destroy(&receiver)
		query_geom := mln_rendered_query_geometry {
			size = size_of(mln_rendered_query_geometry),
			type = .POINT,
			data = {point = {x = 8.0, y = 8.0}},
		}
		qstatus := _export_mln_map_query_rendered_features(map_, &query_geom, nil, &completion, nil)
		testing.expect_value(t, qstatus, mln_status.OK)
		counted, received := support.receiver_recv(receiver)
		testing.expect(t, received, "query completion")
		testing.expect_value(t, counted.status, mln_status.OK)
		testing.expect(t, shared_load(ctx.hit_frame_called), "hit_frame should have been invoked")
		testing.expect(t, counted.count >= 1, "expected at least one queried feature from hit_frame")

		release_map(map_)
		release(runtime_)
		tests_dispose(registry)
	}

	// 5. Lend + AfterGpu (Completed on teardown & ContextLost on abandon)

	Lend_Plugin_State :: struct {
		host:       mln_plugin_abi.Plugin_Host,
		lend_calls: ^Shared(u32), // Strong.
		gpu_ends:   ^Gpu_End_Log, // Strong.
	}

	lend_plugin_state_destroy :: proc(self: ^Lend_Plugin_State) {
		support.arc_release(self.lend_calls)
		support.arc_release(self.gpu_ends)
		self^ = {}
	}

	release_lend_state :: proc "c" (ptr: rawptr) {
		context = library_context()
		if ptr == nil {
			return
		}
		// Boxed in `lend_entry`.
		state := (^Lend_Plugin_State)(ptr)
		lend_plugin_state_destroy(state)
		free(state)
	}

	// `plugin_data` is a boxed strong `^Gpu_End_Log`.
	gpu_end_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		handle: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		_: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		fmt.assertf(known && op == .Gpu_End, "opcode %d", opcode)
		fmt.assertf(handle == 777, "handle %d", handle)
		end, err := mln_plugin_abi.gpu_end_pod_from_bytes(view_bytes(request))
		fmt.assertf(err == nil, "decode gpu end: %v", err)
		log := (^^Gpu_End_Log)(plugin_data)^
		sync.mutex_lock(&log.mutex)
		defer sync.mutex_unlock(&log.mutex)
		append(&log.value, end)
		return .Ok
	}

	release_gpu_end_log :: proc "c" (ptr: rawptr) {
		context = library_context()
		if ptr == nil {
			return
		}
		// A boxed strong `^Gpu_End_Log`.
		log := (^^Gpu_End_Log)(ptr)
		support.arc_release(log^)
		free(log)
	}

	lend_layer_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		_: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		state := (^Lend_Plugin_State)(plugin_data)
		req_bytes := view_bytes(request)
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Ok
		}
		#partial switch op {
		case .Layer_Create_Instance:
			return write_instance(out_reply)
		case .Layer_Evaluate:
			return write_translucent(out_reply)
		case .Layer_Prepare:
			lend_draws(&state.host, req_bytes)
		case .Layer_Lend:
			params, err := mln_plugin_abi.lend_parameters_pod_from_bytes(req_bytes, context.temp_allocator)
			fmt.assertf(err == nil, "decode lend parameters: %v", err)
			shared_add(state.lend_calls, 1)
			assert(params.after_gpu != 0)

			cloned_bytes := host_call_expect(
				&state.host,
				.After_Gpu_Clone,
				params.after_gpu,
				nil,
				nil,
				"after_gpu clone",
			)
			cloned := expect_u64(cloned_bytes, "cloned handle")
			push_gpu_end(&state.host, cloned, state.gpu_ends)
			host_call_expect(&state.host, .After_Gpu_Release, cloned, nil, nil, "after_gpu release")
		}
		return .Ok
	}

	// Replies the instance handle 1.
	write_instance :: proc(out_reply: ^mln_plugin_abi.Reply_Writer) -> mln_plugin_abi.Status {
		instance := mln_plugin_abi.encode_u64(1)
		return write_reply_out(out_reply, instance[:], nil)
	}

	// Replies an evaluation that draws in the translucent pass.
	write_translucent :: proc(out_reply: ^mln_plugin_abi.Reply_Writer) -> mln_plugin_abi.Status {
		result := mln_plugin_abi.Evaluation_Result_Pod {
			passes = mln_plugin_abi.RENDER_PASS_TRANSLUCENT,
		}
		result_bytes := mln_plugin_abi.evaluation_result_pod_to_bytes(&result)
		return write_reply_out(out_reply, result_bytes[:], nil)
	}

	// Answers the `.Layer_Prepare` of `request` with a lend in the pass.
	lend_draws :: proc(host: ^mln_plugin_abi.Plugin_Host, request: []u8) {
		req, err := mln_plugin_abi.layer_prepare_req_pod_from_bytes(request)
		fmt.assertf(err == nil, "prepare req: %v", err)
		at := mln_plugin_abi.lend_at_pod_to_bytes(.Pass)
		host_call_expect(host, .Draws_Lend, req.draws, at[:], nil, "draws lend")
	}

	// Pushes a `gpu_end_invoke` that logs to `gpu_ends` on `after_gpu`.
	push_gpu_end :: proc(host: ^mln_plugin_abi.Plugin_Host, after_gpu: u64, gpu_ends: ^Gpu_End_Log) {
		log_box := new_clone(support.arc_clone(gpu_ends))
		cbs := callbacks_of(gpu_end_invoke, log_box, release_gpu_end_log)
		guest_handle := mln_plugin_abi.encode_u64(777)
		host_call_expect(
			host,
			.After_Gpu_Push,
			after_gpu,
			guest_handle[:],
			register_callbacks_payload(&cbs),
			"after_gpu push",
		)
	}

	Lend_Entry_Ctx :: struct {
		lend_calls: ^Shared(u32), // Strong.
		gpu_ends:   ^Gpu_End_Log, // Strong.
	}

	lend_entry_ctx_destroy :: proc(self: ^Lend_Entry_Ctx) {
		support.arc_release(self.lend_calls)
		support.arc_release(self.gpu_ends)
		self^ = {}
	}

	lend_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)^
		ctx := (^Lend_Entry_Ctx)(user_data)
		desc := mln_plugin_abi.Layer_Desc_Json {
			name  = "test.lend-after-gpu",
			input = .Frame,
		}
		state := new_clone(
			Lend_Plugin_State {
				host = raw_host,
				lend_calls = support.arc_clone(ctx.lend_calls),
				gpu_ends = support.arc_clone(ctx.gpu_ends),
			},
		)
		cbs := callbacks_of(lend_layer_invoke, state, release_lend_state)
		host_call_expect(
			&raw_host,
			.Register_Layer,
			0,
			json_bytes(&desc),
			register_callbacks_payload(&cbs),
			"register lend layer",
		)
		return .OK
	}

	@(test)
	plugin_host__tests__lend_and_after_gpu_report_completed_and_context_lost :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) {
			return
		}
		for abandon in ([2]bool{false, true}) {
			ctx := Lend_Entry_Ctx {
				lend_calls = shared_create(u32(0)),
				gpu_ends   = gpu_end_log_create(),
			}
			defer lend_entry_ctx_destroy(&ctx)

			builder := new_builder()
			testing.expect_value(t, load_entry(builder, lend_entry, &ctx), mln_status.OK)
			registry, runtime_ := build_runtime(builder)

			map_ := create_map_of(runtime_)
			set_style(
				map_,
				`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background"},{"id":"lend","type":"test.lend-after-gpu"}]}`,
			)
			attach_offscreen(map_, 16, 16)
			render_once(map_, 1)
			testing.expect(t, shared_load(ctx.lend_calls) >= 1, "lend callback should have run")

			if abandon {
				result := sized(mln_render_abandon_result)
				status_ := _export_mln_map_abandon_target(map_, false, &result, nil)
				testing.expect_value(t, status_, mln_status.OK)
			}

			release_map(map_)
			release(runtime_)
			tests_dispose(registry)

			ends := gpu_end_log_ends(ctx.gpu_ends)
			testing.expectf(t, len(ends) != 0, "after_gpu callback should have fired (abandon=%v)", abandon)
			if abandon {
				testing.expectf(
					t,
					slice.contains(ends, mln_plugin_abi.Gpu_End_Pod.Context_Lost) ||
					slice.contains(ends, mln_plugin_abi.Gpu_End_Pod.Completed),
					"%v",
					ends,
				)
			} else {
				for end in ends {
					testing.expectf(t, end == .Completed, "%v", ends)
				}
			}
		}
	}

	// 6. Failed create_instance degrades gracefully without panicking

	failing_create_instance_invoke :: proc "c" (
		_: rawptr,
		opcode: u32,
		_: u64,
		_: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		_: ^mln_plugin_abi.Reply_Writer,
		out_diagnostic: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		if op, known := mln_plugin_abi.guest_op_from_u32(opcode); known && op == .Layer_Create_Instance {
			write_diag(out_diagnostic, "instance creation failed")
			return .Native_Error
		}
		return .Ok
	}

	failing_instance_entry :: proc "c" (
		host: ^mln_plugin_host,
		_: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		desc := mln_plugin_abi.Layer_Desc_Json {
			name  = "test.failing-instance",
			input = .Frame,
		}
		cbs := callbacks_of(failing_create_instance_invoke, nil, nil)
		host_call_expect(
			raw_host,
			.Register_Layer,
			0,
			json_bytes(&desc),
			register_callbacks_payload(&cbs),
			"register failing-instance layer",
		)
		return .OK
	}

	@(test)
	plugin_host__tests__failed_create_instance_falls_back_cleanly :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) {
			return
		}
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, failing_instance_entry, nil), mln_status.OK)
		registry, runtime_ := build_runtime(builder)

		map_ := create_map_of(runtime_)
		set_style(
			map_,
			`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"red"}},{"id":"broken","type":"test.failing-instance"}]}`,
		)
		attach_offscreen(map_, 16, 16)
		render_once(map_, 1)

		expected: [4]u8 = {255, 0, 0, 255} when FEATURE_LAYER_BACKGROUND else {0, 0, 0, 0}
		expect_pixel(t, map_, expected)

		release_map(map_)
		release(runtime_)
		tests_dispose(registry)
	}

	// 7. Call-frame isolation, transactional rollback, reply-writer failure, and
	//    cross-thread AfterGpu handles

	@(test)
	plugin_host__tests__nested_call_scope_cannot_access_outer_borrowed_handles_or_registration :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		registration_is_ok :: proc() -> bool {
			_, _, err := registration_scope()
			return err == nil
		}
		is_borrowed :: proc(handle: u64) -> bool {
			_, ok := lookup_borrowed(handle)
			return ok
		}

		builder := mln_engine.registry_builder_make()
		defer mln_engine.registry_builder_destroy(&builder)
		staged := staged_load_make()
		defer staged_load_destroy(&staged)
		reg_scope := call_scope_enter_registration(&builder, &staged)
		defer call_scope_destroy(&reg_scope)
		testing.expect(t, registration_is_ok())

		dummy: u8
		outer_handle := call_scope_register(&reg_scope, (^mln_engine.View)(&dummy))
		testing.expect(t, is_borrowed(outer_handle))

		{
			inner_scope := call_scope_enter()
			defer call_scope_destroy(&inner_scope)
			testing.expect(
				t,
				!is_borrowed(outer_handle),
				"nested call frame must not resolve outer frame's borrowed handle",
			)
			testing.expect(t, !registration_is_ok(), "nested call frame must not access outer registration scope")
			inner_handle := call_scope_register(&inner_scope, (^mln_engine.View)(&dummy))
			testing.expect(t, is_borrowed(inner_handle))
		}

		// Outer frame is restored once the nested frame exits.
		testing.expect(t, is_borrowed(outer_handle))
		testing.expect(t, registration_is_ok())
	}

	Rollback_Ctx :: struct {
		fail_after_registering: bool,
		releases:               ^Shared(u32), // Strong.
	}

	rollback_ctx_destroy :: proc(self: ^Rollback_Ctx) {
		support.arc_release(self.releases)
		self^ = {}
	}

	rollback_noop_invoke :: proc "c" (
		_: rawptr,
		_: u32,
		_: u64,
		_: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		_: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		return .Ok
	}

	// `user_data` is from `counter_slot_create`.
	rollback_release_counter :: proc "c" (user_data: rawptr) {
		context = library_context()
		counter := (^^Shared(u32))(user_data)
		shared_add(counter^, 1)
		counter_slot_free(counter)
	}

	// The user data of `rollback_release_counter`.
	counter_slot_create :: proc(counter: ^Shared(u32)) -> ^^Shared(u32) {
		return new_clone(support.arc_clone(counter), support.process_allocator())
	}

	counter_slot_free :: proc(box: ^^Shared(u32)) {
		support.arc_release(box^)
		free(box, support.process_allocator())
	}

	// An expression function of no parameters whose result is a number. In temp
	// memory.
	nullary_expr_desc :: proc(
		name: string,
		capabilities: []mln_plugin_abi.Expr_Capability_Json,
	) -> mln_plugin_abi.Expr_Function_Desc_Json {
		return mln_plugin_abi.Expr_Function_Desc_Json {
			name = name,
			overloads = list_of(
				[]mln_plugin_abi.Expr_Overload_Desc_Json {
					{
						result = mln_plugin_abi.Expr_Type_Json_Number{},
						params = list_of([]mln_plugin_abi.Expr_Type_Json{}),
						capabilities = list_of(capabilities),
					},
				},
			),
		}
	}

	rollback_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		out_diagnostic: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		ctx := (^Rollback_Ctx)(user_data)

		stage :: proc(
			host: ^mln_plugin_abi.Plugin_Host,
			ctx: ^Rollback_Ctx,
			op: mln_plugin_abi.Host_Op,
			desc: []u8,
			what: string,
		) {
			cbs := callbacks_of(rollback_noop_invoke, counter_slot_create(ctx.releases), rollback_release_counter)
			host_call_expect(host, op, 0, desc, register_callbacks_payload(&cbs), what)
		}

		layer_desc := mln_plugin_abi.Layer_Desc_Json {
			name  = "test.staged-rollback-layer",
			input = .Frame,
		}
		stage(raw_host, ctx, .Register_Layer, json_bytes(&layer_desc), "stage layer")

		expr_desc := nullary_expr_desc("test.staged-rollback-fn", nil)
		stage(raw_host, ctx, .Register_Expression, json_bytes(&expr_desc), "stage expression")

		proj_desc := mln_plugin_abi.Projection_Desc_Json {
			name = "test:staged-rollback-crs",
			tile_matrix_set = {origin = {x = -180.0, y = 90.0}, extent_at_zoom0 = 360.0},
			valid_bounds = nil,
			latitude_range = {-90.0, 90.0},
			meters_per_unit = 1.0,
			wraps = false,
			distance_metric = mln_plugin_abi.Distance_Metric_Json_Planar{},
		}
		stage(raw_host, ctx, .Register_Projection, json_bytes(&proj_desc), "stage projection")
		sprite_type := "test-sprite"
		stage(raw_host, ctx, .Register_Sprite, transmute([]u8)sprite_type, "stage sprite")

		member_desc := mln_plugin_abi.Member_Desc_Json {
			name  = "test:staged-rollback-member",
			place = .Root,
		}
		stage(raw_host, ctx, .Register_Member, json_bytes(&member_desc), "stage member")

		if ctx.fail_after_registering {
			write_diag((^mln_plugin_abi.Diagnostic)(out_diagnostic), "intentional entry failure after staging")
			return .NATIVE_ERROR
		}
		return .OK
	}

	@(test)
	plugin_host__tests__failed_plugin_entry_rolls_back_staged_registrations_and_allows_retry :: proc(t: ^testing.T) {
		testkit.begin(t)
		builder := new_builder()
		fail_ctx := Rollback_Ctx {
			fail_after_registering = true,
			releases               = shared_create(u32(0)),
		}
		defer rollback_ctx_destroy(&fail_ctx)
		testing.expect_value(t, load_entry(builder, rollback_entry, &fail_ctx), mln_status.NATIVE_ERROR)
		testing.expectf(
			t,
			shared_load(fail_ctx.releases) == 5,
			"all staged registrations must release their user_data on rollback, not %d",
			shared_load(fail_ctx.releases),
		)

		// Retry registering the exact same names must succeed with no collisions.
		retry_ctx := Rollback_Ctx {
			fail_after_registering = false,
			releases               = shared_create(u32(0)),
		}
		defer rollback_ctx_destroy(&retry_ctx)
		testing.expect_value(t, load_entry(builder, rollback_entry, &retry_ctx), mln_status.OK)
		testing.expect_value(t, shared_load(retry_ctx.releases), 0)

		registry := mln_registry(NULL)
		testing.expect_value(t, _export_mln_registry_builder_build(builder, &registry, nil), mln_status.OK)
		tests_dispose(builder)
		tests_dispose(registry)
		testing.expectf(
			t,
			shared_load(retry_ctx.releases) == 5,
			"committed registrations must release their user_data when the registry drops, not %d",
			shared_load(retry_ctx.releases),
		)
	}

	// What a guest's sprite type answers each call with.
	Sprite_Guest :: struct {
		reply:    string,
		payload:  []u8,
		last_op:  mln_plugin_abi.Guest_Op,
		last_id:  u64,
		request:  [dynamic]u8, // Owned.
		released: int,
	}

	sprite_guest_invoke :: proc "c" (
		user_data: rawptr,
		opcode: u32,
		handle: u64,
		req: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		guest := (^Sprite_Guest)(user_data)
		guest.last_op, guest.last_id = mln_plugin_abi.Guest_Op(opcode), handle
		clear(&guest.request)
		append(&guest.request, ..([^]u8)(req.data)[:req.size])
		return write_reply_out(out_reply, transmute([]u8)guest.reply, guest.payload)
	}

	sprite_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		cbs := callbacks_of(
			sprite_guest_invoke,
			user_data,
			proc "c" (user_data: rawptr) {(^Sprite_Guest)(user_data).released += 1},
		)
		payload := register_callbacks_payload(&cbs)
		name := "test.sprite"
		host_call_expect(raw_host, .Register_Sprite, 0, transmute([]u8)name, payload, "register sprite")
		for c in ([?]struct {
				name:    string,
				status:  mln_plugin_abi.Status,
				message: string,
			}{{name, .Already_Exists, "sprite type 'test.sprite' already registered"}, {"font", .Invalid_Argument, "invalid sprite type name"}, {"\xff", .Invalid_Argument, "invalid sprite type"}}) {
			_, status_, message_ := host_call(raw_host, .Register_Sprite, 0, transmute([]u8)c.name, payload)
			fmt.assertf(status_ == c.status && message_ == c.message, "%q: (%v, %q)", c.name, status_, message_)
		}
		return .OK
	}

	@(test)
	port__plugin_host__a_sprite_type_answers_over_the_abi_within_limits :: proc(t: ^testing.T) {
		testkit.begin(t)
		guest := Sprite_Guest {
			request = make([dynamic]u8, support.process_allocator()),
		}
		defer delete(guest.request)
		defer testing.expect_value(t, guest.released, 1)
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, sprite_entry, &guest), mln_status.OK)
		registry := mln_registry(NULL)
		testing.expect_value(t, _export_mln_registry_builder_build(builder, &registry, nil), mln_status.OK)
		tests_dispose(builder)
		defer tests_dispose(registry)
		extracted, resolved := extract_registry(u64(registry))
		assert(resolved)
		defer extracted_registry_destroy(&extracted)
		engine_registry := extracted_registry_registry(&extracted)
		defer support.arc_release(engine_registry)
		provider := mln_engine.registry_sprite_type(engine_registry, "test.sprite")

		expect_sprite_error :: proc(t: ^testing.T, err: mln_plugin.Error, message: string, loc := #caller_location) {
			testing.expectf(t, err != nil && err.message == message, "%v, not %s", err, message, loc = loc)
		}

		// A worker's.
		request := mln_plugin.Sprite_Request {
			name    = "a",
			options = `{"b":1}`,
			density = 2,
		}
		guest.reply = `{"width":1,"height":2,"pixel_ratio":2,"sdf":false,"render":true}`
		recipe := [?]u8{7, 8, 9}
		guest.payload = recipe[:]
		prepared, err := provider->prepare(&request, context.allocator)
		testing.expect(t, err == nil)
		defer mln_plugin.prepared_sprite_destroy(&prepared)
		testing.expect_value(
			t,
			string(guest.request[:]),
			`{"name":"a","options":"{\"b\":1}","density":2.0,"file":false}`,
		)
		info := mln_plugin.Style_Image_Info{1, 2, 2, false}
		render, is_render := prepared.(mln_plugin.Prepared_Sprite_Render)
		testing.expect(t, is_render && render.info == info && slice.equal(render.recipe, recipe[:]))
		large := make([]u8, 64 * 1024 * 1024 + 1)
		defer delete(large)
		guest.payload = large
		_, err = provider->prepare(&request, context.allocator)
		expect_sprite_error(t, err, "sprite payload too large")
		guest.reply = "{}"
		_, err = provider->prepare(&request, context.allocator)
		testing.expect(t, err != nil)

		// The render thread's. A handle and a delay are 8 bytes.
		guest.payload = nil
		guest.reply = "\x00\x00\x00\x00\x00\x00\x00\x00"
		_, err = provider->create(info, recipe[:], context.allocator)
		expect_sprite_error(t, err, "null sprite instance")
		guest.reply = "\x05\x00\x00\x00\x00\x00\x00\x00"
		renderer: ^mln_engine.Sprite_Renderer
		renderer, err = provider->create(info, recipe[:], context.allocator)
		if !testing.expect(t, err == nil) {
			return
		}
		frame := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
		guest.payload = frame[:]
		result: mln_engine.Sprite_Result
		result, err = renderer->render(nil, nil, nil, context.allocator)
		testing.expect(t, err == nil)
		testing.expect_value(t, guest.last_op, mln_plugin_abi.Guest_Op.Sprite_Render)
		testing.expect_value(t, guest.last_id, 5)
		testing.expect_value(t, result.delay_ns, 5)
		pixels := result.pixels.? or_else nil
		testing.expect(t, slice.equal(pixels, frame[:]))
		delete(pixels)
		guest.payload = frame[:7]
		_, err = renderer->render(3, nil, nil, context.allocator)
		expect_sprite_error(t, err, "invalid sprite frame size")
		renderer->destroy()
		testing.expect_value(t, guest.last_op, mln_plugin_abi.Guest_Op.Sprite_Destroy_Instance)
		testing.expect_value(t, guest.last_id, 5)
	}

	Layout_Transitions_Ctx :: struct {
		statuses: [dynamic]mln_plugin_abi.Status, // Owned.
		messages: [dynamic]string, // Owned, from the array's allocator.
	}

	// Registers a layer with a float layout property for each `transitions` in
	// the JSON descriptor: unset, false and true.
	layout_transitions_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		results := (^Layout_Transitions_Ctx)(user_data)
		cases := [?]struct {
			name:        string,
			transitions: Maybe(bool),
		}{{"test.unset", nil}, {"test.false", false}, {"test.true", true}}
		for c in cases {
			desc := mln_plugin_abi.Layer_Desc_Json {
				name       = c.name,
				properties = list_of(
					[]mln_plugin_abi.Property_Desc_Json {
						{
							name = "size",
							scope = .Layout,
							default = mln_plugin_abi.Property_Default_Json_Float{value = 1.0},
							transitions = c.transitions,
						},
					},
				),
			}
			cbs := callbacks_of(rollback_noop_invoke, nil, nil)
			_, status_, message_ := host_call(
				raw_host,
				.Register_Layer,
				0,
				json_bytes(&desc),
				register_callbacks_payload(&cbs),
			)
			append(&results.statuses, status_)
			append(&results.messages, strings.clone(message_, results.messages.allocator))
		}
		return .OK
	}

	@(test)
	plugin_host__tests__layout_property_that_asks_for_transitions_is_rejected :: proc(t: ^testing.T) {
		testkit.begin(t)
		results := Layout_Transitions_Ctx{make([dynamic]mln_plugin_abi.Status), make([dynamic]string)}
		defer {
			delete(results.statuses)
			for message_ in results.messages {
				delete(message_)
			}
			delete(results.messages)
		}
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, layout_transitions_entry, &results), mln_status.OK)
		tests_dispose(builder)

		if !testing.expect_value(t, len(results.statuses), 3) {
			return
		}
		testing.expect_value(t, results.statuses[0], mln_plugin_abi.Status.Ok)
		testing.expect_value(t, results.statuses[1], mln_plugin_abi.Status.Ok)
		testing.expect_value(t, results.statuses[2], mln_plugin_abi.Status.Invalid_Argument)
		testing.expect_value(t, results.messages[2], "property 'size': layout properties do not support transitions")
	}

	failing_reply_writer :: proc "c" (
		_: rawptr,
		_: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
	) -> mln_plugin_abi.Status {
		return .Cancelled
	}

	Failing_Writer_Ctx :: struct {
		failed_release_calls: ^Shared(u32), // Strong.
		retry_release_calls:  ^Shared(u32), // Strong.
	}

	failing_writer_ctx_destroy :: proc(self: ^Failing_Writer_Ctx) {
		support.arc_release(self.failed_release_calls)
		support.arc_release(self.retry_release_calls)
		self^ = {}
	}

	failing_writer_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		ctx := (^Failing_Writer_Ctx)(user_data)
		assert(raw_host.call != nil, "host.call")

		expr_desc := nullary_expr_desc("test.failing-writer-fn", nil)
		desc_bytes := json_bytes(&expr_desc)

		// 1. Registration with a failing ReplyWriter must fail without adopting user_data or staging.
		failed_box := counter_slot_create(ctx.failed_release_calls)
		cbs := callbacks_of(rollback_noop_invoke, failed_box, rollback_release_counter)
		writer := mln_plugin_abi.Reply_Writer {
			context_ = nil,
			write    = failing_reply_writer,
		}
		diag := mln_plugin_abi.DIAGNOSTIC_EMPTY
		status_ := raw_host.call(
			raw_host.context_,
			u32(mln_plugin_abi.Host_Op.Register_Expression),
			0,
			mln_plugin_abi.buffer_view_from_slice(desc_bytes),
			mln_plugin_abi.buffer_view_from_slice(register_callbacks_payload(&cbs)),
			&writer,
			&diag,
		)
		fmt.assertf(status_ == .Cancelled, "the call returned %d", status_)
		assert(
			shared_load(ctx.failed_release_calls) == 0,
			"host must not release user_data when reply delivery failed",
		)
		// The plugin keeps `failed_box`, and frees it at once: a host that adopted it
		// would use it after this.
		counter_slot_free(failed_box)

		// 2. Retrying the exact same name with a succeeding writer must succeed.
		retry_cbs := callbacks_of(
			rollback_noop_invoke,
			counter_slot_create(ctx.retry_release_calls),
			rollback_release_counter,
		)
		host_call_expect(
			raw_host,
			.Register_Expression,
			0,
			desc_bytes,
			register_callbacks_payload(&retry_cbs),
			"retry expression after failed writer",
		)
		return .OK
	}

	@(test)
	plugin_host__tests__failed_reply_writer_leaves_registration_ownership_with_plugin :: proc(t: ^testing.T) {
		testkit.begin(t)
		builder := new_builder()
		ctx := Failing_Writer_Ctx {
			failed_release_calls = shared_create(u32(0)),
			retry_release_calls  = shared_create(u32(0)),
		}
		defer failing_writer_ctx_destroy(&ctx)
		testing.expect_value(t, load_entry(builder, failing_writer_entry, &ctx), mln_status.OK)

		registry := mln_registry(NULL)
		testing.expect_value(t, _export_mln_registry_builder_build(builder, &registry, nil), mln_status.OK)
		tests_dispose(builder)
		tests_dispose(registry)
		testing.expect_value(t, shared_load(ctx.failed_release_calls), 0)
		testing.expect_value(t, shared_load(ctx.retry_release_calls), 1)
	}

	Cross_Thread_After_Gpu_State :: struct {
		host:               mln_plugin_abi.Plugin_Host,
		pushed_from_worker: ^Shared(bool), // Strong.
		gpu_ends:           ^Gpu_End_Log, // Strong.
		cloned_handle:      ^Locked(Maybe(u64)), // Strong.
	}

	cross_thread_after_gpu_state_destroy :: proc(self: ^Cross_Thread_After_Gpu_State) {
		support.arc_release(self.pushed_from_worker)
		support.arc_release(self.gpu_ends)
		support.arc_release(self.cloned_handle)
		self^ = {}
	}

	cross_thread_after_gpu_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		_: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		state := (^Cross_Thread_After_Gpu_State)(plugin_data)
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Invalid_Argument
		}
		#partial switch op {
		case .Layer_Create_Instance:
			return write_instance(out_reply)
		case .Layer_Evaluate:
			return write_translucent(out_reply)
		case .Layer_Prepare:
			lend_draws(&state.host, view_bytes(request))
		case .Layer_Lend:
			params, err := mln_plugin_abi.lend_parameters_pod_from_bytes(view_bytes(request), context.temp_allocator)
			fmt.assertf(err == nil, "lend params: %v", err)
			if sync.atomic_exchange_explicit(&state.pushed_from_worker.value, true, .Acq_Rel) {
				break
			}
			cloned_bytes := host_call_expect(
				&state.host,
				.After_Gpu_Clone,
				params.after_gpu,
				nil,
				nil,
				"clone after_gpu",
			)
			cloned := expect_u64(cloned_bytes, "cloned handle")
			locked_set(state.cloned_handle, cloned)

			// Move the cloned AfterGpu handle to a completely different OS thread,
			// push a callback, and release the handle from that thread.
			Worker :: struct {
				host:     mln_plugin_abi.Plugin_Host,
				gpu_ends: ^Gpu_End_Log, // Borrowed: valid until the thread is joined.
				cloned:   u64,
			}
			captures := Worker{state.host, state.gpu_ends, cloned}
			worker := thread.create_and_start_with_poly_data(&captures, proc(captures: ^Worker) {
					context = library_context()
					defer support.run_thread_destructors()
					defer free_all(context.temp_allocator)
					host := captures.host
					push_gpu_end(&host, captures.cloned, captures.gpu_ends)
					host_call_expect(
						&host,
						.After_Gpu_Release,
						captures.cloned,
						nil,
						nil,
						"cross-thread AfterGpuRelease must succeed",
					)
				}, init_context = context)
			assert(worker != nil, "worker thread start")
			thread.join(worker)
			thread.destroy(worker)
		}
		return .Ok
	}

	release_cross_thread_state :: proc "c" (user_data: rawptr) {
		context = library_context()
		// Boxed in `cross_thread_after_gpu_entry`.
		state := (^Cross_Thread_After_Gpu_State)(user_data)
		cross_thread_after_gpu_state_destroy(state)
		free(state)
	}

	Cross_Thread_Entry_Ctx :: struct {
		pushed_from_worker: ^Shared(bool), // Strong.
		gpu_ends:           ^Gpu_End_Log, // Strong.
		cloned_handle:      ^Locked(Maybe(u64)), // Strong.
	}

	cross_thread_entry_ctx_destroy :: proc(self: ^Cross_Thread_Entry_Ctx) {
		support.arc_release(self.pushed_from_worker)
		support.arc_release(self.gpu_ends)
		support.arc_release(self.cloned_handle)
		self^ = {}
	}

	cross_thread_after_gpu_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)^
		ctx := (^Cross_Thread_Entry_Ctx)(user_data)
		desc := mln_plugin_abi.Layer_Desc_Json {
			name  = "test.cross-thread-after-gpu",
			input = .Frame,
		}
		state := new_clone(
			Cross_Thread_After_Gpu_State {
				host = raw_host,
				pushed_from_worker = support.arc_clone(ctx.pushed_from_worker),
				gpu_ends = support.arc_clone(ctx.gpu_ends),
				cloned_handle = support.arc_clone(ctx.cloned_handle),
			},
		)
		cbs := callbacks_of(cross_thread_after_gpu_invoke, state, release_cross_thread_state)
		host_call_expect(
			&raw_host,
			.Register_Layer,
			0,
			json_bytes(&desc),
			register_callbacks_payload(&cbs),
			"register cross-thread after_gpu layer",
		)
		return .OK
	}

	// Whether the process's tables hold the program `handle`.
	global_has_program :: proc(handle: u64) -> bool {
		handles := global_handles()
		sync.mutex_lock(&handles.mutex)
		defer sync.mutex_unlock(&handles.mutex)
		return owned_handle_map_contains_key(&handles.global_handle_tables.programs, handle)
	}

	@(test)
	plugin_host__tests__cloned_after_gpu_pushes_and_releases_from_another_thread :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) {
			return
		}
		ctx := Cross_Thread_Entry_Ctx {
			pushed_from_worker = shared_create(false),
			gpu_ends           = gpu_end_log_create(),
			cloned_handle      = locked_create(Maybe(u64)),
		}
		defer cross_thread_entry_ctx_destroy(&ctx)

		builder := new_builder()
		testing.expect_value(t, load_entry(builder, cross_thread_after_gpu_entry, &ctx), mln_status.OK)
		registry, runtime_ := build_runtime(builder)

		map_ := create_map_of(runtime_)
		set_style(
			map_,
			`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background"},{"id":"lend","type":"test.cross-thread-after-gpu"}]}`,
		)
		attach_offscreen(map_, 16, 16)
		render_once(map_, 1)

		testing.expect(
			t,
			sync.atomic_load_explicit(&ctx.pushed_from_worker.value, .Acquire),
			"cross-thread worker should have pushed callback",
		)
		handle, recorded := locked_get(ctx.cloned_handle).?
		testing.expect(t, recorded, "cloned handle recorded")
		handles := global_handles()
		if sync.guard(&handles.mutex) {
			testing.expect(
				t,
				!owned_handle_map_contains_key(&handles.global_handle_tables.after_gpus, handle),
				"cross-thread AfterGpuRelease must remove the host entry without leaking",
			)
		}

		release_map(map_)
		release(runtime_)
		tests_dispose(registry)

		ends := gpu_end_log_ends(ctx.gpu_ends)
		testing.expectf(t, len(ends) == 1 && ends[0] == .Completed, "%v", ends)
	}

	// 7. Handle isolation, input validation, lock drop, owner drain

	Handle_Owner_Ctx :: struct {
		shared_program: ^Shared(u64), // Strong.
		saved_host:     ^Locked(Maybe(mln_plugin_abi.Plugin_Host)), // Strong.
	}

	handle_owner_ctx_destroy :: proc(self: ^Handle_Owner_Ctx) {
		support.arc_release(self.shared_program)
		support.arc_release(self.saved_host)
		self^ = {}
	}

	// Takes the host that `saved_host` must hold.
	take_host :: proc(
		saved_host: ^Locked(Maybe(mln_plugin_abi.Plugin_Host)),
		what: string,
		loc := #caller_location,
	) -> mln_plugin_abi.Plugin_Host {
		sync.mutex_lock(&saved_host.mutex)
		defer sync.mutex_unlock(&saved_host.mutex)
		host, ok := saved_host.value.?
		fmt.assertf(ok, "%s", what, loc = loc)
		saved_host.value = nil
		return host
	}

	owner_a_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)^
		ctx := (^Handle_Owner_Ctx)(user_data)
		prog_desc := quad_program_desc("test.owner-isolation-prog")
		reply := host_call_expect(
			&raw_host,
			.Program_Create,
			0,
			json_bytes(&prog_desc),
			nil,
			"owner A creates program",
		)
		shared_store(ctx.shared_program, expect_u64(reply, "program handle"))
		locked_set(ctx.saved_host, raw_host)
		return .OK
	}

	owner_b_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)
		ctx := (^Handle_Owner_Ctx)(user_data)
		foreign_prog := shared_load(ctx.shared_program)
		name_req := mln_plugin_abi.Name_Req {
			name = "missing",
		}
		_, status_, message_ := host_call(raw_host, .Program_Buffer_Id, foreign_prog, wire_bytes(&name_req), nil)
		fmt.assertf(
			status_ == .Invalid_Argument,
			"plugin B must not access plugin A's program handle: (%d, %q)",
			status_,
			message_,
		)
		_, _, _ = host_call(raw_host, .Program_Release, foreign_prog, nil, nil)
		return .OK
	}

	@(test)
	plugin_host__tests__persistent_handles_are_isolated_per_plugin_instance :: proc(t: ^testing.T) {
		testkit.begin(t)
		ctx := Handle_Owner_Ctx {
			shared_program = shared_create(u64(0)),
			saved_host     = locked_create(Maybe(mln_plugin_abi.Plugin_Host)),
		}
		defer handle_owner_ctx_destroy(&ctx)
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, owner_a_entry, &ctx), mln_status.OK)
		testing.expect_value(t, load_entry(builder, owner_b_entry, &ctx), mln_status.OK)
		tests_dispose(builder)

		prog := shared_load(ctx.shared_program)
		testing.expect(t, prog != 0)
		testing.expect(t, global_has_program(prog), "plugin B's rejected release must leave plugin A's handle intact")

		// Owner A can still release its own handle.
		host_a := take_host(ctx.saved_host, "owner A host")
		host_call_expect(&host_a, .Program_Release, prog, nil, nil, "owner A releases its own program")
		testing.expect(t, !global_has_program(prog))
	}

	@(test)
	plugin_host__tests__wire_tile_id_and_color_validation_rejects_malformed_inputs :: proc(t: ^testing.T) {
		testkit.begin(t)
		Wire_Tile_Id :: mln_plugin_abi.Wire_Tile_Id
		Wire_Color :: mln_plugin_abi.Wire_Color

		bad_overscaled := [4]Wire_Tile_Id {
			{overscaled_z = 33, wrap = 0, canonical_z = 33, canonical_x = 0, canonical_y = 0},
			{overscaled_z = 0, wrap = 0, canonical_z = 0, canonical_x = 1, canonical_y = 0},
			{overscaled_z = 2, wrap = 0, canonical_z = 2, canonical_x = 0, canonical_y = 4},
			{overscaled_z = 1, wrap = 0, canonical_z = 2, canonical_x = 0, canonical_y = 0},
		}
		for id in bad_overscaled {
			_, err := overscaled_tile_id(id)
			testing.expectf(t, err != nil, "expected error for %v", id)
		}
		_, deepest_err := overscaled_tile_id(
			Wire_Tile_Id {
				overscaled_z = 32,
				wrap = 0,
				canonical_z = 32,
				canonical_x = max(u32),
				canonical_y = max(u32),
			},
		)
		testing.expect(t, deepest_err == nil)

		bad_unwrapped := [2]Wire_Tile_Id {
			{overscaled_z = 33, wrap = 0, canonical_z = 33, canonical_x = 0, canonical_y = 0},
			{overscaled_z = 1, wrap = 0, canonical_z = 1, canonical_x = 2, canonical_y = 0},
		}
		for id in bad_unwrapped {
			_, err := unwrapped_tile_id(id)
			testing.expectf(t, err != nil, "expected error for %v", id)
		}

		bad_colors := [4]Wire_Color {
			{r = 1.0, g = 0.0, b = 0.0, a = -0.1},
			{r = 1.0, g = 0.0, b = 0.0, a = 1.5},
			{r = 1.0, g = 0.0, b = 0.0, a = math.nan_f32()},
			{r = math.inf_f32(1), g = 0.0, b = 0.0, a = 1.0},
		}
		for color_ in bad_colors {
			_, err := to_color(color_)
			testing.expectf(t, err != nil, "expected error for %v", color_)
		}
		_, wide_err := to_color(Wire_Color{r = 1.5, g = -0.2, b = 0.5, a = 1.0})
		testing.expect(t, wide_err == nil)
		_, clear_err := to_color(Wire_Color{r = 0.0, g = 0.0, b = 0.0, a = 0.0})
		testing.expect(t, clear_err == nil)
	}

	Reentrant_Release_State :: struct {
		host:    mln_plugin_abi.Plugin_Host,
		dropped: ^Shared(bool), // Strong.
	}

	reentrant_release_state_destroy :: proc(self: ^Reentrant_Release_State) {
		support.arc_release(self.dropped)
		self^ = {}
	}

	reentrant_release_callback :: proc "c" (user_data: rawptr) {
		context = library_context()
		// Boxed in `reentrant_release_entry`.
		state := (^Reentrant_Release_State)(user_data)
		// Calling back into `global_handles` while releasing a compiled expression
		// must not deadlock.
		host_call_expect(
			&state.host,
			.Program_Release,
			max(u64) - 1,
			nil,
			nil,
			"reentrant ProgramRelease must not deadlock",
		)
		shared_store(state.dropped, true)
		reentrant_release_state_destroy(state)
		free(state)
	}

	Reentrant_Member_State :: struct {
		host:     mln_plugin_abi.Plugin_Host,
		compiled: ^Shared(u64), // Strong.
	}

	reentrant_member_state_destroy :: proc(self: ^Reentrant_Member_State) {
		support.arc_release(self.compiled)
		self^ = {}
	}

	reentrant_member_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		_: u64,
		request: mln_plugin_abi.Buffer_View,
		payload: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		state := (^Reentrant_Member_State)(plugin_data)
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Invalid_Argument
		}
		#partial switch op {
		case .Member_Parse:
			req, err := mln_plugin_abi.member_parse_req_pod_from_bytes(view_bytes(request))
			fmt.assertf(err == nil, "member parse req: %v", err)
			compile_req := mln_plugin_abi.Expr_Compile_Req {
				kind = .F32,
			}
			reply := host_call_expect(
				&state.host,
				.Expr_Compile,
				req.compile_cx,
				wire_bytes(&compile_req),
				view_bytes(payload),
				"compile reentrant expression",
			)
			shared_store(state.compiled, expect_u64(reply, "compiled handle"))
			return write_instance(out_reply)
		case .Member_Destroy_Value:
			return .Ok
		case:
			return .Invalid_Argument
		}
	}

	release_reentrant_member :: proc "c" (user_data: rawptr) {
		context = library_context()
		// Boxed in `reentrant_release_entry`.
		state := (^Reentrant_Member_State)(user_data)
		reentrant_member_state_destroy(state)
		free(state)
	}

	Reentrant_Release_Ctx :: struct {
		dropped:    ^Shared(bool), // Strong.
		compiled:   ^Shared(u64), // Strong.
		saved_host: ^Locked(Maybe(mln_plugin_abi.Plugin_Host)), // Strong.
	}

	reentrant_release_ctx_destroy :: proc(self: ^Reentrant_Release_Ctx) {
		support.arc_release(self.dropped)
		support.arc_release(self.compiled)
		support.arc_release(self.saved_host)
		self^ = {}
	}

	reentrant_release_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)^
		ctx := (^Reentrant_Release_Ctx)(user_data)
		locked_set(ctx.saved_host, raw_host)

		expr_desc := nullary_expr_desc("test.reentrant-drop", {.Host})
		expr_state := new_clone(Reentrant_Release_State{host = raw_host, dropped = support.arc_clone(ctx.dropped)})
		expr_cbs := callbacks_of(rollback_noop_invoke, expr_state, reentrant_release_callback)
		host_call_expect(
			&raw_host,
			.Register_Expression,
			0,
			json_bytes(&expr_desc),
			register_callbacks_payload(&expr_cbs),
			"register reentrant-drop expr",
		)

		member_desc := mln_plugin_abi.Member_Desc_Json {
			place = .Root,
			name  = "test:reentrant-drop-member",
		}
		member_state := new_clone(Reentrant_Member_State{host = raw_host, compiled = support.arc_clone(ctx.compiled)})
		member_cbs := callbacks_of(reentrant_member_invoke, member_state, release_reentrant_member)
		host_call_expect(
			&raw_host,
			.Register_Member,
			0,
			json_bytes(&member_desc),
			register_callbacks_payload(&member_cbs),
			"register reentrant-drop member",
		)
		return .OK
	}

	@(test)
	plugin_host__tests__compiled_expr_release_does_not_deadlock_when_drop_calls_host :: proc(t: ^testing.T) {
		testkit.begin(t)
		ctx := Reentrant_Release_Ctx {
			dropped    = shared_create(false),
			compiled   = shared_create(u64(0)),
			saved_host = locked_create(Maybe(mln_plugin_abi.Plugin_Host)),
		}
		defer reentrant_release_ctx_destroy(&ctx)
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, reentrant_release_entry, &ctx), mln_status.OK)
		registry, runtime_ := build_runtime(builder)

		map_ := create_map_of(runtime_)
		set_style(
			map_,
			`{"version":8,"test:reentrant-drop-member":["test.reentrant-drop"],"sources":{},"layers":[{"id":"bg","type":"background"}]}`,
		)
		compiled_handle := shared_load(ctx.compiled)
		testing.expect(t, compiled_handle != 0)

		// Dispose of the map, runtime and registry so the compiled expression
		// in `global_handles` holds the last reference to
		// `test.reentrant-drop`'s Guest_Target.
		release_map(map_)
		release(runtime_)
		tests_dispose(registry)
		testing.expect(t, !shared_load(ctx.dropped), "compiled expression must still keep function target alive")

		// Releasing the compiled expression destroys the Guest_Target and runs
		// `reentrant_release_callback`, which re-enters `global_handles`.
		host := take_host(ctx.saved_host, "saved host")
		host_call_expect(
			&host,
			.Compiled_Expr_Release,
			compiled_handle,
			nil,
			nil,
			"compiled_expr_release must complete without deadlocking",
		)
		testing.expect(t, shared_load(ctx.dropped), "reentrant drop callback must have run")
	}

	Owner_Drain_Entry_Ctx :: struct {
		host:           ^Locked(Maybe(mln_plugin_abi.Plugin_Host)), // Strong.
		program_handle: ^Shared(u64), // Strong.
	}

	owner_drain_entry_ctx_destroy :: proc(self: ^Owner_Drain_Entry_Ctx) {
		support.arc_release(self.host)
		support.arc_release(self.program_handle)
		self^ = {}
	}

	// In temp memory.
	test_drain_program_desc :: proc() -> mln_plugin_abi.Program_Desc_Json {
		return quad_program_desc("test.drain-shader-prog")
	}

	owner_drain_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)^
		ctx := (^Owner_Drain_Entry_Ctx)(user_data)
		desc := test_drain_program_desc()
		reply := host_call_expect(&raw_host, .Program_Create, 0, json_bytes(&desc), nil, "create program")
		shared_store(ctx.program_handle, expect_u64(reply, "program handle"))
		locked_set(ctx.host, raw_host)
		return .OK
	}

	render_has_ground_heights :: proc(handle: u64) -> bool {
		return owned_handle_map_contains_key(&render_handles().ground_heights, handle)
	}

	// The owner of the handles that the guest of `host` makes.
	owner_of :: proc(host: ^mln_plugin_abi.Plugin_Host) -> Handle_Owner {
		return Handle_Owner(uintptr(host.context_))
	}

	@(test)
	plugin_host__tests__drain_owner_handles_reclaims_only_target_owner_handles :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		ctx_a := Owner_Drain_Entry_Ctx {
			host           = locked_create(Maybe(mln_plugin_abi.Plugin_Host)),
			program_handle = shared_create(u64(0)),
		}
		defer owner_drain_entry_ctx_destroy(&ctx_a)
		ctx_b := Owner_Drain_Entry_Ctx {
			host           = locked_create(Maybe(mln_plugin_abi.Plugin_Host)),
			program_handle = shared_create(u64(0)),
		}
		defer owner_drain_entry_ctx_destroy(&ctx_b)

		builder := new_builder()
		testing.expect_value(t, load_entry(builder, owner_drain_entry, &ctx_a), mln_status.OK)
		testing.expect_value(t, load_entry(builder, owner_drain_entry, &ctx_b), mln_status.OK)
		tests_dispose(builder)

		ha := shared_load(ctx_a.program_handle)
		hb := shared_load(ctx_b.program_handle)
		testing.expect(t, ha != 0)
		testing.expect(t, hb != 0)
		testing.expect(t, ha != hb, "each instance must receive its own handle")

		host_a := take_host(ctx_a.host, "host A")
		host_b := take_host(ctx_b.host, "host B")
		owner_a := owner_of(&host_a)

		gh_a, gh_b: u64
		{
			scope := call_scope_enter()
			defer call_scope_destroy(&scope)
			resources := register_placeholder_resources(&scope)
			gh_a_bytes := host_call_expect(&host_a, .Ground_Heights_Create, resources, nil, nil, "gh A")
			gh_b_bytes := host_call_expect(&host_b, .Ground_Heights_Create, resources, nil, nil, "gh B")
			gh_a = expect_u64(gh_a_bytes, "gh A handle")
			gh_b = expect_u64(gh_b_bytes, "gh B handle")
		}

		drain_owner_handles(owner_a)
		testing.expect(t, !global_has_program(ha))
		testing.expect(t, global_has_program(hb))
		testing.expect(t, !render_has_ground_heights(gh_a))
		testing.expect(t, render_has_ground_heights(gh_b))

		host_call_expect(&host_b, .Ground_Heights_Release, gh_b, nil, nil, "release gh B")
		host_call_expect(&host_b, .Program_Release, hb, nil, nil, "release B")
	}

	@(rodata)
	placeholder: u8 = 0

	// Registers a resources entry in `scope` for host calls that only check
	// that they run in a render-time resources scope and never read the resources.
	register_placeholder_resources :: proc(scope: ^Call_Scope) -> u64 {
		return call_scope_register(scope, (^mln_engine.Resources)(&placeholder))
	}

	@(test)
	plugin_host__tests__ground_heights_create_requires_a_resources_scope :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		ctx := Owner_Drain_Entry_Ctx {
			host           = locked_create(Maybe(mln_plugin_abi.Plugin_Host)),
			program_handle = shared_create(u64(0)),
		}
		defer owner_drain_entry_ctx_destroy(&ctx)
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, owner_drain_entry, &ctx), mln_status.OK)
		tests_dispose(builder)
		host := take_host(ctx.host, "host")
		owner := owner_of(&host)

		_, outside, _ := host_call(&host, .Ground_Heights_Create, 0, nil, nil)
		testing.expect_value(t, outside, mln_plugin_abi.Status.Invalid_Argument)

		{
			scope := call_scope_enter()
			defer call_scope_destroy(&scope)
			dummy: u8
			view_ := call_scope_register(&scope, (^mln_engine.View)(&dummy))
			_, wrong_scope, _ := host_call(&host, .Ground_Heights_Create, view_, nil, nil)
			testing.expect_value(t, wrong_scope, mln_plugin_abi.Status.Invalid_Argument)

			resources := register_placeholder_resources(&scope)
			reply := host_call_expect(&host, .Ground_Heights_Create, resources, nil, nil, "create in scope")
			heights := expect_u64(reply, "ground heights handle")
			testing.expect(t, render_has_ground_heights(heights))
		}

		drain_owner_handles(owner)
	}

	Zoom32_Host_State :: struct {
		host:    mln_plugin_abi.Plugin_Host,
		checked: ^Shared(bool), // Strong.
	}

	zoom32_host_state_destroy :: proc(self: ^Zoom32_Host_State) {
		support.arc_release(self.checked)
		self^ = {}
	}

	zoom32_layer_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		_: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		state := (^Zoom32_Host_State)(plugin_data)
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Ok
		}
		#partial switch op {
		case .Layer_Create_Instance:
			return write_instance(out_reply)
		case .Layer_Evaluate:
			return write_translucent(out_reply)
		case .Layer_Prepare:
			req, err := mln_plugin_abi.layer_prepare_req_pod_from_bytes(view_bytes(request))
			fmt.assertf(err == nil, "prepare req: %v", err)
			z32 := mln_plugin_abi.Wire_Tile_Id {
				overscaled_z = 32,
				wrap         = 0,
				canonical_z  = 32,
				canonical_x  = 1 << 31,
				canonical_y  = 1 << 31,
			}
			gh_req := mln_plugin_abi.Ground_Height_F32_Req {
				tile_id = z32,
				x       = 0.0,
				y       = 0.0,
			}
			gh_reply := host_call_expect(
				&state.host,
				.Frame_Ground_Height,
				req.frame,
				wire_bytes(&gh_req),
				nil,
				"FrameGroundHeight",
			)
			h := expect_wire(f32, gh_reply, "decode height")
			assert(!math.is_nan(h) && !math.is_inf(h))

			frame_info_bytes := host_call_expect(&state.host, .Frame_Info, req.frame, nil, nil, "FrameInfo")
			frame_info := expect_wire(mln_plugin_abi.Frame_Meta_Reply, frame_info_bytes, "frame info")
			proj_req := mln_plugin_abi.Project_Tile_Point_Req {
				tile_id     = z32,
				x           = 0.0,
				y           = 0.0,
				elevation_m = 0.0,
			}
			host_call_expect(
				&state.host,
				.View_Project_Tile_Point,
				frame_info.view_handle,
				wire_bytes(&proj_req),
				nil,
				"ViewProjectTilePoint z=32",
			)
			shared_store(state.checked, true)
		}
		return .Ok
	}

	release_zoom32_state :: proc "c" (user_data: rawptr) {
		context = library_context()
		// Boxed in `zoom32_layer_entry`.
		state := (^Zoom32_Host_State)(user_data)
		zoom32_host_state_destroy(state)
		free(state)
	}

	// `user_data` is a strong `^^Shared(bool)` of its test's.
	zoom32_layer_entry :: proc "c" (
		host: ^mln_plugin_host,
		user_data: rawptr,
		_: mln_buffer_view,
		_: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		raw_host := (^mln_plugin_abi.Plugin_Host)(host)^
		checked := (^^Shared(bool))(user_data)^
		desc := mln_plugin_abi.Layer_Desc_Json {
			name  = "test.zoom32-host",
			input = .Frame,
		}
		state := new_clone(Zoom32_Host_State{host = raw_host, checked = support.arc_clone(checked)})
		cbs := callbacks_of(zoom32_layer_invoke, state, release_zoom32_state)
		host_call_expect(
			&raw_host,
			.Register_Layer,
			0,
			json_bytes(&desc),
			register_callbacks_payload(&cbs),
			"register zoom32 layer",
		)
		return .OK
	}

	@(test)
	plugin_host__tests__frame_ground_height_and_view_projection_accept_zoom_32_tile_id :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) {
			return
		}
		checked := shared_create(false)
		defer support.arc_release(checked)
		builder := new_builder()
		testing.expect_value(t, load_entry(builder, zoom32_layer_entry, &checked), mln_status.OK)
		registry, runtime_ := build_runtime(builder)

		map_ := create_map_of(runtime_)
		set_style(
			map_,
			`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background"},{"id":"z32","type":"test.zoom32-host"}]}`,
		)
		attach_offscreen(map_, 16, 16)
		render_once(map_, 1)
		testing.expect(t, shared_load(checked), "zoom-32 host calls must have executed cleanly")

		release_map(map_)
		release(runtime_)
		tests_dispose(registry)
	}
}
