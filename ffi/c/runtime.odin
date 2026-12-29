package mln_ffi_c

import "core:sync"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"

// `runtime.h`: runtimes, their event handlers, and what applies to every
// runtime in the process, such as the network status.

// The handles of a runtime's maps, by the runtime layer's IDs, which its
// events name. A map's entry goes once its release has delivered the map's
// last events.
@(private)
Map_Handles :: struct {
	mutex:   sync.Mutex,
	handles: map[mln_runtime.Map_Id]u64, // guarded by mutex. Owned.
}

// What a runtime, its event handler and its maps share. Crosses threads.
@(private)
Shared_Map_Handles :: struct {
	using arc:   support.Arc,
	map_handles: Map_Handles,
}

@(private = "file")
shared_map_handles_destroy :: proc(self: ^Shared_Map_Handles) {
	map_handles := &self.map_handles
	delete(map_handles.handles)
	map_handles.handles = nil
}

// Always behind a reference. Crosses threads.
@(private)
Runtime_Object :: struct {
	using arc:  support.Arc,
	runtime:    mln_runtime.Runtime, // Owned.
	maps:       ^Shared_Map_Handles, // Strong.
	keep_alive: Keep_Alive, // Strong.
}

// Destroys the runtime, then lets go of the maps' handles and the registry's
// registrations.
@(private)
runtime_object_destroy :: proc(self: ^Runtime_Object) {
	mln_runtime.runtime_destroy(&self.runtime)
	support.arc_release(self.maps)
	support.arc_release(self.keep_alive)
}

@(private = "file")
runtimes := Handle_Table(Runtime_Object) {
	kind = .Runtime,
}

// The runtime that `runtime_` names. Returns a new strong reference.
@(private, require_results)
runtime_resolve :: proc(runtime_: mln_runtime_) -> (object: ^Runtime_Object, err: Error) {
	return handle_table_get(&runtimes, u64(runtime_))
}

@(private)
mln_runtime_create :: proc(options: ^mln_runtime_options, out_runtime: ^mln_runtime_) -> Error {
	runtime_options: mln_engine.Context_Options // In temp memory: the runtime copies what it keeps.
	registry_handle := mln_registry(NULL)
	if options != nil {
		checked := read_sized(options) or_return
		fields := check_fields(checked.fields, KNOWN_RUNTIME_OPTION_FIELDS, "mln_runtime_options.fields") or_return
		temp := context.temp_allocator
		runtime_options = {
			asset_path = optional_text(checked.asset_path, "mln_runtime_options.asset_path", temp) or_return,
			cache_path = optional_text(checked.cache_path, "mln_runtime_options.cache_path", temp) or_return,
			user_agent = optional_text(checked.user_agent, "mln_runtime_options.user_agent", temp) or_return,
		}
		if .WORKER_THREAD_COUNT in fields {
			if checked.worker_thread_count == 0 {
				return error_invalid_argument("worker_thread_count must be positive")
			}
			runtime_options.worker_thread_count = int(checked.worker_thread_count)
		}
		registry_handle = checked.registry
	}
	registry_: ^mln_engine.Registry // Strong.
	defer support.arc_release(registry_)
	keep_alive: Keep_Alive // Strong.
	defer support.arc_release(keep_alive)
	if registry_handle == NULL {
		registry_, keep_alive = registry(), empty_keep_alive()
	} else {
		entry := registry_resolve(registry_handle) or_return
		registry_, keep_alive = support.arc_clone(entry.registry), support.arc_clone(entry.keep_alive)
		support.arc_release(entry)
	}
	out_handle(out_runtime, "out_runtime") or_return
	// Before the runtime's threads can call the host.
	watch()
	allocator := support.process_allocator()
	created, err := mln_runtime.runtime_with_registry(&runtime_options, registry_, allocator)
	registry_ = nil
	error_from_error(err) or_return
	maps := support.arc_create(
		Shared_Map_Handles{map_handles = {handles = make(map[mln_runtime.Map_Id]u64, allocator)}},
		shared_map_handles_destroy,
		allocator,
	)
	object := Runtime_Object {
		runtime    = created,
		maps       = maps,
		keep_alive = keep_alive,
	}
	keep_alive = nil
	handle := handle_table_insert(&runtimes, support.arc_create(object, runtime_object_destroy, allocator)) or_return
	out_runtime^ = mln_runtime_(handle)
	return nil
}

@(private)
mln_runtime_release :: proc(runtime_: mln_runtime_, completion: ^mln_completion) -> Error {
	pending := pending_completion_make(completion) or_return
	defer pending_completion_destroy(&pending)
	object := runtime_resolve(runtime_) or_return
	defer support.arc_release(object)
	finish_release := support.task_make(
		support.arc_clone(object.keep_alive),
		proc(_: ^Keep_Alive, call: ^Reply_Call(struct {})) {
			call.err = error_from_error(call.result_err)
		},
		proc(keep_alive: ^Keep_Alive) {support.arc_release(keep_alive^)},
		support.process_allocator(),
	)
	reply_ := reply(pending, finish_release, support.process_allocator())
	pending = {}
	error_from_error(mln_runtime.runtime_release(&object.runtime, reply_)) or_return
	// Another release can win the race to the table, and then reported
	// the runtime as released already.
	removed, _ := handle_table_remove(&runtimes, u64(runtime_))
	support.arc_release(removed)
	return nil
}

// Releases `runtime_` without waiting, as `mln_handle_dispose()` does. A
// runtime that was released or disposed already leaves nothing to do.
@(private, require_results)
runtime_dispose :: proc(runtime_: mln_runtime_) -> Error {
	object := handle_table_retire(&runtimes, u64(runtime_)) or_return
	if object == nil {
		return nil
	}
	defer support.arc_release(object)
	return error_from_error(mln_runtime.runtime_dispose(&object.runtime))
}

// Builds a runtime `mln_runtime.Reply` for an optional C completion
// (zero-allocating when `pending` is nil). Takes ownership of `pending`. The
// reply's memory is from `allocator`, which any thread may free to.
@(private, require_results)
command_reply :: proc(
	pending: Maybe(Pending_Completion),
	allocator := context.allocator,
) -> mln_runtime.Reply(struct {}) {
	if pending == nil {
		return discard_reply(struct {})
	}
	finish_command := support.task_from_proc(proc(call: ^Reply_Call(struct {})) {
		call.err = error_from_error(call.result_err)
	})
	return reply(pending, finish_command, allocator)
}

// What a runtime's event handler captures.
@(private = "file")
Event_Handler_Env :: struct {
	runtime:  mln_runtime_,
	callback: mln_runtime_event_callback,
	maps:     ^Shared_Map_Handles, // Strong.
	delivery: ^Shared_Registration, // Strong.
}

// Hands `events` to the host's callback, now or through its queue.
@(private = "file")
deliver_events :: proc(env: rawptr, events: []mln_runtime.Runtime_Event) {
	Captures :: struct {
		callback: mln_runtime_event_callback,
		batch:    Event_Batch, // Owned.
	}
	handler := (^Event_Handler_Env)(env)
	captures := Captures {
		callback = handler.callback,
	}
	// What a queued call keeps, which any thread may free.
	allocator := support.process_allocator()
	if sync.guard(&handler.maps.map_handles.mutex) {
		captures.batch = event_batch_make(events, u64(handler.runtime), handler.maps.map_handles.handles, allocator)
	}
	registration_deliver(
		&handler.delivery.registration,
		support.task_make(
			captures,
			proc(captured: ^Captures, user_data: User_Data) {
				// The host's event callback, with its user data and a batch
				// that stays valid until it returns.
				view := event_batch_lend(&captured.batch)
				captured.callback(rawptr(user_data), &view)
			},
			proc(captured: ^Captures) {event_batch_destroy(&captured.batch)},
			allocator,
		),
	)
}

@(private)
mln_runtime_set_event_handler :: proc(
	runtime_: mln_runtime_,
	handler: ^mln_runtime_event_handler,
	completion: ^mln_completion,
) -> Error {
	object := runtime_resolve(runtime_) or_return
	defer support.arc_release(object)
	allocator := support.process_allocator()
	if handler == nil {
		pending := pending_completion_optional(completion) or_return
		return error_from_error(
			mln_runtime.runtime_clear_event_handler(&object.runtime, command_reply(pending, allocator)),
		)
	}
	checked := read_sized(handler) or_return
	callback, checked_registration := registration_make(
		"event handler",
		checked.callback,
		checked.user_data,
		checked.release_user_data,
		checked.queue,
		allocator,
	) or_return
	registration := shared_registration_create(checked_registration, allocator)
	defer support.arc_release(registration)
	pending := pending_completion_optional(completion) or_return
	event_handler := support.arc_closure_create(
		Event_Handler_Env {
			runtime = runtime_,
			callback = callback,
			maps = support.arc_clone(object.maps),
			delivery = support.arc_clone(registration),
		},
		deliver_events,
		proc(self: ^Event_Handler_Env) {
			support.arc_release(self.maps)
			support.arc_release(self.delivery)
		},
		allocator,
	)
	// The registration owns the user data from before the command goes
	// out, since the runtime may replace the handler, and drop it, before
	// this call returns.
	claim := registration_claim(&registration.registration)
	defer claim_destroy(&claim)
	command_err := mln_runtime.runtime_set_event_handler(
		&object.runtime,
		event_handler,
		command_reply(pending, allocator),
	)
	if command_err == nil {
		claim_commit(&claim)
	}
	return error_from_error(command_err)
}

@(private)
mln_runtime_run_cache_database_operation :: proc(
	runtime_: mln_runtime_,
	operation: mln_cache_database_operation,
	completion: ^mln_completion,
) -> Error {
	checked := enum_value(operation, .CLEAR, .RESET, "cache database operation") or_return
	operation_: mln_engine.Cache_Database_Operation
	switch checked {
	case .CLEAR:
		operation_ = .Clear
	case .INVALIDATE:
		operation_ = .Invalidate
	case .PACK:
		operation_ = .Pack
	case .RESET:
		operation_ = .Reset
	}
	object := runtime_resolve(runtime_) or_return
	defer support.arc_release(object)
	pending := pending_completion_make(completion) or_return
	reply_ := command_reply(pending, support.process_allocator())
	return error_from_error(mln_runtime.runtime_run_cache_database_operation(&object.runtime, operation_, reply_))
}

@(private)
mln_runtime_set_maximum_ambient_cache_size :: proc(
	runtime_: mln_runtime_,
	size: u64,
	completion: ^mln_completion,
) -> Error {
	object := runtime_resolve(runtime_) or_return
	defer support.arc_release(object)
	pending := pending_completion_make(completion) or_return
	reply_ := command_reply(pending, support.process_allocator())
	return error_from_error(mln_runtime.runtime_set_maximum_ambient_cache_size(&object.runtime, size, reply_))
}

@(private)
mln_network_get_state :: proc(out_state: ^mln_network_state) -> Error {
	require_non_null(out_state, "out_state") or_return
	mode, status_ := mln_engine.network_controller_mode_and_status(mln_engine.network_controller_global())
	state: mln_network_state
	switch mode {
	case .Automatic:
		state.mode = .AUTOMATIC
	case .Online:
		state.mode = .ONLINE
	case .Offline:
		state.mode = .OFFLINE
	}
	state.status = .ONLINE if status_ == .Online else .OFFLINE
	return write_sized(out_state, &state)
}

@(private)
mln_network_set_mode :: proc(mode: mln_network_mode) -> Error {
	mode_: mln_engine.Network_Mode
	switch mode {
	case .AUTOMATIC:
		mode_ = .Automatic
	case .ONLINE:
		mode_ = .Online
	case .OFFLINE:
		mode_ = .Offline
	case:
		return error_invalid_argumentf("network mode %d names no mode", u32(mode))
	}
	mln_engine.network_controller_set_mode(mln_engine.network_controller_global(), mode_)
	return nil
}
