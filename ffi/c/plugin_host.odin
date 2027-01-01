package mln_ffi_c

@(require) import "base:intrinsics" // feature: plugins
@(require) import "base:runtime" // feature: plugins
@(require) import "core:bytes" // feature: plugins
@(require) import "core:fmt" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import "core:time" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_gfx "mln:gfx" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
import mln_style "mln:style"
import "mln:support"

// The host's side of the memory-isolated plugin ABI (`maplibre_plugin_abi.h`
// and `mln_plugin_abi`).
//
// Native shared/static plugins (`LIBRARY_PATH`, `ENTRY_POINT`) cross a single
// opcode-based RPC boundary with zero cross-memory raw pointers. WebAssembly
// plugins (`WEB_MODULE`) are refused.

when FEATURE_PLUGINS {
	// Monotonic handle generator

	@(private = "file")
	handle_counter: u64 = 1 // atomic

	@(private = "file")
	native_owner_counter: int = 1 // atomic

	@(private, require_results)
	next_handle :: proc() -> u64 {
		return sync.atomic_add_explicit(&handle_counter, 1, .Relaxed)
	}

	@(private, require_results)
	next_native_owner :: proc() -> int {
		return sync.atomic_add_explicit(&native_owner_counter, 1, .Relaxed)
	}

	// The plugin instance that makes a guest-to-host call, as
	// `next_native_owner` numbers it. Each persistent host handle belongs to
	// one, so that a plugin instance cannot read, mutate, clone, or release the
	// handles of another.
	@(private)
	Handle_Owner :: distinct int

	// Runs once, writing its error, nil for success, through the pointer, or is
	// discarded unrun.
	@(private)
	Commit_Action :: support.Task(^Error)

	// What a host call returns, which its caller frees with
	// `host_reply_destroy`; a host call that fails returns none, and its error
	// lives in temp memory.
	@(private)
	Host_Reply :: struct {
		reply:     mln_plugin_abi.Reply_Bytes, // Owned.
		payload:   mln_plugin_abi.Reply_Bytes, // Owned.
		// Deferred ownership acceptance and registration commit executed only
		// after the native reply writer succeeds. Always nil on hot paths.
		on_commit: Maybe(Commit_Action), // Owned.
	}

	// Frees the bytes and discards an unrun commit.
	@(private)
	host_reply_destroy :: proc(self: ^Host_Reply) {
		mln_plugin_abi.reply_bytes_destroy(&self.reply)
		mln_plugin_abi.reply_bytes_destroy(&self.payload)
		if commit, ok := self.on_commit.?; ok {
			support.task_discard(&commit)
		}
		self^ = {}
	}

	// Copies `bytes_`.
	@(private, require_results)
	host_reply_from_slice :: proc(bytes_: []u8) -> Host_Reply {
		return Host_Reply{reply = mln_plugin_abi.reply_bytes_from_slice(bytes_)}
	}

	@(private)
	host_reply_wire :: proc(value: ^$T) -> (reply: Host_Reply, err: Error) {
		return host_reply_wire_with_payload(value, {})
	}

	// Takes ownership of `payload` on every path.
	@(private)
	host_reply_wire_with_payload :: proc(
		value: ^$T,
		payload: mln_plugin_abi.Reply_Bytes,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		buf := mln_plugin_abi.scratch_buf_take()
		err = abi_error(mln_plugin_abi.encode_wire_into(value, (^[dynamic]u8)(&buf)))
		if err != nil {
			mln_plugin_abi.scratch_buf_destroy(&buf)
			payload := payload
			mln_plugin_abi.reply_bytes_destroy(&payload)
			return {}, err
		}
		return Host_Reply{reply = buf, payload = payload}, nil
	}

	// A copy of a guest's reply; free it with `guest_reply_destroy`. Hot paths
	// decode the guest's own buffers instead, with
	// `guest_target_invoke_scoped_with`.
	@(private)
	Guest_Reply :: struct {
		reply:   [dynamic]u8, // Owned.
		payload: [dynamic]u8, // Owned.
	}

	@(private)
	guest_reply_destroy :: proc(self: ^Guest_Reply) {
		delete(self.reply)
		delete(self.payload)
		self^ = {}
	}

	// In temp memory. nil maps to nil, so a caller writes `abi_error(err) or_return`.
	@(private, require_results)
	abi_error :: proc(err: mln_plugin_abi.Abi_Error) -> Error {
		if err == nil {
			return nil
		}
		b := strings.builder_make(context.temp_allocator)
		mln_plugin_abi.abi_error_format(&b, err)
		return error_invalid_argument(strings.to_string(b))
	}

	// In temp memory. nil maps to nil, so a caller writes
	// `plugin_error(err) or_return`.
	@(private, require_results)
	plugin_error :: proc(err: mln_plugin.Error) -> Error {
		if err == nil {
			return nil
		}
		return status_to_error(mln_plugin_abi.Status(err.status), err.message)
	}

	// The error of a guest's `status_`, which isn't `.Ok`. Copies `message`;
	// the error lives in temp memory.
	@(private, require_results)
	status_to_error :: proc(status_: mln_plugin_abi.Status, message: string) -> Error {
		#partial switch status_ {
		case .Invalid_Argument:
			return error_make(.Invalid_Argument, message)
		case .Invalid_State:
			return error_make(.Invalid_State, message)
		case .Unsupported:
			return error_make(.Unsupported, message)
		case .Cancelled:
			return error_make(.Cancelled, message)
		case .Busy:
			return error_make(.Busy, message)
		case .Target_Lost:
			return error_make(.Target_Lost, message)
		case .Not_Found:
			return error_make(.Not_Found, message)
		case .Already_Exists:
			return error_make(.Already_Exists, message)
		case .Wrong_Thread:
			return error_wrong_thread(message)
		}
		return error_failed(message)
	}

	// The message of a diagnostic that `message[0]` was initialized in, and
	// that any callee's write leaves NUL-terminated, with U+FFFD for what isn't
	// UTF-8. Borrowed from `diag`, or in temp memory.
	@(private, require_results)
	diagnostic_text :: proc(diag: ^mln_plugin_abi.Diagnostic) -> string {
		message := diag.message[:]
		if end := bytes.index_byte(message, 0); end >= 0 {
			message = message[:end]
		}
		return support.string_from_utf8_lossy(message)
	}

	// Guest invocation target (native function pointer)

	// Never nil in a `Guest_Target`.
	@(private = "file")
	Native_Invoke_Fn :: mln_plugin_abi.Plugin_Invoke_Fn

	// Crosses threads.
	@(private)
	Guest_Target :: struct {
		invoke:            Native_Invoke_Fn,
		user_data:         User_Data,
		release_user_data: mln_plugin_abi.User_Data_Release_Fn, // nil: none
		ownership:         Ownership,
	}

	// A guest target behind a reference count; its last release tells the
	// guest.
	@(private)
	Shared_Guest_Target :: struct {
		using arc:    support.Arc,
		guest_target: Guest_Target, // Owned.
	}

	@(private)
	guest_target_accept :: proc(self: ^Guest_Target) {
		ownership_accept(&self.ownership)
	}

	// Invokes the guest within an active `Call_Scope` entered specifically for
	// this invocation, running `decode(reply, payload, out)` directly on the
	// borrowed reply writer buffers, without a copy of the reply.
	//
	// `decode` runs at most once: with the guest's slices, or with empty ones
	// when the guest succeeds without a reply. It runs with the caller's
	// context, but inside the guest's callback, whose temp memory is gone when
	// the guest returns: what it writes to `out` must keep nothing there (its
	// error may: it is copied). `out` keeps what `decode` wrote whatever the
	// result is, also when the guest fails after its reply, so a caller frees
	// one that owns memory on an error too.
	@(private)
	guest_target_invoke_scoped_with :: proc(
		self: ^Guest_Target,
		_: ^Call_Scope,
		op: mln_plugin_abi.Guest_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
		$decode: proc(reply: []u8, payload: []u8, out: ^$T) -> Error,
		out: ^T,
	) -> Error {
		return guest_target_invoke_erased(
			self,
			op,
			handle,
			req,
			payload,
			proc(reply, payload: []u8, out: rawptr) -> Error {
				return decode(reply, payload, (^T)(out))
			},
			out,
		)
	}

	// `guest_target_invoke_scoped_with` for an operation whose reply says nothing.
	@(private)
	guest_target_invoke_scoped_ignoring_reply :: proc(
		self: ^Guest_Target,
		_: ^Call_Scope,
		op: mln_plugin_abi.Guest_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> Error {
		return guest_target_invoke_erased(self, op, handle, req, payload, nil, nil)
	}

	// The body of `guest_target_invoke_scoped_with`, compiled once. `decode` nil:
	// ignores the reply.
	@(private = "file")
	guest_target_invoke_erased :: proc(
		self: ^Guest_Target,
		op: mln_plugin_abi.Guest_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
		decode: proc(reply, payload: []u8, out: rawptr) -> Error,
		out: rawptr,
	) -> Error {
		Slot :: struct {
			ctx:     runtime.Context, // the caller's, which `decode` runs in
			decode:  proc(reply, payload: []u8, out: rawptr) -> Error,
			out:     rawptr, // Borrowed: valid until the call returns.
			decoded: bool, // the guest replied, and `err` is what `decode` returned
			err:     Error, // Owned, from `support.process_allocator()`.
		}

		// Runs inside the guest's callback, and `decode` in the first call of it:
		// temp memory taken here is gone by the time the guest returns, so the error
		// leaves it.
		capture :: proc "c" (
			context_: rawptr,
			reply: mln_plugin_abi.Buffer_View,
			payload: mln_plugin_abi.Buffer_View,
		) -> mln_plugin_abi.Status {
			if context_ == nil {
				return .Invalid_Argument
			}
			slot := (^Slot)(context_)
			context = slot.ctx
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			scratch_guard()
			if reply.size > 0 && reply.data == nil {
				return .Invalid_Argument
			}
			reply_bytes := ([^]u8)(reply.data)[:reply.size]
			if payload.size > 0 && payload.data == nil {
				return .Invalid_Argument
			}
			payload_bytes := ([^]u8)(payload.data)[:payload.size]
			if !slot.decoded {
				slot.decoded = true
				if slot.decode != nil {
					err := slot.decode(reply_bytes, payload_bytes, slot.out)
					slot.err = error_clone(err, support.process_allocator())
				}
			}
			return .Ok
		}

		if exiting() {
			return error_invalid_state("process is exiting")
		}
		slot := Slot {
			ctx    = context,
			decode = decode,
			out    = out,
		}
		defer error_destroy(&slot.err, support.process_allocator())
		writer := mln_plugin_abi.Reply_Writer {
			context_ = &slot,
			write    = capture,
		}
		// Avoid zeroing the 4 KiB diagnostic buffer on every call: set `size` and
		// NUL-terminate `message[0]`, so that the message is valid even if a failing
		// callee leaves it untouched.
		diag: mln_plugin_abi.Diagnostic = ---
		diag.size = size_of(mln_plugin_abi.Diagnostic)
		diag.message[0] = 0
		status_ := self.invoke(
			rawptr(self.user_data),
			u32(op),
			handle,
			mln_plugin_abi.buffer_view_from_slice(req),
			mln_plugin_abi.buffer_view_from_slice(payload),
			&writer,
			&diag,
		)
		if status_ != .Ok {
			message := diagnostic_text(&diag)
			if message == "" {
				message = fmt.tprintf(
					"plugin callback %s failed with status %d",
					mln_plugin_abi.guest_op_debug_names[op],
					status_,
				)
			}
			return status_to_error(status_, message)
		}
		if slot.decoded {
			return error_clone(slot.err, context.temp_allocator)
		}
		return decode(nil, nil, out) if decode != nil else nil
	}

	// Returns memory from `allocator`; free it with `guest_reply_destroy`.
	@(private)
	guest_target_invoke_scoped :: proc(
		self: ^Guest_Target,
		scope: ^Call_Scope,
		op: mln_plugin_abi.Guest_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
		allocator := context.allocator,
	) -> (
		reply: Guest_Reply,
		err: Error,
	) {
		// Both allocate from here.
		reply.reply.allocator = allocator
		reply.payload.allocator = allocator
		err = guest_target_invoke_scoped_with(
			self,
			scope,
			op,
			handle,
			req,
			payload,
			proc(reply, payload: []u8, out: ^Guest_Reply) -> Error {
				append(&out.reply, ..reply)
				append(&out.payload, ..payload)
				return nil
			},
			&reply,
		)
		if err != nil {
			guest_reply_destroy(&reply)
		}
		return reply, err
	}

	// Invokes a zero-handle guest callback inside a fresh empty `Call_Scope`
	// frame so nested calls cannot resolve borrowed handles or registration
	// state from an enclosing callback on the same thread.
	//
	// `decode` as `guest_target_invoke_scoped_with`'s.
	@(private)
	guest_target_invoke_isolated_with :: proc(
		self: ^Guest_Target,
		op: mln_plugin_abi.Guest_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
		$decode: proc(reply: []u8, payload: []u8, out: ^$T) -> Error,
		out: ^T,
	) -> Error {
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		return guest_target_invoke_scoped_with(self, &scope, op, handle, req, payload, decode, out)
	}

	// Returns memory from `allocator`; free it with `guest_reply_destroy`.
	@(private)
	guest_target_invoke_isolated :: proc(
		self: ^Guest_Target,
		op: mln_plugin_abi.Guest_Op,
		handle: u64,
		req: []u8,
		payload: []u8,
		allocator := context.allocator,
	) -> (
		reply: Guest_Reply,
		err: Error,
	) {
		scope := call_scope_enter()
		defer call_scope_destroy(&scope)
		return guest_target_invoke_scoped(self, &scope, op, handle, req, payload, allocator)
	}

	// Tells the guest to release user data that the library owns, unless the
	// process is exiting.
	@(private)
	guest_target_destroy :: proc(self: ^Guest_Target) {
		target := self^
		self^ = {}
		if exiting() {
			return
		}
		if ownership_is_owned(&target.ownership) && target.release_user_data != nil {
			install_logger()
			scope := call_scope_enter()
			defer call_scope_destroy(&scope)
			target.release_user_data(rawptr(target.user_data))
		}
	}

	// The guest target of a registration: `payload` starts with its
	// `mln_plugin_registration_callbacks`. The other parameters but `allocator`
	// are not read.
	//
	// Returns a new strong reference, whose memory is from `allocator`, which
	// any thread may free to.
	@(private)
	parse_registration_target :: proc(
		owner: Handle_Owner,
		payload: []u8,
		registration_id: u64,
		send_release_on_wasm: bool,
		allocator := context.allocator,
	) -> (
		target: ^Shared_Guest_Target,
		err: Error,
	) {
		if len(payload) == 0 {
			return nil, error_invalid_argument(
				"native registration requires mln_plugin_registration_callbacks in payload",
			)
		}
		expected_size :: size_of(mln_plugin_abi.Registration_Callbacks)
		if len(payload) < expected_size {
			return nil, error_invalid_argumentf(
				"registration callbacks payload too small: got %d, expected at least %d",
				len(payload),
				expected_size,
			)
		}
		cb := intrinsics.unaligned_load((^mln_plugin_abi.Registration_Callbacks)(raw_data(payload)))
		if int(cb.size) < expected_size {
			return nil, error_invalid_argumentf(
				"registration callbacks size %d is smaller than %d",
				cb.size,
				expected_size,
			)
		}
		if cb.flags != 0 {
			return nil, error_invalid_argumentf("registration callbacks flags must be 0, got %d", cb.flags)
		}
		if cb.invoke == nil {
			return nil, error_invalid_argument("registration callbacks invoke must not be null")
		}
		target = support.arc_create(
			Shared_Guest_Target {
				guest_target = Guest_Target {
					invoke = cb.invoke,
					user_data = User_Data(cb.user_data),
					release_user_data = cb.release_user_data,
					ownership = {},
				},
			},
			proc(self: ^Shared_Guest_Target) {guest_target_destroy(&self.guest_target)},
			allocator,
		)
		return target, nil
	}

	// Per-load transactional staging (committed only after mln_plugin_entry returns OK)

	// Made by `staged_load_make`; free it with `staged_load_destroy`, unless
	// `staged_load_commit` used it up.
	@(private)
	Staged_Load :: struct {
		layers:             [dynamic]Staged_Layer, // Owned.
		expressions:        [dynamic]Staged_Load_Expression, // Owned.
		sprites:            [dynamic]^mln_engine.Sprite_Provider, // Owned. Each Strong.
		projections:        [dynamic]mln_style.Crs, // Owned.
		members:            [dynamic]^mln_style.Erased_Member, // Owned. Each Strong.
		feature_transforms: [dynamic]^mln_engine.Feature_Transformer, // Owned. Each Strong.
		targets:            [dynamic]^Shared_Guest_Target, // Owned. Each Strong.
		// Owned, keys included.
		layer_names:        map[string]struct{},
		function_names:     map[string]struct{},
		projection_names:   map[string]struct{},
		transform_names:    map[string]struct{},
		allocator:          runtime.Allocator, // the keys' and the expressions'
	}

	// A function's name and overloads.
	@(private)
	Staged_Load_Expression :: struct {
		name:      string, // Owned.
		overloads: [dynamic]mln_style.Dynamic_Overload, // Owned.
	}

	// Returns memory from `allocator`.
	@(private, require_results)
	staged_load_make :: proc(allocator := context.allocator) -> Staged_Load {
		return Staged_Load {
			layers = make([dynamic]Staged_Layer, allocator),
			expressions = make([dynamic]Staged_Load_Expression, allocator),
			sprites = make([dynamic]^mln_engine.Sprite_Provider, allocator),
			projections = make([dynamic]mln_style.Crs, allocator),
			members = make([dynamic]^mln_style.Erased_Member, allocator),
			feature_transforms = make([dynamic]^mln_engine.Feature_Transformer, allocator),
			targets = make([dynamic]^Shared_Guest_Target, allocator),
			layer_names = make(map[string]struct{}, allocator),
			function_names = make(map[string]struct{}, allocator),
			projection_names = make(map[string]struct{}, allocator),
			transform_names = make(map[string]struct{}, allocator),
			allocator = allocator,
		}
	}

	// Leaves the user data of its targets with the guest unless they were
	// accepted.
	@(private)
	staged_load_destroy :: proc(self: ^Staged_Load) {
		names_destroy :: proc(names: map[string]struct{}, allocator: runtime.Allocator) {
			for name in names {
				delete(name, allocator)
			}
			delete(names)
		}
		support.destroy_list(&self.layers, staged_layer_destroy)
		for &expression in self.expressions {
			delete(expression.name, self.allocator)
			support.destroy_list(&expression.overloads, mln_style.dynamic_overload_destroy, self.allocator)
		}
		delete(self.expressions)
		for provider in self.sprites {
			if provider != nil {
				support.arc_release(provider.owner)
			}
		}
		delete(self.sprites)
		support.destroy_list(&self.projections, mln_style.crs_destroy)
		for member in self.members {
			mln_style.erased_member_release(member)
		}
		delete(self.members)
		for transform in self.feature_transforms {
			mln_engine.feature_transformer_release(transform)
		}
		delete(self.feature_transforms)
		for target in self.targets {
			support.arc_release(target)
		}
		delete(self.targets)
		names_destroy(self.layer_names, self.allocator)
		names_destroy(self.function_names, self.allocator)
		names_destroy(self.projection_names, self.allocator)
		names_destroy(self.transform_names, self.allocator)
		self^ = {}
	}

	// Adds a copy of `name` to `names`, unless it is there.
	@(private = "file")
	staged_load_add_name :: proc(self: ^Staged_Load, names: ^map[string]struct{}, name: string) {
		if name not_in names {
			names[strings.clone(name, self.allocator)] = {}
		}
	}

	@(private, require_results)
	staged_load_has_layer_type :: proc(self: ^Staged_Load, name: string) -> bool {
		return name in self.layer_names
	}

	@(private, require_results)
	staged_load_has_function :: proc(self: ^Staged_Load, name: string) -> bool {
		return name in self.function_names
	}

	@(private, require_results)
	staged_load_has_projection :: proc(self: ^Staged_Load, name: string) -> bool {
		return name in self.projection_names
	}

	@(private, require_results)
	staged_load_has_sprite :: proc(self: ^Staged_Load, name: string) -> bool {
		for provider in self.sprites {
			if provider.name == name {
				return true
			}
		}
		return false
	}

	@(private, require_results)
	staged_load_has_member :: proc(self: ^Staged_Load, place: mln_style.Place, name: string) -> bool {
		for m in self.members {
			if mln_style.erased_member_place(m) == place && mln_style.erased_member_name(m) == name {
				return true
			}
		}
		return false
	}

	@(private, require_results)
	staged_load_has_feature_transform :: proc(self: ^Staged_Load, name: string) -> bool {
		return name in self.transform_names
	}

	// Takes ownership of `staged_layer` and of the strong reference `target`.
	@(private)
	staged_load_stage_layer :: proc(self: ^Staged_Load, staged_layer: Staged_Layer, target: ^Shared_Guest_Target) {
		staged_layer := staged_layer
		staged_load_add_name(self, &self.layer_names, staged_layer_name(&staged_layer))
		append(&self.layers, staged_layer)
		append(&self.targets, target)
	}

	// Takes ownership of `name`, `overloads`, both from the load's allocator, and
	// of the strong reference `target`.
	@(private)
	staged_load_stage_expression :: proc(
		self: ^Staged_Load,
		name: string,
		overloads: [dynamic]mln_style.Dynamic_Overload,
		target: ^Shared_Guest_Target,
	) {
		staged_load_add_name(self, &self.function_names, name)
		append(&self.expressions, Staged_Load_Expression{name, overloads})
		append(&self.targets, target)
	}

	// Takes ownership of the strong references `provider` and `target`.
	@(private)
	staged_load_stage_sprite :: proc(
		self: ^Staged_Load,
		provider: ^mln_engine.Sprite_Provider,
		target: ^Shared_Guest_Target,
	) {
		append(&self.sprites, provider)
		append(&self.targets, target)
	}

	// Takes ownership of `crs` and of the strong reference `target`.
	@(private)
	staged_load_stage_projection :: proc(self: ^Staged_Load, crs: mln_style.Crs, target: ^Shared_Guest_Target) {
		staged_load_add_name(self, &self.projection_names, crs.name)
		append(&self.projections, crs)
		append(&self.targets, target)
	}

	// Takes ownership of the strong references `member` and `target`.
	@(private)
	staged_load_stage_member :: proc(
		self: ^Staged_Load,
		member: ^mln_style.Erased_Member,
		target: ^Shared_Guest_Target,
	) {
		append(&self.members, member)
		append(&self.targets, target)
	}

	// Takes ownership of the strong references `transform` and `target`.
	@(private)
	staged_load_stage_feature_transform :: proc(
		self: ^Staged_Load,
		transform: ^mln_engine.Feature_Transformer,
		target: ^Shared_Guest_Target,
	) {
		staged_load_add_name(self, &self.transform_names, mln_engine.feature_transformer_name(transform))
		append(&self.feature_transforms, transform)
		append(&self.targets, target)
	}

	// Commits all validated staged registrations into `builder` and appends
	// their `Guest_Target`s to `keep_alive`, whose items are strong references.
	// Takes ownership of `self` on every path.
	@(private, require_results)
	staged_load_commit :: proc(
		self: Staged_Load,
		builder: ^mln_engine.Registry_Builder,
		keep_alive: ^[dynamic]^support.Arc_Erased,
	) -> Error {
		// In temp memory.
		text :: proc(err: mln_style.Register_Error) -> string {
			b := strings.builder_make(context.temp_allocator)
			mln_style.register_error_format(&b, err)
			return strings.to_string(b)
		}

		// What is handed on is zeroed, and an early return destroys the rest.
		self := self
		defer staged_load_destroy(&self)
		built_layers := make([dynamic]^mln_engine.Dynamic_Layer_Type, 0, len(self.layers), context.temp_allocator)
		defer for &layer_type in built_layers {
			support.arc_release(layer_type)
		}
		for &staged_layer in self.layers {
			moved := staged_layer
			staged_layer = {}
			append(&built_layers, staged_layer_build(moved) or_return)
		}
		for &layer_type in built_layers {
			moved := layer_type
			layer_type = {}
			if err := mln_engine.registry_builder_add_dynamic_layer_type(builder, moved); err != nil {
				return error_invalid_argument(text(err))
			}
		}
		for &expression in self.expressions {
			overloads := expression.overloads
			expression.overloads = nil
			map_register_error(
				mln_style.functions_add_dynamic(&builder.functions, expression.name, overloads),
			) or_return
		}
		for &provider in self.sprites {
			moved := provider
			provider = nil
			plugin_error(mln_engine.registry_builder_add_sprite_provider(builder, moved)) or_return
		}
		for &crs in self.projections {
			moved := crs
			crs = {}
			map_register_error(mln_engine.registry_builder_add_projection(builder, moved)) or_return
		}
		for &member in self.members {
			moved := member
			member = nil
			if err := mln_engine.registry_builder_add_erased_member(builder, moved); err != nil {
				return error_make(.Already_Exists, text(err))
			}
		}
		for &transform in self.feature_transforms {
			moved := transform
			transform = nil
			if err := mln_engine.registry_builder_add_arc_feature_transform(builder, moved); err != nil {
				return error_make(.Already_Exists, text(err))
			}
		}
		for &target in self.targets {
			moved := target
			target = nil
			// The erased box has a count of its own, and holds the target's
			// reference.
			erased := support.Erased {
				ptr = moved,
				type = Shared_Guest_Target,
				destroy = proc(ptr: rawptr) {support.arc_release((^Shared_Guest_Target)(ptr))},
			}
			append(keep_alive, support.arc_erased_create(erased, builder.allocator))
		}
		return nil
	}

	// Scoped thread-local call context (registration + borrowed handles)

	@(private)
	Registration_Scope :: struct {
		builder: ^mln_engine.Registry_Builder, // Borrowed: valid until the entry call returns.
		staged:  ^Staged_Load, // Borrowed: valid until the entry call returns.
	}

	// What a borrowed handle names. Each Borrowed: valid until the scope that it was
	// registered in ends.
	@(private)
	Borrowed_Entry :: union #no_nil {
		^mln_engine.Dynamic_Evaluated_Layer,
		^mln_style.Property_Evaluation_Parameters,
		^Host_Update_Cx,
		^Host_Tile_Cx,
		^Host_Prepare_Cx,
		^mln_engine.Layer_Frame,
		^mln_engine.View,
		^Host_Tile,
		Borrowed_Entry_Tile_Geometry,
		^mln_engine.Resources,
		^mln_engine.Draws,
		^mln_engine.Group, // a sprite frame's
		^mln_engine.Engine_Tile_Build_Cx,
		Borrowed_Entry_Tile_Geometry_Builder,
		^mln_engine.Resource_Decode_Builder,
		^mln_engine.Engine_Hit_Cx,
		^Host_Frame_Query_Cx,
		^Host_Expr_Compile_Cx,
		^mln_style.Style,
		^mln_engine.Transform_Planner,
		^mln_engine.Transform_Context,
		^mln_engine.Transform_Edits,
		^mln_engine.After_Gpu,
	}

	@(private)
	Borrowed_Entry_Tile_Geometry :: distinct ^mln_engine.Dynamic_Bucket

	@(private)
	Borrowed_Entry_Tile_Geometry_Builder :: distinct ^mln_engine.Dynamic_Bucket

	// A thread's calls. Its memory is from `support.heap_allocator()`.
	@(private = "file")
	Call_Stack :: struct {
		entries:       [dynamic]Call_Stack_Entry, // Owned.
		frame_bases:   [dynamic]int, // Owned.
		registrations: [dynamic]Call_Stack_Registration, // Owned.
	}

	// A handle and what it names.
	@(private = "file")
	Call_Stack_Entry :: struct {
		handle: u64,
		entry:  Borrowed_Entry,
	}

	// A registration scope, and the depth of the frame that it belongs to.
	@(private = "file")
	Call_Stack_Registration :: struct {
		depth: int,
		scope: Registration_Scope,
	}

	@(private = "file", require_results)
	call_stack_make :: proc() -> Call_Stack {
		allocator := support.heap_allocator()
		return Call_Stack {
			entries = make([dynamic]Call_Stack_Entry, allocator),
			frame_bases = make([dynamic]int, allocator),
			registrations = make([dynamic]Call_Stack_Registration, allocator),
		}
	}

	// Runs as the stack's thread ends.
	@(private = "file")
	call_stack_destroy :: proc(self: ^Call_Stack) {
		delete(self.entries)
		delete(self.frame_bases)
		delete(self.registrations)
		self^ = {}
	}

	// No pointer into it is held across a guest or host callback.
	@(private = "file", thread_local)
	thread_call_stack: Call_Stack

	// Whether `call_stack_destroy` is registered to run as this thread ends.
	@(private = "file", thread_local)
	call_stack_registered: bool

	// The calling thread's call stack. The first use on a thread makes it and
	// registers `call_stack_destroy` with `support.thread_destructor_register`.
	@(private = "file")
	call_stack :: proc() -> ^Call_Stack {
		if !call_stack_registered {
			call_stack_registered = true
			thread_call_stack = call_stack_make()
			support.thread_destructor_register({
				run = proc(data: rawptr) {
					call_stack_destroy(&thread_call_stack)
					call_stack_registered = false
				},
			})
		}
		return &thread_call_stack
	}

	// Scope pushing a call frame onto the current thread's flat stack and
	// truncating it unconditionally on destroy so borrowed handles can never outlive
	// their synchronous callback. It belongs to the thread that entered it: write
	// `defer call_scope_destroy(&scope)` on the line after it is entered.
	@(private)
	Call_Scope :: struct {
		has_registration: bool,
	}

	@(private, require_results)
	call_scope_enter :: proc() -> Call_Scope {
		stack := call_stack()
		base := len(stack.entries)
		append(&stack.frame_bases, base)
		return Call_Scope{has_registration = false}
	}

	// Borrows both until the scope ends.
	@(private, require_results)
	call_scope_enter_registration :: proc(builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load) -> Call_Scope {
		stack := call_stack()
		base := len(stack.entries)
		depth := len(stack.frame_bases)
		append(&stack.frame_bases, base)
		append(
			&stack.registrations,
			Call_Stack_Registration{depth, Registration_Scope{builder = builder, staged = staged}},
		)
		return Call_Scope{has_registration = true}
	}

	// The new handle of `entry`, which `self`, a witness of an active scope on the
	// stack, ends.
	@(private, require_results)
	call_scope_register :: proc(self: ^Call_Scope, entry: Borrowed_Entry) -> u64 {
		id := next_handle()
		append(&call_stack().entries, Call_Stack_Entry{id, entry})
		return id
	}

	// Pops the frame. Called once, by the scope's `defer`.
	@(private)
	call_scope_destroy :: proc(self: ^Call_Scope) {
		stack := call_stack()
		if base, ok := pop_safe(&stack.frame_bases); ok {
			resize(&stack.entries, base)
		}
		if self.has_registration {
			pop_safe(&stack.registrations)
		}
	}

	// Inserts an additional borrowed handle into the currently active call frame
	// (for example when `HOST_OP_FRAME_INFO` returns a `view_handle`, or
	// `HOST_OP_PREPARE_CX_INFO` returns `tile_handles` / `resources_handle`).
	@(private)
	push_borrowed :: proc(entry: Borrowed_Entry) -> (handle: u64, err: Error) {
		id := next_handle()
		stack := call_stack()
		if len(stack.frame_bases) == 0 {
			return 0, error_invalid_state("no active plugin call scope")
		}
		append(&stack.entries, Call_Stack_Entry{id, entry})
		return id, nil
	}

	@(private)
	lookup_borrowed :: proc(handle: u64) -> (entry: Borrowed_Entry, ok: bool) {
		if handle == 0 {
			return {}, false
		}
		stack := call_stack()
		if len(stack.frame_bases) == 0 {
			return {}, false
		}
		base := stack.frame_bases[len(stack.frame_bases) - 1]
		#reverse for borrowed in stack.entries[base:] {
			if borrowed.handle == handle {
				return borrowed.entry, true
			}
		}
		return {}, false
	}

	// The load that the running entry call registers with: valid until that call
	// returns. An error outside an entry call, and in a call nested in one.
	@(private)
	registration_scope :: proc() -> (builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load, err: Error) {
		stack := call_stack()
		depth := len(stack.frame_bases) - 1
		if len(stack.registrations) == 0 || stack.registrations[len(stack.registrations) - 1].depth != depth {
			return nil, nil, error_invalid_state("registration opcodes are only valid inside mln_plugin_entry")
		}
		registration := stack.registrations[len(stack.registrations) - 1].scope
		return registration.builder, registration.staged, nil
	}

	// Global (any-thread) and render-thread owned handle tables

	// Handle map associating each persistent host handle with the `Handle_Owner`
	// that created or received it, enforcing ownership on lookup, mutation, and
	// release.
	@(private)
	Owned_Handle_Map :: struct($T: typeid) {
		entries:   map[u64]Owned_Handle_Map_Entry(T), // Owned.
		destroy_t: proc(value: ^T), // nil when `T` owns nothing.
	}

	@(private)
	Owned_Handle_Map_Entry :: struct($T: typeid) {
		owner:  Handle_Owner,
		object: T, // Owned.
	}

	// Returns memory from `allocator`; free it with `owned_handle_map_destroy`.
	@(private, require_results)
	owned_handle_map_make :: proc(
		$T: typeid,
		destroy_t: proc(value: ^T),
		allocator := context.allocator,
	) -> Owned_Handle_Map(T) {
		return Owned_Handle_Map(T){entries = make(map[u64]Owned_Handle_Map_Entry(T), allocator), destroy_t = destroy_t}
	}

	@(private)
	owned_handle_map_destroy :: proc(self: ^Owned_Handle_Map($T)) {
		entries := self.entries
		self.entries = nil
		if self.destroy_t != nil {
			for _, &entry in entries {
				self.destroy_t(&entry.object)
			}
		}
		delete(entries)
	}

	// Takes ownership of `value`.
	@(private)
	owned_handle_map_insert :: proc(self: ^Owned_Handle_Map($T), owner: Handle_Owner, id: u64, value: T) {
		if self.destroy_t != nil {
			if replaced, ok := &self.entries[id]; ok {
				self.destroy_t(&replaced.object)
			}
		}
		self.entries[id] = Owned_Handle_Map_Entry(T){owner, value}
	}

	// Nil when `owner` has no handle `id`. Borrowed: valid until the map
	// changes.
	@(private, require_results)
	owned_handle_map_get :: proc(self: ^Owned_Handle_Map($T), owner: Handle_Owner, id: u64) -> ^T {
		entry, ok := &self.entries[id]
		if !ok || entry.owner != owner {
			return nil
		}
		return &entry.object
	}

	// The caller owns `value`.
	@(private)
	owned_handle_map_remove :: proc(
		self: ^Owned_Handle_Map($T),
		owner: Handle_Owner,
		id: u64,
	) -> (
		value: T,
		ok: bool,
	) {
		entry, found := self.entries[id]
		if !found || entry.owner != owner {
			return {}, false
		}
		delete_key(&self.entries, id)
		return entry.object, true
	}

	when ODIN_TEST {
		// Returns memory from `allocator`; the caller owns the list and its values.
		@(private)
		owned_handle_map_drain_owner :: proc(
			self: ^Owned_Handle_Map($T),
			owner: Handle_Owner,
			allocator := context.allocator,
		) -> []T {
			keys := make([dynamic]u64, context.temp_allocator)
			for id, entry in self.entries {
				if entry.owner == owner {
					append(&keys, id)
				}
			}
			drained := make([dynamic]T, 0, len(keys), allocator)
			for id in keys {
				if value, ok := owned_handle_map_remove(self, owner, id); ok {
					append(&drained, value)
				}
			}
			return drained[:]
		}

		@(private, require_results)
		owned_handle_map_contains_key :: proc(self: ^Owned_Handle_Map($T), id: u64) -> bool {
			return id in self.entries
		}

		// Removes and destroys all persistent host handles owned by `owner`
		// across both global and render-thread handle tables, always destroying
		// values outside the table locks to avoid reentrancy deadlocks.
		@(private)
		drain_owner_handles :: proc(owner: Handle_Owner) {
			list_destroy :: proc(values: []$T, destroy_t: proc(value: ^T)) {
				for &value in values {
					destroy_t(&value)
				}
				delete(values, context.allocator)
			}

			global := global_handles()
			sync.mutex_lock(&global.mutex)
			tables := &global.global_handle_tables
			programs := owned_handle_map_drain_owner(&tables.programs, owner)
			loaded := owned_handle_map_drain_owner(&tables.loaded_resources, owner)
			weak := owned_handle_map_drain_owner(&tables.weak_resources, owner)
			exprs := owned_handle_map_drain_owner(&tables.compiled_exprs, owner)
			after_gpus := owned_handle_map_drain_owner(&tables.after_gpus, owner)
			sync.mutex_unlock(&global.mutex)
			delete(programs, context.allocator)
			list_destroy(loaded, tables.loaded_resources.destroy_t)
			list_destroy(weak, tables.weak_resources.destroy_t)
			list_destroy(exprs, tables.compiled_exprs.destroy_t)
			list_destroy(after_gpus, tables.after_gpus.destroy_t)

			render := render_handles()
			vertex_buffers := owned_handle_map_drain_owner(&render.vertex_buffers, owner)
			index_buffers := owned_handle_map_drain_owner(&render.index_buffers, owner)
			textures := owned_handle_map_drain_owner(&render.textures, owner)
			targets := owned_handle_map_drain_owner(&render.targets, owner)
			paint_attributes := owned_handle_map_drain_owner(&render.paint_attributes, owner)
			meshes := owned_handle_map_drain_owner(&render.meshes, owner)
			ground_heights := owned_handle_map_drain_owner(&render.ground_heights, owner)
			list_destroy(vertex_buffers, render.vertex_buffers.destroy_t)
			list_destroy(index_buffers, render.index_buffers.destroy_t)
			list_destroy(textures, render.textures.destroy_t)
			list_destroy(targets, render.targets.destroy_t)
			list_destroy(paint_attributes, render.paint_attributes.destroy_t)
			list_destroy(meshes, render.meshes.destroy_t)
			list_destroy(ground_heights, render.ground_heights.destroy_t)
		}
	}

	@(private)
	Global_Handle_Tables :: struct {
		programs:         Owned_Handle_Map(^mln_gfx.Program), // Owned. Each Borrowed: static.
		loaded_resources: Owned_Handle_Map(^Host_Loaded_Resource), // Owned. Each Strong.
		weak_resources:   Owned_Handle_Map(support.Weak(mln_engine.Layer_Resource)), // Owned. Each Weak.
		compiled_exprs:   Owned_Handle_Map(^mln_engine.Shared_Engine_Compiled_Expr), // Owned. Each Strong.
		after_gpus:       Owned_Handle_Map(mln_engine.Send_After_Gpu), // Owned.
	}

	// Returns memory from `allocator`; the process keeps it.
	@(private = "file", require_results)
	global_handle_tables_make :: proc(allocator := context.allocator) -> Global_Handle_Tables {
		return Global_Handle_Tables {
			programs = owned_handle_map_make(^mln_gfx.Program, nil, allocator),
			loaded_resources = owned_handle_map_make(
				^Host_Loaded_Resource,
				proc(value: ^^Host_Loaded_Resource) {support.arc_release(value^)},
				allocator,
			),
			weak_resources = owned_handle_map_make(
				support.Weak(mln_engine.Layer_Resource),
				proc(value: ^support.Weak(mln_engine.Layer_Resource)) {support.weak_release(value)},
				allocator,
			),
			compiled_exprs = owned_handle_map_make(
				^mln_engine.Shared_Engine_Compiled_Expr,
				proc(value: ^^mln_engine.Shared_Engine_Compiled_Expr) {support.arc_release(value^)},
				allocator,
			),
			after_gpus = owned_handle_map_make(
				mln_engine.Send_After_Gpu,
				proc(value: ^mln_engine.Send_After_Gpu) {mln_engine.send_after_gpu_destroy(value)},
				allocator,
			),
		}
	}

	@(private = "file")
	global_handle_state: struct {
		once:                 sync.Once,
		mutex:                sync.Mutex,
		// From `support.process_allocator()`, never freed.
		global_handle_tables: Global_Handle_Tables, // guarded by mutex
	}

	// The library's handle tables, which the first call makes.
	@(private)
	global_handles :: proc() -> ^type_of(global_handle_state) {
		sync.once_do(&global_handle_state.once, proc() {
			global_handle_state.global_handle_tables = global_handle_tables_make(support.process_allocator())
		})
		return &global_handle_state
	}

	// Removes a handle from `global_handles` and destroys the value outside the
	// lock, so that a destroy that releases handles cannot deadlock.
	@(private, require_results)
	release_global_handle :: proc(
		owner: Handle_Owner,
		handle: u64,
		map_: proc(tables: ^Global_Handle_Tables) -> ^Owned_Handle_Map($T),
	) -> Host_Reply {
		if handle != 0 {
			global := global_handles()
			sync.mutex_lock(&global.mutex)
			table := map_(&global.global_handle_tables)
			destroy_t := table.destroy_t
			removed, ok := owned_handle_map_remove(table, owner, handle)
			sync.mutex_unlock(&global.mutex)
			if ok && destroy_t != nil {
				destroy_t(&removed)
			}
		}
		return {}
	}

	@(private)
	Render_Handle_Tables :: struct {
		vertex_buffers:   Owned_Handle_Map(mln_engine.Vertex_Buffer), // Owned.
		index_buffers:    Owned_Handle_Map(mln_engine.Index_Buffer), // Owned.
		textures:         Owned_Handle_Map(mln_engine.Texture), // Owned.
		targets:          Owned_Handle_Map(mln_engine.Target), // Owned.
		paint_attributes: Owned_Handle_Map(mln_engine.Paint_Attributes), // Owned.
		meshes:           Owned_Handle_Map(mln_engine.Objects_Mesh), // Owned.
		ground_heights:   Owned_Handle_Map(mln_engine.Ground_Heights), // Owned.
	}

	// Returns memory from `allocator`; free it with `render_handle_tables_destroy`.
	@(private = "file", require_results)
	render_handle_tables_make :: proc(allocator := context.allocator) -> Render_Handle_Tables {
		return Render_Handle_Tables {
			vertex_buffers = owned_handle_map_make(
				mln_engine.Vertex_Buffer,
				proc(value: ^mln_engine.Vertex_Buffer) {mln_engine.vertex_buffer_destroy(value)},
				allocator,
			),
			index_buffers = owned_handle_map_make(
				mln_engine.Index_Buffer,
				proc(value: ^mln_engine.Index_Buffer) {mln_engine.store_shared_destroy(value)},
				allocator,
			),
			textures = owned_handle_map_make(
				mln_engine.Texture,
				proc(value: ^mln_engine.Texture) {mln_engine.store_shared_destroy(value)},
				allocator,
			),
			targets = owned_handle_map_make(
				mln_engine.Target,
				proc(value: ^mln_engine.Target) {mln_engine.target_destroy(value)},
				allocator,
			),
			paint_attributes = owned_handle_map_make(
				mln_engine.Paint_Attributes,
				proc(value: ^mln_engine.Paint_Attributes) {mln_engine.paint_attributes_destroy(value)},
				allocator,
			),
			meshes = owned_handle_map_make(
				mln_engine.Objects_Mesh,
				proc(value: ^mln_engine.Objects_Mesh) {mln_engine.objects_mesh_destroy(value)},
				allocator,
			),
			ground_heights = owned_handle_map_make(
				mln_engine.Ground_Heights,
				proc(value: ^mln_engine.Ground_Heights) {mln_engine.ground_heights_destroy(value)},
				allocator,
			),
		}
	}

	// Runs as the tables' thread ends.
	@(private = "file")
	render_handle_tables_destroy :: proc(self: ^Render_Handle_Tables) {
		owned_handle_map_destroy(&self.vertex_buffers)
		owned_handle_map_destroy(&self.index_buffers)
		owned_handle_map_destroy(&self.textures)
		owned_handle_map_destroy(&self.targets)
		owned_handle_map_destroy(&self.paint_attributes)
		owned_handle_map_destroy(&self.meshes)
		owned_handle_map_destroy(&self.ground_heights)
	}

	// From `support.heap_allocator()`.
	@(private = "file", thread_local)
	thread_render_handles: Render_Handle_Tables

	// Whether this thread made its tables, and registered
	// `render_handle_tables_destroy` to run as it ends.
	@(private = "file", thread_local)
	render_handles_registered: bool

	// The calling thread's tables, made by its first use and freed as it ends.
	// An entry's pointer is valid until its map changes: hold none across a
	// host or guest callback, or across the destroy of a value that may reach
	// the tables.
	@(private)
	render_handles :: proc() -> ^Render_Handle_Tables {
		if !render_handles_registered {
			render_handles_registered = true
			thread_render_handles = render_handle_tables_make(support.heap_allocator())
			support.thread_destructor_register({
				run = proc(data: rawptr) {
					render_handle_tables_destroy(&thread_render_handles)
					render_handles_registered = false
				},
			})
		}
		return &thread_render_handles
	}

	// Removes a handle from `render_handles` and destroys the value once no
	// pointer into the tables is held.
	@(private, require_results)
	release_render_handle :: proc(
		owner: Handle_Owner,
		handle: u64,
		map_: proc(tables: ^Render_Handle_Tables) -> ^Owned_Handle_Map($T),
	) -> Host_Reply {
		if handle != 0 {
			table := map_(render_handles())
			destroy_t := table.destroy_t
			removed, ok := owned_handle_map_remove(table, owner, handle)
			if ok && destroy_t != nil {
				destroy_t(&removed)
			}
		}
		return {}
	}

	// Takes ownership of `tex`.
	@(private, require_results)
	insert_texture_handle :: proc(owner: Handle_Owner, tex: mln_engine.Texture) -> mln_plugin_abi.Texture_Info_Reply {
		tex := tex
		id := tex.holder.id
		return {handle = insert_render_handle(owner, tex, textures_of), id = id}
	}

	// Takes ownership of `texture`.
	@(private)
	optional_texture_reply :: proc(
		owner: Handle_Owner,
		texture: Maybe(mln_engine.Texture),
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		info: Maybe(mln_plugin_abi.Texture_Info_Reply)
		if tex, ok := texture.?; ok {
			info = insert_texture_handle(owner, tex)
		}
		return host_reply_wire(&info)
	}

	// Shared conversion helpers

	@(private)
	overscaled_tile_id :: proc(id: mln_plugin_abi.Wire_Tile_Id) -> (value: mln_engine.Overscaled_Tile_ID, err: Error) {
		canonical := canonical_tile_id(id.canonical_z, id.canonical_x, id.canonical_y) or_return
		overscaled_z, z_ok := support.try_int_cast(u8, id.overscaled_z)
		if !z_ok {
			return {}, error_invalid_argument("tile_id.overscaled_z out of range")
		}
		wrap, wrap_ok := support.try_int_cast(i16, id.wrap)
		if !wrap_ok {
			return {}, error_invalid_argument("tile_id.wrap out of range")
		}
		tile_id, tile_err := mln_engine.overscaled_tile_id_try_make(overscaled_z, wrap, canonical)
		error_from_error(tile_err) or_return
		return tile_id, nil
	}

	@(private)
	unwrapped_tile_id :: proc(id: mln_plugin_abi.Wire_Tile_Id) -> (value: mln_engine.Unwrapped_Tile_ID, err: Error) {
		canonical := canonical_tile_id(id.canonical_z, id.canonical_x, id.canonical_y) or_return
		wrap, wrap_ok := support.try_int_cast(i16, id.wrap)
		if !wrap_ok {
			return {}, error_invalid_argument("tile_id.wrap out of range")
		}
		return mln_engine.Unwrapped_Tile_ID{wrap, canonical}, nil
	}

	@(private, require_results)
	from_overscaled_tile_id :: proc(id: mln_engine.Overscaled_Tile_ID) -> mln_plugin_abi.Wire_Tile_Id {
		return mln_plugin_abi.Wire_Tile_Id {
			overscaled_z = u32(id.overscaled_z),
			wrap = i32(id.wrap),
			canonical_z = u32(id.canonical.z),
			canonical_x = id.canonical.x,
			canonical_y = id.canonical.y,
		}
	}

	@(private, require_results)
	from_color :: proc(color_: mln_style.Color) -> mln_plugin_abi.Wire_Color {
		rgba := mln_style.color_straight_rgba(color_)
		return mln_plugin_abi.Wire_Color{r = rgba[0], g = rgba[1], b = rgba[2], a = rgba[3]}
	}

	@(private)
	validate_color :: proc(r, g, b, a: f32, label: string) -> (value: mln_style.Color, err: Error) {
		if !support.is_finite([4]f32{r, g, b, a}) {
			return {}, error_invalid_argumentf("%s components must be finite", label)
		}
		if !(a >= 0.0 && a <= 1.0) {
			message := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&message, "%s alpha ", label)
			support.write_rust_display_f32(&message, a)
			strings.write_string(&message, " must be in 0.0..=1.0")
			return {}, error_invalid_argument(strings.to_string(message))
		}
		return mln_style.color_rgba(r, g, b, a), nil
	}

	@(private)
	to_color :: proc(color_: mln_plugin_abi.Wire_Color) -> (value: mln_style.Color, err: Error) {
		return validate_color(color_.r, color_.g, color_.b, color_.a, "color")
	}

	@(private, require_results)
	from_projection_variant_pod :: proc(variant: mln_gfx.Projection_Variant) -> mln_plugin_abi.Projection_Variant_Pod {
		switch variant {
		case .Mercator:
			return .Mercator
		case .Globe:
			return .Globe
		case .Terrain:
			return .Mercator_Standing
		case .Globe_Terrain:
			return .Globe_Standing
		}
		return {}
	}

	@(private, require_results)
	to_projection_variant_wire :: proc(variant: mln_plugin_abi.Wire_Projection_Variant) -> mln_gfx.Projection_Variant {
		switch variant {
		case .Mercator:
			return .Mercator
		case .Globe:
			return .Globe
		case .Mercator_Standing:
			return .Terrain
		case .Globe_Standing:
			return .Globe_Terrain
		}
		return {}
	}

	@(private, require_results)
	to_translate_anchor_wire :: proc(alignment: mln_plugin_abi.Wire_Alignment) -> mln_style.Translate_Anchor_Type {
		return .Viewport if alignment == .Viewport else .Map
	}

	@(private, require_results)
	to_translate_anchor_pod :: proc(alignment: mln_plugin_abi.Alignment_Pod) -> mln_style.Translate_Anchor_Type {
		return .Viewport if alignment == .Viewport else .Map
	}

	@(private, require_results)
	wire_color_from_plugin :: proc(color_: mln_plugin.Color) -> mln_plugin_abi.Wire_Color {
		return mln_plugin_abi.Wire_Color{r = color_.r, g = color_.g, b = color_.b, a = color_.a}
	}

	@(private, require_results)
	wire_vec2_from_plugin :: proc(v: [2]f32) -> mln_plugin_abi.Wire_Vec2 {
		return mln_plugin_abi.Wire_Vec2{x = v.x, y = v.y}
	}

	@(private, require_results)
	wire_lat_lng_from_plugin :: proc(ll: mln_plugin.Lat_Lng) -> mln_plugin_abi.Wire_Lat_Lng {
		return mln_plugin_abi.Wire_Lat_Lng{latitude = ll.latitude, longitude = ll.longitude}
	}

	@(private, require_results)
	wire_tile_id_from_plugin :: proc(id: mln_plugin.Tile_Id) -> mln_plugin_abi.Wire_Tile_Id {
		return mln_plugin_abi.Wire_Tile_Id {
			overscaled_z = id.overscaled_z,
			wrap = id.wrap,
			canonical_z = id.canonical_z,
			canonical_x = id.canonical_x,
			canonical_y = id.canonical_y,
		}
	}

	@(private, require_results)
	wire_map_mode_from_plugin :: proc(mode: mln_plugin.Map_Mode) -> mln_plugin_abi.Wire_Map_Mode {
		switch mode {
		case .Continuous:
			return .Continuous
		case .Static:
			return .Static
		case .Tile:
			return .Tile
		}
		return {}
	}

	// Takes ownership of `id`, whose string the result holds.
	@(private, require_results)
	wire_feature_id_from_plugin :: proc(id: mln_plugin.Feature_Id) -> mln_plugin_abi.Wire_Feature_Id {
		switch v in id {
		case u64:
			return v
		case i64:
			return v
		case string:
			return v
		}
		return {}
	}

	@(private, require_results)
	wire_feature_type_from_plugin :: proc(ft: mln_plugin.Feature_Type) -> mln_plugin_abi.Wire_Feature_Type {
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

	@(private, require_results)
	plugin_alignment_from_wire :: proc(alignment: mln_plugin_abi.Wire_Alignment) -> mln_plugin.Alignment {
		return .Viewport if alignment == .Viewport else .Map
	}

	@(private, require_results)
	passes_to_flags :: proc(passes: mln_engine.Passes) -> u32 {
		flags := u32(0)
		if .Opaque in passes {
			flags |= mln_plugin_abi.RENDER_PASS_OPAQUE
		}
		if .Translucent in passes {
			flags |= mln_plugin_abi.RENDER_PASS_TRANSLUCENT
		}
		return flags
	}

	// The passes of the ABI's render pass `flags`; `ok` is false if any flag is
	// unknown.
	@(private, require_results)
	passes_from_flags :: proc(flags: u32) -> (passes: mln_engine.Passes, ok: bool) {
		if flags &~ (mln_plugin_abi.RENDER_PASS_OPAQUE | mln_plugin_abi.RENDER_PASS_TRANSLUCENT) != 0 {
			return
		}
		if flags & mln_plugin_abi.RENDER_PASS_OPAQUE != 0 {
			passes |= {.Opaque}
		}
		if flags & mln_plugin_abi.RENDER_PASS_TRANSLUCENT != 0 {
			passes |= {.Translucent}
		}
		return passes, true
	}

}

// Outside the `when`, as it shadows geo.odin's proc of this name
// (`-vet-when-shadowing`).
@(private = "file")
canonical_tile_id :: proc(z, x, y: u32) -> (value: mln_style.Canonical_Tile_ID, err: Error) {
	canonical_z, ok := support.try_int_cast(u8, z)
	if !ok {
		return {}, error_invalid_argumentf("tile_id.canonical_z %d exceeds maximum 32", z)
	}
	id, id_err := mln_style.canonical_tile_id_make_checked(canonical_z, x, y)
	error_from_error(id_err) or_return
	return id, nil
}
