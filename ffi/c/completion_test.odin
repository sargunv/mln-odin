#+test
package mln_ffi_c

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// What a completion callback saw. Its memory is `support.process_allocator()`'s.
@(private = "file")
Seen :: struct {
	status:      mln_status,
	diagnostic:  string, // Owned.
	terminated:  bool,
	values:      [dynamic]u64, // Owned.
	value_size:  u32,
	generations: Generations,
}

@(private = "file")
seen_destroy :: proc(self: ^Seen) {
	delete(self.diagnostic, support.process_allocator())
	delete(self.values)
	self^ = {}
}

@(private = "file", require_results)
seen_equal :: proc(a, b: ^Seen) -> bool {
	return(
		a.status == b.status &&
		a.diagnostic == b.diagnostic &&
		a.terminated == b.terminated &&
		slice.equal(a.values[:], b.values[:]) &&
		a.value_size == b.value_size &&
		a.generations == b.generations \
	)
}

// What a callback saw, by the address of its user data.
@(private = "file")
Seen_Entry :: struct {
	user_data: uintptr,
	seen:      Seen, // Owned.
}

@(private = "file")
seen_calls: struct {
	mutex: sync.Mutex,
	seen:  [dynamic]Seen_Entry, // Owned: from `support.process_allocator()`. guarded by mutex
}

@(private = "file")
record :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
	context = library_context()
	allocator := support.process_allocator()
	diagnostic_ := result.diagnostic
	// The lent diagnostic and its terminator.
	bytes_ := slice.from_ptr((^u8)(diagnostic_.data), int(diagnostic_.size) + 1)
	values := make([dynamic]u64, 0, int(result.value_count), allocator)
	for index in 0 ..< result.value_count {
		// `value_count` items, `value_size` bytes apart.
		item := ([^]u8)(result.value)[index * uint(result.value_size):]
		append(&values, intrinsics.unaligned_load((^u64)(item)))
	}
	text := bytes_[:diagnostic_.size]
	_, valid := support.utf8_validate(text)
	assert(valid, "a diagnostic that is not UTF-8")
	seen_ := Seen {
		status = result.status,
		diagnostic = strings.clone(string(text), allocator),
		terminated = bytes_[diagnostic_.size] == 0,
		values = values,
		value_size = result.value_size,
		generations = {snapshot = result.generation, render_update = result.render_update_generation},
	}
	all := &seen_calls
	if sync.guard(&all.mutex) {
		if all.seen.allocator.procedure == nil {
			all.seen = make([dynamic]Seen_Entry, allocator)
		}
		append(&all.seen, Seen_Entry{uintptr(user_data), seen_})
	}
	log_record(User_Data(user_data), 'c')
}

// What the callbacks with `user_data` saw, which leaves the rest. Free it with
// `seen_results_destroy`.
@(private = "file", require_results)
seen :: proc(user_data: rawptr) -> []Seen {
	all := &seen_calls
	mine := make([dynamic]Seen, support.process_allocator())
	sync.mutex_lock(&all.mutex)
	defer sync.mutex_unlock(&all.mutex)
	others := 0
	for entry_ in all.seen {
		if entry_.user_data == uintptr(user_data) {
			append(&mine, entry_.seen)
		} else {
			all.seen[others] = entry_
			others += 1
		}
	}
	resize(&all.seen, others)
	return mine[:]
}

// Frees what `seen` returns.
@(private = "file")
seen_results_destroy :: proc(results: []Seen) {
	for &seen_ in results {
		seen_destroy(&seen_)
	}
	delete(results, support.process_allocator())
}

@(private = "file")
Values :: distinct [dynamic]u64 // Owned.

@(private = "file")
values_destroy :: proc(self: ^Values) {
	delete(self^)
	self^ = nil
}

// `data` is a `^Values`.
@(private = "file")
values_lend :: proc(data: rawptr) -> Strided {
	return strided_make((^Values)(data)[:])
}

@(private = "file", rodata)
values_vtable := Completion_Value_VTable {
	lend = values_lend,
	destroy = proc(data: rawptr) {values_destroy((^Values)(data))},
}

// A copy of `items` as a completion's value.
@(private = "file", require_results)
values_completion_value :: proc(items: []u64, allocator := context.allocator) -> Completion_Value {
	return completion_value_make(Values(slice.clone_to_dynamic(items, allocator)), &values_vtable, allocator)
}

@(private = "file")
descriptor :: proc(user_data: rawptr, queue_handle: mln_delivery_queue) -> mln_completion {
	return mln_completion {
		size = size_of(mln_completion),
		callback = record,
		user_data = user_data,
		release_user_data = log_release,
		queue = queue_handle,
	}
}

// `descriptor_` passes its check. Free the result with
// `pending_completion_destroy`, or accept it.
@(private = "file", require_results)
pending :: proc(descriptor_: mln_completion, loc := #caller_location) -> Pending_Completion {
	descriptor_ := descriptor_
	value, err := pending_completion_make(&descriptor_)
	fmt.assertf(err == nil, "the completion failed its check", loc = loc)
	return value
}

@(test)
completion__tests__an_accepted_completion_runs_and_releases_exactly_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	user_data := log_pointer(&log_, '1')
	generations_ := Generations {
		snapshot      = 3,
		render_update = 4,
	}
	completion := pending_completion_accept(pending(descriptor(user_data, 0)))
	completion_complete(completion, values_completion_value({7, 8}), nil, generations_)
	testing.expect_value(t, log_take(&log_), "1c1r")
	results := seen(user_data)
	defer seen_results_destroy(results)
	expected := Seen {
		status      = .OK,
		terminated  = true,
		values      = slice.clone_to_dynamic([]u64{7, 8}),
		value_size  = 8,
		generations = generations_,
	}
	defer delete(expected.values)
	if !testing.expect_value(t, len(results), 1) {
		return
	}
	testing.expectf(t, seen_equal(&results[0], &expected), "expected %v, got %v", expected, results[0])
}

@(test)
completion__tests__a_failure_lends_its_terminated_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	user_data := log_pointer(&log_, '1')
	error := error_make(.Not_Found, "no such layer")
	completion := pending_completion_accept(pending(descriptor(user_data, 0)))
	completion_complete(completion, {}, error, Generations{})
	results := seen(user_data)
	defer seen_results_destroy(results)
	if !testing.expect_value(t, len(results), 1) {
		return
	}
	testing.expect_value(t, results[0].status, mln_status.NOT_FOUND)
	testing.expect_value(t, results[0].diagnostic, "no such layer")
	testing.expect_value(t, results[0].terminated, true)
	testing.expect_value(t, len(results[0].values), 0)
	testing.expect_value(t, results[0].value_size, 0)
}

@(test)
completion__tests__a_dropped_completion_is_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	user_data := log_pointer(&log_, '1')
	completion := pending_completion_accept(pending(descriptor(user_data, 0)))
	completion_destroy(&completion)
	testing.expect_value(t, log_take(&log_), "1c1r")
	results := seen(user_data)
	defer seen_results_destroy(results)
	if !testing.expect(t, len(results) > 0) {
		return
	}
	testing.expect_value(t, results[0].status, mln_status.CANCELLED)
}

// Listens for the general warnings with "discarded command failed" that this
// thread logs, until `discard_warnings_end`. The calling block has taken the log
// with `log_state_take`.
@(private, require_results)
discard_warnings_begin :: proc(loc := #caller_location) -> (probe: ^Probe) {
	fmt.assertf(set_async({}) == .OK, "the severity mask failed", loc = loc)
	probe = probe_create("discarded command failed")
	handler_ := handler(probe)
	fmt.assertf(set(&handler_) == .OK, "the handler failed", loc = loc)
	return probe
}

// Takes `probe` and returns the warnings that it heard. The list and its texts
// are from `allocator`, temp memory by default.
@(private, require_results)
discard_warnings_end :: proc(probe: ^Probe, allocator := context.temp_allocator) -> []string {
	defer support.arc_release(probe)
	here := sync.current_thread_id()
	warnings := make([dynamic]string, allocator)
	for seen_ in probe_records(probe) {
		if seen_.thread == here && seen_.severity == .WARNING && seen_.event == .GENERAL {
			append(&warnings, strings.clone(seen_.message, allocator))
		}
	}
	return warnings[:]
}

@(test)
completion__tests__a_command_without_a_completion_logs_its_failure_as_a_warning :: proc(t: ^testing.T) {
	testkit.begin(t)
	warnings: []string
	{
		log_state_take()
		probe := discard_warnings_begin()
		complete_or_log(nil, {}, nil, Generations{})
		failed := mln_style.error_make(.Invalid_State, "map has no open command group")
		complete_or_log(nil, {}, error_from_error(failed), Generations{})
		cancelled := mln_style.error_make(.Cancelled, "the map was released")
		complete_or_log(nil, {}, error_from_error(cancelled), Generations{})
		warnings = discard_warnings_end(probe)
	}
	if !testing.expectf(t, len(warnings) == 1, "%v", warnings) {
		return
	}
	expected := fmt.tprintf(
		"discarded command failed status=%d error=map has no open command group",
		i32(mln_status.INVALID_STATE),
	)
	testing.expect_value(t, warnings[0], expected)
}

@(test)
completion__tests__a_rejected_completion_leaves_its_user_data_with_the_caller :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle, _ := queue_with_abandon(log_abandon)
	dropped := pending(descriptor(log_pointer(&log_, '1'), 0))
	pending_completion_destroy(&dropped)
	rejected := pending(descriptor(log_pointer(&log_, '2'), queue_handle))
	tests_dispose(queue_handle)
	pending_completion_destroy(&rejected)
	testing.expect_value(t, log_take(&log_), "")
}

@(test)
completion__tests__completions_check_their_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	// The message of the check that `descriptor_` fails, in temp memory.
	check :: proc(descriptor_: ^mln_completion, loc := #caller_location) -> string {
		_, err := pending_completion_make(descriptor_)
		fmt.assertf(err != nil, "the completion passed its check", loc = loc)
		return err.message
	}
	valid := descriptor(log_pointer(&log_, '1'), 0)
	small := valid
	small.size = 4
	testing.expect_value(t, check(&small), "mln_completion.size is too small")
	without_callback := valid
	without_callback.callback = nil
	testing.expect_value(t, check(&without_callback), "completion requires a callback")
	released := valid
	released.queue = queue_()
	tests_dispose(released.queue)
	testing.expect(t, strings.contains(check(&released), "stale"))
	testing.expect_value(t, check(nil), "completion must not be null")
	none, err := pending_completion_optional(nil)
	testing.expect(t, err == nil)
	testing.expect(t, none == nil)
	testing.expect_value(t, log_take(&log_), "")
}

@(test)
completion__tests__a_queued_completion_runs_in_dispatch_with_a_copy_of_its_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle := queue_()
	user_data := log_pointer(&log_, '1')
	completion := pending_completion_accept(pending(descriptor(user_data, queue_handle)))
	completion_complete(completion, values_completion_value({5}), nil, Generations{})
	testing.expect_value(t, log_take(&log_), "")
	testing.expect_value(t, _export_mln_delivery_queue_dispatch(queue_handle, nil), mln_status.OK)
	testing.expect_value(t, log_take(&log_), "1c1r")
	results := seen(user_data)
	defer seen_results_destroy(results)
	if !testing.expect(t, len(results) > 0) {
		return
	}
	testing.expectf(t, slice.equal(results[0].values[:], []u64{5}), "%v", results[0].values)
	tests_dispose(queue_handle)
}

@(test)
completion__tests__a_released_queue_abandons_its_completions :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	queue_handle, _ := queue_with_abandon(log_abandon)
	// Queued, and accepted but unresolved; neither has a release.
	queued := descriptor(log_pointer(&log_, '1'), queue_handle)
	queued.release_user_data = nil
	completion_complete(pending_completion_accept(pending(queued)), {}, nil, Generations{})
	unresolved := descriptor(log_pointer(&log_, '2'), queue_handle)
	unresolved.release_user_data = nil
	in_flight := pending_completion_accept(pending(unresolved))
	tests_dispose(queue_handle)
	testing.expect_value(t, log_take(&log_), "1a")
	completion_destroy(&in_flight)
	testing.expect_value(t, log_take(&log_), "2a")
}

@(test)
completion__tests__a_synchronous_submit_failure_never_invokes_or_releases_the_completion :: proc(t: ^testing.T) {
	testkit.begin(t)
	log_ := log_make()
	defer log_destroy(&log_)
	runtime_ := create()
	options := tests_options(1.0)
	map_ := create_map(runtime_, &options)

	// 1. Synchronous argument rejection on a live map (empty resize).
	bad_resize := descriptor(log_pointer(&log_, '1'), 0)
	empty := mln_logical_extent {
		width        = 0,
		height       = 32,
		scale_factor = 1.0,
	}
	status_ := _export_mln_map_resize(map_, empty, &bad_resize, nil)
	testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)

	// 2. Synchronous state rejection on a released map across command, resize, and attach.
	release_map(map_)
	repaint := descriptor(log_pointer(&log_, '2'), 0)
	testing.expect_value(t, _export_mln_map_request_repaint(map_, &repaint, nil), mln_status.INVALID_STATE)
	resize_ := descriptor(log_pointer(&log_, '3'), 0)
	extent := mln_logical_extent {
		width        = 64,
		height       = 64,
		scale_factor = 1.0,
	}
	testing.expect_value(t, _export_mln_map_resize(map_, extent, &resize_, nil), mln_status.INVALID_STATE)
	attach_ := descriptor(log_pointer(&log_, '4'), 0)
	target_ := offscreen_target(32, 32)
	opts := tests_attach_options()
	testing.expect_value(
		t,
		_export_mln_map_attach_target(map_, &target_, 0, &opts, &attach_, nil),
		mln_status.INVALID_STATE,
	)

	calls := log_take(&log_)
	testing.expectf(t, calls == "", "rejected submits must neither invoke nor release user_data: %s", calls)
	release(runtime_)
}
