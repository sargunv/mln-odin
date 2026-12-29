package mln_ffi_c

import "base:runtime"
import "core:slice"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"

// An accepted `mln_completion` delivers one result and then releases its
// `user_data`. If queue disposal prevents delivery, only the queue's
// native cleanup hook can free that data.
//
// A function checks its completion first (`pending_completion_make`) and
// accepts it only once the call succeeds, so a failed call never runs it and
// leaves `user_data` with the caller. An accepted `Completion` that is
// destroyed unresolved delivers `MLN_STATUS_CANCELLED`.

// The generations that a map command's completion reports.
@(private)
Generations :: struct {
	// The first `mln_map_snapshot` generation that includes the change.
	snapshot:      u64,
	// The first render update generation that includes the change.
	render_update: u64,
}

// A completion's result: owned data that lends the callback the C items
// that its function's header names, as `value`, until the callback returns.
//
// `data` points to the value, in a box that the interface owns. The zero value
// is no value, and what goes with an error. Make another with
// `completion_value_make` or the `<type>_completion_value` of its type, and
// free it with `completion_value_destroy`. Crosses threads.
@(private)
Completion_Value :: struct {
	vtable:    ^Completion_Value_VTable, // nil: no value
	data:      rawptr, // Owned: the boxed value.
	allocator: runtime.Allocator, // the box's
}

@(private)
Completion_Value_VTable :: struct {
	// The items of the value that `data` points to (`strided_make`), in it or in
	// temp memory: valid while both are.
	lend:    proc(data: rawptr) -> Strided,
	// Frees what the value that `data` points to owns, but not its box. Nil
	// when it owns nothing.
	destroy: proc(data: rawptr),
}

// Boxes `value` behind `vtable`, whose procs read `data` as a `^V`. Takes
// ownership of `value`. The box is memory from `allocator`, which any thread
// may free to, as is what `value` owns.
@(private, require_results)
completion_value_make :: proc(
	value: $V,
	vtable: ^Completion_Value_VTable,
	allocator := context.allocator,
) -> Completion_Value {
	return Completion_Value{vtable = vtable, data = new_clone(value, allocator), allocator = allocator}
}

@(private)
completion_value_destroy :: proc(self: ^Completion_Value) {
	if self.vtable == nil {
		return
	}
	if self.vtable.destroy != nil {
		self.vtable.destroy(self.data)
	}
	free(self.data, self.allocator)
	self^ = {}
}

// The value of a command that has none.
@(private)
no_value :: proc(_: struct{}) -> Completion_Value {
	return {}
}

// The items, which stay valid while the value and the temp memory of this
// thread do. A result without a value has none, so `value` is null.
@(private, require_results)
completion_value_lend :: proc(self: ^Completion_Value) -> Strided {
	return self.vtable.lend(self.data) if self.vtable != nil else {}
}

// Text: `value` is one `mln_buffer_view`, which ends before a NUL.
//
// `data` is a `^Lent_Text`.
@(private = "file")
lent_text_lend :: proc(data: rawptr) -> Strided {
	return strided_temp(lent_text_view((^Lent_Text)(data)))
}

@(private = "file", rodata)
lent_text_vtable := Completion_Value_VTable {
	lend = lent_text_lend,
	destroy = proc(data: rawptr) {lent_text_destroy((^Lent_Text)(data))},
}

// `text` as a completion's value. Takes ownership of `text`.
@(private, require_results)
lent_text_completion_value :: proc(text: Lent_Text, allocator := context.allocator) -> Completion_Value {
	return completion_value_make(text, &lent_text_vtable, allocator)
}

// One C struct of the header's result type, a copy of it. `data` is a `^T`.
@(private = "file")
plain_lend :: proc($T: typeid, data: rawptr) -> Strided {
	return strided_make(slice.from_ptr((^T)(data), 1))
}

// The vtable of a C struct `T` that owns nothing.
@(private = "file", require_results)
plain_vtable :: proc($T: typeid) -> ^Completion_Value_VTable {
	@(static, rodata)
	vtable := Completion_Value_VTable {
		lend = proc(data: rawptr) -> Strided {return plain_lend(T, data)},
	}
	return &vtable
}

// `value` as a completion's value.
@(private, require_results)
plain_completion_value :: proc(value: $T, allocator := context.allocator) -> Completion_Value {
	return completion_value_make(value, plain_vtable(T), allocator)
}

// One C struct of the header's result type, or none: `value` points to a
// copy of it, or is null.
//
// `data` is a `^Maybe(T)`.
@(private = "file")
maybe_lend :: proc($T: typeid, data: rawptr) -> Strided {
	plain, ok := &(^Maybe(T))(data).?
	return strided_make(slice.from_ptr(plain, 1)) if ok else {}
}

// The vtable of a `Maybe(T)`, whose C struct owns nothing.
@(private = "file", require_results)
maybe_vtable :: proc($T: typeid) -> ^Completion_Value_VTable {
	@(static, rodata)
	vtable := Completion_Value_VTable {
		lend = proc(data: rawptr) -> Strided {return maybe_lend(T, data)},
	}
	return &vtable
}

// `value` as a completion's value.
@(private, require_results)
maybe_completion_value :: proc(value: Maybe($T), allocator := context.allocator) -> Completion_Value {
	return completion_value_make(value, maybe_vtable(T), allocator)
}

// A fixed array of C structs of the header's result type: `value` points to
// its elements.
//
// `data` is a `^[N]T`.
@(private = "file")
array_lend :: proc($N: int, $T: typeid, data: rawptr) -> Strided {
	return strided_make((^[N]T)(data)[:])
}

// The vtable of `[N]T`, whose C structs own nothing.
@(private = "file", require_results)
array_vtable :: proc($N: int, $T: typeid) -> ^Completion_Value_VTable {
	@(static, rodata)
	vtable := Completion_Value_VTable {
		lend = proc(data: rawptr) -> Strided {return array_lend(N, T, data)},
	}
	return &vtable
}

// `value` as a completion's value.
@(private, require_results)
array_completion_value :: proc(value: [$N]$T, allocator := context.allocator) -> Completion_Value {
	return completion_value_make(value, array_vtable(N, T), allocator)
}

// A count or a level: `value` is one `uint32_t`.
//
// `data` is a `^u32`.
@(private = "file")
u32_lend :: proc(data: rawptr) -> Strided {
	return strided_make(slice.from_ptr((^u32)(data), 1))
}

@(private = "file", rodata)
u32_vtable := Completion_Value_VTable {
	lend = u32_lend,
}

// `value` as a completion's value.
@(private, require_results)
u32_completion_value :: proc(value: u32, allocator := context.allocator) -> Completion_Value {
	return completion_value_make(value, &u32_vtable, allocator)
}

// Never nil in a `Sink`.
@(private = "file")
Callback :: mln_completion_callback

// Owned by a `Pending_Completion` or a `Completion`.
@(private = "file")
Sink :: struct {
	callback: Callback,
	data:     Callback_Data, // Owned.
	release:  mln_user_data_release, // nil: none
	queue:    ^Queue, // Strong. Nil: the callback runs at once.
}

// Releases the user data, once it is owned, through the queue's abandon hook.
@(private = "file")
sink_destroy :: proc(self: ^Sink) {
	callback_data_destroy(&self.data)
	support.arc_release(self.queue)
	self^ = {}
}

// Delivers `value`, or an `err` that isn't nil. Takes ownership of `self` and
// `value`, and borrows `err`, which a queued call has a copy of.
@(private = "file")
sink_deliver :: proc(self: Sink, value: Completion_Value, err: Error, generations: Generations) {
	Captures :: struct {
		callback:    Callback,
		data:        Callback_Data, // Owned.
		release:     mln_user_data_release, // nil: none
		value:       Completion_Value, // Owned.
		// Owned when `allocator` is set, else Borrowed: valid for the call.
		err:         Error,
		generations: Generations,
		allocator:   runtime.Allocator,
	}
	run :: proc(captured: ^Captures) {
		if exiting() {
			return
		}
		user_data := callback_data_take(&captured.data)
		invoke(captured.callback, user_data, &captured.value, captured.err, captured.generations)
		if captured.release != nil && !exiting() {
			// The host's release function, once, after the last call of the
			// completion.
			captured.release(rawptr(user_data))
		}
	}
	destroy :: proc(captured: ^Captures) {
		callback_data_destroy(&captured.data)
		completion_value_destroy(&captured.value)
		if captured.allocator.procedure != nil {
			error_destroy(&captured.err, captured.allocator)
		}
	}
	captures := Captures {
		callback    = self.callback,
		data        = self.data,
		release     = self.release,
		value       = value,
		err         = err,
		generations = generations,
	}
	if self.queue == nil {
		run(&captures)
		destroy(&captures)
		return
	}
	captures.allocator = self.queue.arc.allocator
	captures.err = error_clone(err, captures.allocator)
	queue_push(self.queue, support.job_make(captures, run, destroy, captures.allocator))
	support.arc_release(self.queue)
}

// Calls the host's completion callback with `value`, or an `err` that isn't
// nil, both borrowed for the call.
@(private = "file")
invoke :: proc(
	callback: Callback,
	user_data: User_Data,
	value: ^Completion_Value,
	err: Error,
	generations: Generations,
) {
	status := mln_status.OK
	diagnostic: Lent_Text // Owned: in temp memory.
	items: Strided
	if err != nil {
		status = error_status(err)
		diagnostic = lent_text_make(err.message, context.temp_allocator)
	} else {
		items = completion_value_lend(value)
	}
	result := mln_completion_result {
		size                     = size_of(mln_completion_result),
		status                   = status,
		value_size               = items.stride,
		generation               = generations.snapshot,
		render_update_generation = generations.render_update,
		diagnostic               = lent_text_view(&diagnostic),
		value                    = items.items,
		value_count              = uint(items.count),
	}
	// The host's completion callback with its user data, and a result whose
	// views stay valid until it returns.
	callback(rawptr(user_data), &result)
}

// A checked completion that its function hasn't accepted yet. Destroying it
// runs nothing and releases nothing: write `defer
// pending_completion_destroy(&pending)`, and zero one that is moved on.
@(private)
Pending_Completion :: distinct Sink // Owned.

@(private)
pending_completion_destroy :: proc(self: ^Pending_Completion) {
	sink_destroy((^Sink)(self))
}

// Checks a host's completion.
//
// `descriptor` is null or points to a readable `mln_completion` of the
// size it declares.
@(private, require_results)
pending_completion_make :: proc(descriptor: ^mln_completion) -> (value: Pending_Completion, err: Error) {
	if descriptor == nil {
		return {}, error_invalid_argument("completion must not be null")
	}
	checked := read_sized(descriptor) or_return
	if checked.callback == nil {
		return {}, error_invalid_argument("completion requires a callback")
	}
	queue_ := resolve_queue(checked.queue) or_return
	user_data := User_Data(checked.user_data)
	// The result owns the user data, even without a release, so a queue
	// that never runs it reports the user data abandoned.
	data := Callback_Data {
		user_data = user_data,
		release   = queue_.abandon if queue_ != nil else nil,
	}
	return Pending_Completion{checked.callback, data, checked.release_user_data, queue_}, nil
}

// As `pending_completion_make`, for a command, whose caller passes null when it
// doesn't need the result. The result is nil then.
@(private, require_results)
pending_completion_optional :: proc(descriptor: ^mln_completion) -> (value: Maybe(Pending_Completion), err: Error) {
	if descriptor == nil {
		return nil, nil
	}
	return pending_completion_make(descriptor) or_return, nil
}

// Commits to running the completion once. Takes ownership of `self`.
@(private, require_results)
pending_completion_accept :: proc(self: Pending_Completion) -> Completion {
	sink := Sink(self)
	callback_data_accept(&sink.data)
	return Completion{sink}
}

// An accepted completion, which runs once: with the result that
// `completion_complete` gives it, or cancelled when it is destroyed. Either may
// run the host's callback on this thread, so hold no library lock while doing
// so. Crosses threads.
@(private)
Completion :: struct {
	sink: Maybe(Sink), // Owned. Nil: it ran.
}

// Delivers the result, `value` or an `err` that isn't nil: to the callback now,
// or through its queue. Takes ownership of `self` and `value`, and borrows
// `err`.
@(private)
completion_complete :: proc(self: Completion, value: Completion_Value, err: Error, generations: Generations) {
	value := value
	if sink, ok := self.sink.?; ok {
		sink_deliver(sink, value, err, generations)
	} else {
		completion_value_destroy(&value)
	}
}

// The call of a `reply`'s `finish`: the command's result, and what the call
// makes of it, the completion's result and generations.
@(private)
Reply_Call :: struct($T: typeid) {
	// The command's result, zero when `result_err` is set. The call takes
	// ownership of it: it comes from `context.allocator`.
	result:      T,
	// Borrowed: valid until the call returns. Nil on success.
	result_err:  mln_style.Error,
	// Written by the call: `value`, which `reply` takes over, or an `err` in
	// temp memory.
	value:       Completion_Value,
	err:         Error,
	generations: Generations,
}

// Builds a runtime `Reply` that delivers a command's result to `pending` once
// it arrives: `finish` turns it into the completion's result and generations on
// the thread that resolves it. If submitting the command fails synchronously,
// the `Reply` is dropped without accepting `pending`.
//
// Takes ownership of `pending` and `finish`, whose memory, as the reply's, any
// thread may free. What nobody asked for (a nil `pending`) is discarded, and a
// failure logged.
@(private, require_results)
reply :: proc(
	pending: Maybe(Pending_Completion),
	finish: support.Task(^Reply_Call($T)),
	allocator := context.allocator,
) -> mln_runtime.Reply(T) {
	Captures :: struct {
		finish:  support.Task(^Reply_Call(T)), // Owned.
		pending: Maybe(Pending_Completion), // Owned.
	}
	return mln_runtime.reply_callback(
		support.task_make(Captures{finish, pending}, proc(captured: ^Captures, result: mln_runtime.Reply_Result(T)) {
				call := Reply_Call(T) {
					result     = result.value,
					result_err = result.err,
				}
				support.task_run(&captured.finish, &call)
				sink: Maybe(Completion)
				if accepted, ok := captured.pending.?; ok {
					captured.pending = nil
					sink = pending_completion_accept(accepted)
				}
				complete_or_log(sink, call.value, call.err, call.generations)
			}, proc(captured: ^Captures) {
				support.task_discard(&captured.finish)
				if unaccepted, ok := &captured.pending.?; ok {
					pending_completion_destroy(unaccepted)
				}
			}, allocator),
	)
}

// Zero-allocation runtime `Reply` for fire-and-forget commands: ignores
// success and logs non-cancellation failures.
@(private, require_results)
discard_reply :: proc($T: typeid) -> mln_runtime.Reply(T) {
	return mln_runtime.reply_discard(T, proc(err: mln_style.Error) {log_discarded(error_from_error(err))})
}

// Delivers a command's result to `sink`. Without a sink, a failure that
// isn't a cancellation is logged as one warning, so it isn't lost.
//
// Takes ownership of `sink` and `value`, and borrows `err`.
@(private)
complete_or_log :: proc(sink: Maybe(Completion), value: Completion_Value, err: Error, generations: Generations) {
	value := value
	if completion, ok := sink.?; ok {
		completion_complete(completion, value, err, generations)
		return
	}
	completion_value_destroy(&value)
	if err != nil {
		log_discarded(err)
	}
}

// Logs the failure of a command whose caller passed no completion as one
// warning, so it isn't lost. A cancellation isn't logged.
@(private)
log_discarded :: proc(err: Error) {
	status_ := error_status(err)
	if status_ != .CANCELLED {
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"discarded command failed",
			{"status", i64(status_)},
			{"error", support.Str(err.message)},
		)
	}
}

// Delivers a cancellation unless it ran.
@(private)
completion_destroy :: proc(self: ^Completion) {
	sink, ok := self.sink.?
	self.sink = nil
	if ok {
		cancelled := error_make(.Cancelled, "asynchronous work was abandoned")
		sink_deliver(sink, {}, cancelled, {})
	}
}
