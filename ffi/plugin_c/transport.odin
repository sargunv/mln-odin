package mln_ffi_plugin_c

// The Plugin ABI's transport: calls of the host through the native function
// table that it hands over, and the procs through which the host calls the
// guest. It links no symbol of `libmaplibre_native_c`. There is no transport
// for WebAssembly.

import "base:runtime"
import "core:bytes"
import "core:fmt"
import "core:slice"
import "core:sync"
import mln_plugin_abi "mln:ffi/plugin_abi"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Takes how the GPU work it waited for ended. Crosses threads.
@(private)
After_Gpu_Callback :: support.Task(mln_plugin.Gpu_End)

// The next handle that `next_guest_handle` gives out.
@(private = "file")
guest_handle_counter: u64 = 1 // atomic

// Allocates a process-wide unique non-zero guest object handle (`u64`).
@(private, require_results)
next_guest_handle :: proc() -> u64 {
	return sync.atomic_add_explicit(&guest_handle_counter, 1, .Relaxed)
}

// What the host answered a call with. Free it with `host_reply_destroy`.
@(private)
Host_Reply :: struct {
	reply:   [dynamic]u8, // Owned.
	payload: [dynamic]u8, // Owned.
}

@(private)
host_reply_destroy :: proc(self: ^Host_Reply) {
	delete(self.reply)
	delete(self.payload)
	self^ = {}
}

// What the guest answers a call of the host with. The zero value is empty; free
// it with `guest_reply_destroy`.
@(private)
Guest_Reply :: struct {
	reply:   mln_plugin_abi.Reply_Bytes, // Owned.
	payload: mln_plugin_abi.Reply_Bytes, // Owned.
}

@(private)
guest_reply_destroy :: proc(self: ^Guest_Reply) {
	mln_plugin_abi.reply_bytes_destroy(&self.reply)
	mln_plugin_abi.reply_bytes_destroy(&self.payload)
}

// Copies `bytes_`.
@(private, require_results)
guest_reply_inline :: proc(bytes_: []u8) -> Guest_Reply {
	return {reply = mln_plugin_abi.reply_bytes_from_slice_inline(bytes_)}
}

// A reply holding the `Wire` encoding of `value`, in a pooled scratch buffer.
@(private)
guest_reply_wire :: proc(value: ^$T) -> (reply: Guest_Reply, err: mln_plugin.Error) {
	buf := mln_plugin_abi.scratch_buf_take()
	defer if err != nil {
		mln_plugin_abi.scratch_buf_destroy(&buf)
	}
	abi_err(mln_plugin_abi.encode_wire_into(value, (^[dynamic]u8)(&buf))) or_return
	return {reply = buf}, nil
}

// What answers a host's calls to one registration: a layer, expression,
// projection, style member or feature transform. Crosses threads.
@(private)
Guest_Registration :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Guest_Registration_VTable,
}

@(private)
Guest_Registration_VTable :: struct {
	// Answers one host-to-guest call. `request` and `payload` are borrowed for the
	// call; free the reply with `guest_reply_destroy`.
	invoke: proc(
		self: ^Guest_Registration,
		host: Host_Client,
		op: mln_plugin_abi.Guest_Op,
		handle: u64,
		request: []u8,
		payload: []u8,
	) -> (
		reply: Guest_Reply,
		err: mln_plugin.Error,
	),
}

// Nil is allowed.
@(private)
guest_registration_release :: proc(self: ^Guest_Registration) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Native transport
//
// A `proc "c"` of this file can run inside another call on its thread, of a
// host in the same process or of this guest: `invoke` during
// `host_client_call_with`, say. So each body, and `run_native_entry`'s,
// opens `runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()` first: it frees what the
// call itself put in temp memory once its reply or diagnostic is written, and
// leaves its caller's alone. None resets temp memory with `free_all`.

@(private = "file")
Native_Host_Call_Fn :: #type proc "c" (
	host_context: rawptr,
	opcode: u32,
	handle: u64,
	request: mln_plugin_abi.Buffer_View,
	payload: mln_plugin_abi.Buffer_View,
	out_reply: ^mln_plugin_abi.Reply_Writer,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status

// Copyable handle to the native host RPC dispatch table.
//
// Crosses threads: `maplibre_plugin_abi.h` guarantees `host->context` and
// `host->call` remain valid for the lifetime of every registration and are safe
// to invoke from any thread permitted by the opcode.
@(private)
Host_Client :: struct {
	context_: rawptr `debug:"context"`, // Borrowed: valid while the host's registrations live.
	call:     Native_Host_Call_Fn,
}

// The host whose call into this guest the calling thread is running, or nil.
// Only `host_scope_guard_enter` sets it.
@(private, thread_local)
active_host: Maybe(Host_Client)

// Makes `host` the calling thread's active host until the caller's scope ends,
// then restores the previous one. Scopes nest.
@(private = "file", deferred_out = host_scope_guard_destroy)
host_scope_guard_enter :: proc(host: Host_Client) -> (previous: Maybe(Host_Client)) {
	previous = active_host
	active_host = host
	return previous
}

@(private = "file")
host_scope_guard_destroy :: proc(previous: Maybe(Host_Client)) {
	active_host = previous
}

// Extracts a validated `Host_Client` from a raw `mln_plugin_host` pointer.
//
// If non-nil, `host` must point to a readable `mln_plugin_host` struct.
@(private)
host_client_from_raw :: proc(host: ^mln_plugin_abi.Plugin_Host) -> (client: Host_Client, err: mln_plugin.Error) {
	if host == nil {
		return {}, mln_plugin.error_invalid_argument("mln_plugin_host pointer is null")
	}
	raw_host := host^
	if int(raw_host.size) < size_of(mln_plugin_abi.Plugin_Host) {
		return {}, mln_plugin.error_invalid_argument("mln_plugin_host.size is too small")
	}
	if raw_host.abi_version != mln_plugin_abi.ABI_VERSION {
		message := fmt.tprintf(
			"unsupported Plugin ABI version %d (expected %d)",
			raw_host.abi_version,
			mln_plugin_abi.ABI_VERSION,
		)
		return {}, mln_plugin.error_unsupported(message)
	}
	if raw_host.call == nil {
		return {}, mln_plugin.error_invalid_argument("mln_plugin_host.call is null")
	}
	return {context_ = raw_host.context_, call = raw_host.call}, nil
}

// Invokes a host opcode and runs `decode(reply, payload, out)` directly on the
// borrowed slices provided by the host reply writer without allocating
// intermediate copies.
//
// `decode` runs at most once: with the host's slices, or with empty ones when
// the host succeeds without a reply. It does not run when the host fails without
// one. A host's error carries its status and diagnostic.
//
// `decode` runs with the caller's context, but inside the host's call, which
// frees the temp memory taken since it began: what it writes to `out` must keep
// nothing there (its error may: it is copied), so its `context.allocator` is
// `host_call_allocator`'s. `out` keeps what `decode` wrote whatever the result
// is, also when the host fails after its reply, so a caller frees one that owns
// memory on an error too.
@(private)
host_client_call_with :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
	$decode: proc(reply: []u8, payload: []u8, out: ^$T) -> mln_plugin.Error,
	out: ^T,
) -> mln_plugin.Error {
	return host_client_call_erased(
		self,
		op,
		handle,
		request,
		payload,
		proc(reply, payload: []u8, out: rawptr) -> mln_plugin.Error {
			return decode(reply, payload, (^T)(out))
		},
		out,
	)
}

// `host_client_call_with` for an operation whose reply says nothing.
@(private)
host_client_call_ignoring_reply :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
) -> mln_plugin.Error {
	return host_client_call_erased(self, op, handle, request, payload, nil, nil)
}

// The body of `host_client_call_with`, compiled once. `decode` nil: the host is
// not asked for its reply.
@(private = "file")
host_client_call_erased :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
	decode: proc(reply, payload: []u8, out: rawptr) -> mln_plugin.Error,
	out: rawptr,
) -> mln_plugin.Error {
	Slot :: struct {
		ctx:     runtime.Context, // the caller's, which `decode` runs in
		decode:  proc(reply, payload: []u8, out: rawptr) -> mln_plugin.Error,
		out:     rawptr, // Borrowed: valid until the call returns.
		decoded: bool, // the host replied, and `err` is what `decode` returned
		err:     mln_plugin.Error, // Owned, from `support.process_allocator()`.
	}

	// Runs inside the host's call, and `decode` in the first one: temp memory
	// taken here is gone by the time the host returns, so the error leaves it.
	collect :: proc "c" (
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
		if !slot.decoded {
			slot.decoded = true
			err := slot.decode(buffer_view_to_slice(reply), buffer_view_to_slice(payload), slot.out)
			slot.err = mln_plugin.error_clone(err, support.process_allocator())
		}
		return .Ok
	}

	slot := Slot {
		ctx    = context,
		decode = decode,
		out    = out,
	}
	slot.ctx.allocator = host_call_allocator()
	defer mln_plugin.error_destroy(&slot.err, support.process_allocator())
	writer := mln_plugin_abi.Reply_Writer {
		context_ = &slot,
		write    = collect,
	}
	// Avoid zeroing the 4 KiB diagnostic buffer on every host RPC call.
	diag: mln_plugin_abi.Diagnostic = ---
	diag.size = size_of(mln_plugin_abi.Diagnostic)
	diag.message[0] = 0
	status := self.call(
		self.context_,
		u32(op),
		handle,
		mln_plugin_abi.buffer_view_from_slice(request),
		mln_plugin_abi.buffer_view_from_slice(payload),
		&writer if decode != nil else nil,
		&diag,
	)
	if status != .Ok {
		// `message[0]` was initialized to 0 and any host diagnostic write is
		// NUL-terminated.
		message := diag.message[:]
		if end := bytes.index_byte(message, 0); end >= 0 {
			message = message[:end]
		}
		return mln_plugin.error_make(mln_plugin.Status(status), support.string_from_utf8_lossy(message))
	}
	if slot.decoded {
		return mln_plugin.error_clone(slot.err, context.temp_allocator)
	}
	if decode == nil {
		return nil
	}
	context = slot.ctx
	return decode(nil, nil, out)
}

// The host's reply and payload, copied to memory from
// `host_call_allocator(allocator)`; free it with `host_reply_destroy`.
@(private)
host_client_call_raw :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
	allocator := context.allocator,
) -> (
	reply: Host_Reply,
	err: mln_plugin.Error,
) {
	reply.reply.allocator = host_call_allocator(allocator)
	reply.payload.allocator = reply.reply.allocator
	err = host_client_call_with(
		self,
		op,
		handle,
		request,
		payload,
		proc(reply, payload: []u8, out: ^Host_Reply) -> mln_plugin.Error {
			append(&out.reply, ..reply)
			append(&out.payload, ..payload)
			return nil
		},
		&reply,
	)
	if err != nil {
		host_reply_destroy(&reply)
	}
	return reply, err
}

// Registers `handler` with the host and returns the registration's id. Takes
// ownership of one strong reference to `handler`: the host releases it with the
// registration, or this call does when the host returns an error. The box the
// host holds it by is from `support.process_allocator()`, since the host may
// release it at any time, on any thread.
@(private)
host_client_register :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	desc_json: []u8,
	handler: ^Guest_Registration,
) -> (
	registration_id: u64,
	err: mln_plugin.Error,
) {
	allocator := support.process_allocator()
	user_data := new_clone(Native_Reg{host = self, handler = handler, allocator = allocator}, allocator)
	callbacks := mln_plugin_abi.Registration_Callbacks {
		size              = size_of(mln_plugin_abi.Registration_Callbacks),
		invoke            = native_invoke_trampoline,
		user_data         = user_data,
		release_user_data = native_release_trampoline,
	}
	// Read only for the duration of the call.
	payload := slice.bytes_from_ptr(&callbacks, size_of(callbacks))
	res, call_err := host_client_call_raw(self, op, 0, desc_json, payload)
	defer host_reply_destroy(&res)
	if call_err != nil {
		// Registration failed, so the host did not take ownership of
		// `user_data`.
		native_reg_destroy(user_data)
		return 0, call_err
	}
	id, abi_error := mln_plugin_abi.decode_u64(res.reply[:])
	return id, abi_err(abi_error)
}

// Queues `callback` on the host's after-GPU list `after_gpu_handle`. Takes
// ownership of `callback`, which runs once, or is discarded unrun when the host
// releases it or returns an error. The box the host holds it by is from
// `support.process_allocator()`, as `host_client_register`'s is.
@(private)
host_client_push_after_gpu :: proc(
	self: Host_Client,
	after_gpu_handle: u64,
	callback: After_Gpu_Callback,
) -> (
	err: mln_plugin.Error,
) {
	callback_id := next_guest_handle()
	allocator := support.process_allocator()
	user_data := new_clone(Native_After_Gpu{host = self, callback = callback, allocator = allocator}, allocator)
	callbacks := mln_plugin_abi.Registration_Callbacks {
		size              = size_of(mln_plugin_abi.Registration_Callbacks),
		invoke            = native_gpu_end_trampoline,
		user_data         = user_data,
		release_user_data = native_gpu_end_release,
	}
	req := mln_plugin_abi.encode_u64(callback_id)
	// Read only for the duration of the call.
	payload := slice.bytes_from_ptr(&callbacks, size_of(callbacks))
	err = host_client_call_ignoring_reply(self, .After_Gpu_Push, after_gpu_handle, req[:], payload)
	if err != nil {
		// Push failed, so the host did not take ownership of `user_data`.
		native_after_gpu_destroy(user_data)
	}
	return err
}

// The `user_data` of a registration: a box the host owns once the registration
// succeeds.
@(private = "file")
Native_Reg :: struct {
	host:      Host_Client,
	handler:   ^Guest_Registration, // Strong.
	allocator: runtime.Allocator, // the box's: `support.process_allocator()`
}

// Releases the handler and frees the box. Nil is allowed.
@(private = "file")
native_reg_destroy :: proc(self: ^Native_Reg) {
	if self == nil {
		return
	}
	guest_registration_release(self.handler)
	free(self, self.allocator)
}

// The `user_data` of a queued after-GPU callback: a box the host owns once the
// push succeeds.
@(private = "file")
Native_After_Gpu :: struct {
	host:      Host_Client,
	mutex:     sync.Mutex,
	// Owned. Empty once taken.
	callback:  After_Gpu_Callback, // guarded by mutex
	allocator: runtime.Allocator, // the box's: `support.process_allocator()`
}

// Discards an unrun callback and frees the box. Nil is allowed.
@(private = "file")
native_after_gpu_destroy :: proc(self: ^Native_After_Gpu) {
	if self == nil {
		return
	}
	support.task_discard(&self.callback)
	free(self, self.allocator)
}

@(private = "file")
native_invoke_trampoline :: proc "c" (
	plugin_data: rawptr,
	opcode: u32,
	handle: u64,
	request: mln_plugin_abi.Buffer_View,
	payload: mln_plugin_abi.Buffer_View,
	out_reply: ^mln_plugin_abi.Reply_Writer,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if plugin_data == nil {
		write_diagnostic(out_diagnostic, "plugin_data is null")
		return .Invalid_Argument
	}
	op, known := mln_plugin_abi.guest_op_from_u32(opcode)
	if !known {
		return .Unsupported
	}
	reply: Guest_Reply
	defer guest_reply_destroy(&reply)
	err: mln_plugin.Error
	{
		// Live until `native_release_trampoline`.
		reg := (^Native_Reg)(plugin_data)
		host_scope_guard_enter(reg.host)
		req_bytes := buffer_view_to_slice(request)
		payload_bytes := buffer_view_to_slice(payload)
		reply, err = reg.handler.vtable.invoke(reg.handler, reg.host, op, handle, req_bytes, payload_bytes)
	}
	if err != nil {
		write_diagnostic(out_diagnostic, err.message)
		return mln_plugin_abi.Status(err.status)
	}
	return write_reply(
		out_reply,
		mln_plugin_abi.reply_bytes_as_slice(&reply.reply),
		mln_plugin_abi.reply_bytes_as_slice(&reply.payload),
	)
}

@(private = "file")
native_release_trampoline :: proc "c" (user_data: rawptr) {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	native_reg_destroy((^Native_Reg)(user_data))
}

@(private = "file")
native_gpu_end_trampoline :: proc "c" (
	plugin_data: rawptr,
	opcode: u32,
	_handle: u64,
	request: mln_plugin_abi.Buffer_View,
	_payload: mln_plugin_abi.Buffer_View,
	_out_reply: ^mln_plugin_abi.Reply_Writer,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if plugin_data == nil {
		return .Invalid_Argument
	}
	if mln_plugin_abi.Guest_Op(opcode) != .Gpu_End {
		return .Unsupported
	}
	end_pod, abi_error := mln_plugin_abi.gpu_end_pod_from_bytes(buffer_view_to_slice(request))
	if err := abi_err(abi_error); err != nil {
		write_diagnostic(out_diagnostic, err.message)
		return mln_plugin_abi.Status(err.status)
	}
	end := gpu_end_from_pod(end_pod)
	// Live until `native_gpu_end_release`.
	holder := (^Native_After_Gpu)(plugin_data)
	host_scope_guard_enter(holder.host)
	cb: After_Gpu_Callback
	if sync.guard(&holder.mutex) {
		cb = holder.callback
		holder.callback = {}
	}
	// A no-op once the callback is taken.
	support.task_run(&cb, end)
	return .Ok
}

@(private = "file")
native_gpu_end_release :: proc "c" (user_data: rawptr) {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	native_after_gpu_destroy((^Native_After_Gpu)(user_data))
}

// Runs a plugin's `register` over the host's C arguments, for the `proc "c"`
// entry point that calls it (see the package's doc in lib.odin). `register`
// runs at most once, with `data` if it takes one, inside this call's
// temp-memory guard: what it puts in temp memory does not outlive the call.
//
// `host`, `config` and `out_diagnostic` must satisfy the `mln_plugin_entry_fn`
// contract from `maplibre_plugin_abi.h`.
run_native_entry :: proc {
	run_native_entry_plain,
	run_native_entry_data,
}

run_native_entry_plain :: proc(
	host: ^mln_plugin_abi.Plugin_Host,
	_user_data: rawptr,
	config: mln_plugin_abi.Buffer_View,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
	register: proc(registrar: ^Plugin_Registrar) -> mln_plugin.Error,
) -> mln_plugin_abi.Status {
	return run_native_entry_data(
		host,
		_user_data,
		config,
		out_diagnostic,
		proc(
			registrar: ^Plugin_Registrar,
			register: proc(registrar: ^Plugin_Registrar) -> mln_plugin.Error,
		) -> mln_plugin.Error {
			return register(registrar)
		},
		register,
	)
}

run_native_entry_data :: proc(
	host: ^mln_plugin_abi.Plugin_Host,
	_user_data: rawptr,
	config: mln_plugin_abi.Buffer_View,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
	register: proc(registrar: ^Plugin_Registrar, data: $D) -> mln_plugin.Error,
	data: D,
) -> mln_plugin_abi.Status {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	client, err := host_client_from_raw(host)
	if err == nil {
		host_scope_guard_enter(client)
		registrar := plugin_registrar_make(client, buffer_view_to_slice(config))
		err = register(&registrar, data)
	}
	if err != nil {
		write_diagnostic(out_diagnostic, err.message)
		return mln_plugin_abi.Status(err.status)
	}
	return .Ok
}

@(private = "file")
write_reply :: proc(out_reply: ^mln_plugin_abi.Reply_Writer, reply: []u8, payload: []u8) -> mln_plugin_abi.Status {
	if out_reply == nil {
		return .Ok
	}
	writer := out_reply^
	if writer.write == nil {
		return .Ok
	}
	return writer.write(
		writer.context_,
		mln_plugin_abi.buffer_view_from_slice(reply),
		mln_plugin_abi.buffer_view_from_slice(payload),
	)
}

// What a host call's reply is allocated from for a caller that asks for
// `allocator`: the same, but the heap for temp memory, which the host frees
// before its call returns and which a plugin may have `context.allocator` set
// to. A caller frees with it what a reply owns, but a `[dynamic]`, which knows
// its allocator.
@(private, require_results)
host_call_allocator :: proc(allocator := context.allocator) -> runtime.Allocator {
	return allocator if allocator != context.temp_allocator else support.heap_allocator()
}

// A copy of `bytes_` in memory from `allocator`.
@(private = "file")
bytes_to_dynamic :: proc(bytes_: []u8, allocator: runtime.Allocator) -> [dynamic]u8 {
	if len(bytes_) == 0 {
		return make([dynamic]u8, allocator)
	}
	return slice.clone_to_dynamic(bytes_, allocator)
}

// The bytes `view` points at, or nil when it is empty. Borrowed: valid as long
// as the host keeps `view`'s.
@(private = "file")
buffer_view_to_slice :: proc(view: mln_plugin_abi.Buffer_View) -> []u8 {
	if view.data == nil || view.size == 0 {
		return nil
	}
	return slice.from_ptr((^u8)(view.data), int(view.size))
}

// Writes `message` NUL-terminated into `out`, cut at a UTF-8 boundary to what
// `out.size` leaves room for. `out` nil is allowed.
@(private = "file")
write_diagnostic :: proc(out: ^mln_plugin_abi.Diagnostic, message: string) {
	if out == nil {
		return
	}
	offset := int(offset_of(mln_plugin_abi.Diagnostic, message))
	size := int(out.size)
	if size <= offset {
		return
	}
	capacity := min(size - offset, mln_plugin_abi.DIAGNOSTIC_MESSAGE_CAPACITY)
	length := min(len(message), capacity - 1)
	// Never before a continuation byte.
	for length > 0 && length < len(message) && message[length] & 0xc0 == 0x80 {
		length -= 1
	}
	copy(out.message[:length], message)
	out.message[length] = 0
}

// Shared typed `Host_Client` RPC helpers

// Sends the `Wire` encoding of `req` and decodes a `Rep` from the reply. What
// `reply` owns and `reply_payload` (a copy of the host's payload) are from
// `host_call_allocator(allocator)`; the caller frees both, `reply` whatever `err`
// is, since a list that failed to decode holds the items before the bad one
// (`mln_plugin_abi.decode_wire`).
@(private)
host_client_call_wire :: proc(
	self: Host_Client,
	$Rep: typeid,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	req: ^$Req,
	payload: []u8,
	allocator := context.allocator,
) -> (
	reply: Rep,
	reply_payload: [dynamic]u8,
	err: mln_plugin.Error,
) {
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	abi_err(mln_plugin_abi.encode_wire_into(req, (^[dynamic]u8)(&req_buf))) or_return
	return host_client_call_decoding_wire(self, Rep, op, handle, req_buf[:], payload, allocator)
}

// `host_client_call_wire` with no request and no payload. The caller frees
// `reply` whatever `err` is here too.
@(private)
host_client_call_wire_no_req :: proc(
	self: Host_Client,
	$Rep: typeid,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	allocator := context.allocator,
) -> (
	reply: Rep,
	reply_payload: [dynamic]u8,
	err: mln_plugin.Error,
) {
	return host_client_call_decoding_wire(self, Rep, op, handle, nil, nil, allocator)
}

// `host_client_call_wire` over a request that is encoded already.
@(private = "file")
host_client_call_decoding_wire :: proc(
	self: Host_Client,
	$Rep: typeid,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
	allocator: runtime.Allocator,
) -> (
	reply: Rep,
	reply_payload: [dynamic]u8,
	err: mln_plugin.Error,
) {
	Decoded :: struct {
		reply:     Rep,
		payload:   [dynamic]u8,
		allocator: runtime.Allocator, // both fields'
	}
	decoded := Decoded {
		allocator = host_call_allocator(allocator),
	}
	err = host_client_call_with(
		self,
		op,
		handle,
		request,
		payload,
		proc(reply, payload: []u8, out: ^Decoded) -> mln_plugin.Error {
			abi_error: mln_plugin_abi.Abi_Error
			out.reply, abi_error = mln_plugin_abi.decode_wire(Rep, reply, out.allocator)
			abi_err(abi_error) or_return
			out.payload = bytes_to_dynamic(payload, out.allocator)
			return nil
		},
		&decoded,
	)
	if err != nil {
		delete(decoded.payload)
		return decoded.reply, nil, err
	}
	return decoded.reply, decoded.payload, nil
}

// Sends the `Wire` encoding of `req` and returns a copy of the host's payload
// from `host_call_allocator(allocator)`, which the caller frees.
@(private)
host_client_call_wire_no_reply :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	req: ^$Req,
	payload: []u8,
	allocator := context.allocator,
) -> (
	reply_payload: [dynamic]u8,
	err: mln_plugin.Error,
) {
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	abi_err(mln_plugin_abi.encode_wire_into(req, (^[dynamic]u8)(&req_buf))) or_return
	reply_payload.allocator = host_call_allocator(allocator)
	err = host_client_call_with(
		self,
		op,
		handle,
		req_buf[:],
		payload,
		proc(_, payload: []u8, out: ^[dynamic]u8) -> mln_plugin.Error {
			append(out, ..payload)
			return nil
		},
		&reply_payload,
	)
	if err != nil {
		delete(reply_payload)
		return nil, err
	}
	return reply_payload, nil
}

@(private)
host_client_call_u64 :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	request: []u8,
	payload: []u8,
) -> (
	value: u64,
	err: mln_plugin.Error,
) {
	err = host_client_call_with(
		self,
		op,
		handle,
		request,
		payload,
		proc(reply, _: []u8, out: ^u64) -> mln_plugin.Error {
			abi_error: mln_plugin_abi.Abi_Error
			out^, abi_error = mln_plugin_abi.decode_u64(reply)
			return abi_err(abi_error)
		},
		&value,
	)
	return value, err
}

@(private)
host_client_call_wire_u64 :: proc(
	self: Host_Client,
	op: mln_plugin_abi.Host_Op,
	handle: u64,
	req: ^$Req,
	payload: []u8,
) -> (
	value: u64,
	err: mln_plugin.Error,
) {
	req_buf := mln_plugin_abi.scratch_buf_take()
	defer mln_plugin_abi.scratch_buf_destroy(&req_buf)
	abi_err(mln_plugin_abi.encode_wire_into(req, (^[dynamic]u8)(&req_buf))) or_return
	return host_client_call_u64(self, op, handle, req_buf[:], payload)
}

// Releases `handle` with `op`, ignoring the host's error. A no-op on handle 0.
@(private)
host_client_release_handle :: proc(self: Host_Client, op: mln_plugin_abi.Host_Op, handle: u64) {
	if handle != 0 {
		_ = host_client_call_ignoring_reply(self, op, handle, nil, nil)
	}
}

@(private)
host_client_clock_now_ns :: proc(self: Host_Client) -> (now_ns: i64, err: mln_plugin.Error) {
	err = host_client_call_with(self, .Clock_Now_Ns, 0, nil, nil, proc(reply, _: []u8, out: ^i64) -> mln_plugin.Error {
			abi_error: mln_plugin_abi.Abi_Error
			out^, abi_error = mln_plugin_abi.decode_i64(reply)
			return abi_err(abi_error)
		}, &now_ns)
	return now_ns, err
}

// An `mln_plugin_entry_fn` that runs the closure passed in `user_data`, a
// `^Maybe(support.Closure(proc(env: rawptr, registrar: ^Plugin_Registrar) ->
// mln_plugin.Error))`, which it takes: a second call with the same `user_data`
// is an error.
//
// With it a native host or a test in the same process can load a plugin
// (`MLN_PLUGIN_MODULE_KIND_ENTRY_POINT`) without any global state.
//
// `user_data` and what the closure borrows must live for the duration of this
// synchronous call, and `host`, `config` and `out_diagnostic` must satisfy the
// `mln_plugin_entry_fn` contract.
entry_point_closure_trampoline :: proc "c" (
	host: ^mln_plugin_abi.Plugin_Host,
	user_data: rawptr,
	config: mln_plugin_abi.Buffer_View,
	out_diagnostic: ^mln_plugin_abi.Diagnostic,
) -> mln_plugin_abi.Status {
	context = support.thread_context(support.process_allocator())
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	Register :: support.Closure(proc(env: rawptr, registrar: ^Plugin_Registrar) -> mln_plugin.Error)
	err: mln_plugin.Error
	register: Register
	defer support.closure_destroy(&register)
	if user_data == nil {
		err = mln_plugin.error_invalid_argument("entry_point user_data is null")
	} else {
		slot := (^Maybe(Register))(user_data)
		taken: bool
		register, taken = slot.?
		slot^ = nil
		if !taken {
			err = mln_plugin.error_invalid_state("entry_point closure already invoked")
		}
	}
	if err != nil {
		return run_native_entry(
			host,
			nil,
			config,
			out_diagnostic,
			proc(_: ^Plugin_Registrar, err: mln_plugin.Error) -> mln_plugin.Error {return err},
			err,
		)
	}
	return run_native_entry(
		host,
		nil,
		config,
		out_diagnostic,
		proc(registrar: ^Plugin_Registrar, register: Register) -> mln_plugin.Error {
			return register.call(register.env, registrar)
		},
		register,
	)
}
