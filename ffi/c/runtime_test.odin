#+test
package mln_ffi_c

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
@(require) import mln_engine "mln:engine" // feature: plugins
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The helpers here take no `t`: a failed assert ends the test with its message.

// A completion whose status a channel receives. `waiter_status` or
// `waiter_unused` uses it up; else free it with `waiter_destroy`.
@(private)
Waiter :: struct {
	receiver:   support.Receiver(mln_status), // Owned.
	descriptor: mln_completion,
}

// The descriptor's user data is the library's, or the caller's to free as
// `waiter_unused` does.
@(private)
waiter_destroy :: proc(self: ^Waiter) {
	support.receiver_destroy(&self.receiver)
	self^ = {}
}

@(private = "file")
send_status :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
	context = entry_context()
	// The sender that `channel_completion` boxed, and the library's result.
	sender := (^support.Sender(mln_status))(user_data)
	support.sender_send(sender^, result.status)
}

// The release of a boxed `Sender(T)`.
@(private = "file", require_results)
release_sender :: proc($T: typeid) -> proc "c" (user_data: rawptr) {
	return proc "c" (user_data: rawptr) {
			context = entry_context()
			// The sender that `channel_completion` boxed, released once.
			sender := (^support.Sender(T))(user_data)
			support.sender_destroy(sender)
			free(sender, support.process_allocator())
		}
}

// A completion whose `callback` sends to the returned channel through a
// boxed `Sender(T)`, its user data. The library owns the sender until it
// releases the user data after its last call, so the callback's `send`
// can't outlive it. A sender on the test's stack could: once the
// message is in, the test may return and free the channel while `send`
// still wakes its receiver on the library's thread.
//
// The channel and the box are the process allocator's, as the library may
// release them once the test has its result. Free the receiver with
// `support.receiver_destroy`.
@(private, require_results)
channel_completion :: proc(
	$T: typeid,
	callback: proc "c" (user_data: rawptr, result: ^mln_completion_result),
) -> (
	completion: mln_completion,
	receiver: support.Receiver(T),
) {
	sender: support.Sender(T)
	sender, receiver = support.channel_make(T, nil, support.process_allocator())
	completion = mln_completion {
		size              = size_of(mln_completion),
		callback          = callback,
		user_data         = new_clone(sender, support.process_allocator()),
		release_user_data = release_sender(T),
		queue             = 0,
	}
	return completion, receiver
}

@(private, require_results)
waiter_make :: proc() -> Waiter {
	descriptor, receiver := channel_completion(mln_status, send_status)
	return Waiter{receiver = receiver, descriptor = descriptor}
}

// Waits for the completion's status. Takes ownership of `self`.
@(private, require_results)
waiter_status :: proc(self: Waiter, loc := #caller_location) -> mln_status {
	self := self
	defer waiter_destroy(&self)
	status_, ran := support.receiver_recv(self.receiver)
	fmt.assertf(ran, "the completion ran", loc = loc)
	return status_
}

// Checks that the library neither ran the completion nor released
// its user data, which a failed call leaves with the caller, and
// frees the user data. Takes ownership of `self`.
@(private)
waiter_unused :: proc(self: Waiter, loc := #caller_location) {
	self := self
	defer waiter_destroy(&self)
	status_, ran, released := support.receiver_try_recv(self.receiver)
	fmt.assertf(!ran, "the completion ran with %v", status_, loc = loc)
	fmt.assertf(!released, "the library released the user data", loc = loc)
	// The sender that `waiter_make` boxed, which the library didn't release.
	release_sender(mln_status)(self.descriptor.user_data)
}

@(private, require_results)
create :: proc(loc := #caller_location) -> mln_runtime_ {
	runtime_: mln_runtime_
	created := _export_mln_runtime_create(nil, &runtime_, nil)
	fmt.assertf(created == .OK, "mln_runtime_create returned %v", created, loc = loc)
	return runtime_
}

@(private)
release :: proc(runtime_: mln_runtime_, loc := #caller_location) {
	waiter := waiter_make()
	accepted := _export_mln_runtime_release(runtime_, &waiter.descriptor, nil)
	fmt.assertf(accepted == .OK, "mln_runtime_release returned %v", accepted, loc = loc)
	released := waiter_status(waiter, loc)
	fmt.assertf(released == .OK, "the runtime's release completed with %v", released, loc = loc)
}

@(test)
runtime__tests__worker_count_must_be_positive_when_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := mln_runtime_options {
		size   = size_of(mln_runtime_options),
		fields = {.WORKER_THREAD_COUNT},
	}
	runtime_: mln_runtime_
	testing.expect_value(t, _export_mln_runtime_create(&options, &runtime_, nil), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, runtime_, NULL)
	options.worker_thread_count = 1
	testing.expect_value(t, _export_mln_runtime_create(&options, &runtime_, nil), mln_status.OK)
	release(runtime_)
}

@(private = "file", require_results)
network_state :: proc(loc := #caller_location) -> mln_network_state {
	state := mln_network_state {
		size = size_of(mln_network_state),
	}
	read := _export_mln_network_get_state(&state, nil)
	fmt.assertf(read == .OK, "mln_network_get_state returned %v", read, loc = loc)
	return state
}

@(test)
runtime__tests__network_mode_defaults_to_automatic_and_switches_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := network_state()
	testing.expect_value(t, state.mode, mln_network_mode.AUTOMATIC)
	testing.expect_value(t, state.status, mln_network_status.ONLINE)

	// A runtime in automatic mode leaves the status online, or as the OS
	// monitor saw it if one of its maps loaded a resource.
	runtime_ := create()
	status_ := network_state().status
	testing.expect(t, status_ == .ONLINE || status_ == .OFFLINE)
	release(runtime_)

	Case :: struct {
		mode:   mln_network_mode,
		status: mln_network_status,
	}
	for expected in ([?]Case{{.OFFLINE, .OFFLINE}, {.ONLINE, .ONLINE}}) {
		testing.expect_value(t, _export_mln_network_set_mode(expected.mode, nil), mln_status.OK)
		state = network_state()
		testing.expect_value(t, state.mode, expected.mode)
		testing.expect_value(t, state.status, expected.status)
	}

	testing.expect_value(t, _export_mln_network_set_mode(.AUTOMATIC, nil), mln_status.OK)
}

// Counts the releases of a registration's user data.
@(private = "file")
count_release :: proc "c" (user_data: rawptr) {
	_ = sync.atomic_add_explicit((^int)(user_data), 1, .Acq_Rel)
}

// A call that fails leaves the handler's user data with the caller; a handler
// that is cleared, or whose runtime ends, releases it once.
@(test)
port__runtime__an_event_handler_releases_its_user_data_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	releases: int // atomic
	runtime_ := create()
	handler := mln_runtime_event_handler {
		size              = size_of(mln_runtime_event_handler),
		user_data         = &releases,
		release_user_data = count_release,
	}
	testing.expect_value(
		t,
		_export_mln_runtime_set_event_handler(runtime_, &handler, nil, nil),
		mln_status.INVALID_ARGUMENT,
	)
	handler.callback = proc "c" (_: rawptr, _: ^mln_event_batch_view) {}
	no_callback := mln_completion {
		size = size_of(mln_completion),
	}
	testing.expect_value(
		t,
		_export_mln_runtime_set_event_handler(runtime_, &handler, &no_callback, nil),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Acquire), 0)

	set := waiter_make()
	testing.expect_value(
		t,
		_export_mln_runtime_set_event_handler(runtime_, &handler, &set.descriptor, nil),
		mln_status.OK,
	)
	testing.expect_value(t, waiter_status(set), mln_status.OK)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Acquire), 0)
	cleared := waiter_make()
	testing.expect_value(
		t,
		_export_mln_runtime_set_event_handler(runtime_, nil, &cleared.descriptor, nil),
		mln_status.OK,
	)
	testing.expect_value(t, waiter_status(cleared), mln_status.OK)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Acquire), 1)

	// Without a completion, and left to the runtime's release.
	testing.expect_value(t, _export_mln_runtime_set_event_handler(runtime_, &handler, nil, nil), mln_status.OK)
	release(runtime_)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Acquire), 2)
}

// Checks what a call returned, and its diagnostic.
@(private = "file")
expect_refused :: proc(
	t: ^testing.T,
	diagnostic_: ^mln_diagnostic,
	got, status_: mln_status,
	message_: string,
	loc := #caller_location,
) {
	testing.expect_value(t, got, status_, loc = loc)
	testing.expect_value(t, message(diagnostic_), message_, loc = loc)
}

// Each option names its own field in the error that it gives, and the runtime
// takes the cache path and the user agent.
@(test)
port__runtime__create_checks_its_options_and_its_out_handle :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	text_view :: proc(text: string) -> mln_buffer_view {
		return mln_buffer_view{data = raw_data(text), size = uint(len(text))}
	}
	base_ := mln_runtime_options {
		size = size_of(mln_runtime_options),
	}
	runtime_ := mln_runtime_(NULL)

	bad := text_view("a\x00b")
	options := base_
	options.asset_path = bad
	expect_refused(
		t,
		out,
		_export_mln_runtime_create(&options, &runtime_, out),
		.INVALID_ARGUMENT,
		"mln_runtime_options.asset_path must not contain embedded NUL",
	)
	options = base_
	options.cache_path = bad
	expect_refused(
		t,
		out,
		_export_mln_runtime_create(&options, &runtime_, out),
		.INVALID_ARGUMENT,
		"mln_runtime_options.cache_path must not contain embedded NUL",
	)
	options = base_
	options.user_agent = bad
	expect_refused(
		t,
		out,
		_export_mln_runtime_create(&options, &runtime_, out),
		.INVALID_ARGUMENT,
		"mln_runtime_options.user_agent must not contain embedded NUL",
	)
	options.user_agent = text_view(" ")
	expect_refused(
		t,
		out,
		_export_mln_runtime_create(&options, &runtime_, out),
		.INVALID_ARGUMENT,
		"HTTP User-Agent must not be empty",
	)
	options = base_
	options.registry = mln_registry(encode(.Runtime, 0, 1))
	testing.expect_value(t, _export_mln_runtime_create(&options, &runtime_, out), mln_status.INVALID_ARGUMENT)
	testing.expect(t, strings.has_suffix(message(out), "is an mln_runtime handle, not an mln_registry handle"))
	testing.expect_value(t, runtime_, NULL)

	OUT :: "out_runtime must point to the null handle"
	expect_refused(t, out, _export_mln_runtime_create(nil, nil, out), .INVALID_ARGUMENT, OUT)
	set := mln_runtime_(1)
	expect_refused(t, out, _export_mln_runtime_create(nil, &set, out), .INVALID_ARGUMENT, OUT)
	testing.expect_value(t, set, mln_runtime_(1))

	directory := testkit.temp_dir(t)
	cache, join_err := os.join_path({directory, "cache.db"}, context.temp_allocator)
	testing.expect(t, join_err == nil)
	options = base_
	options.cache_path = text_view(cache)
	options.user_agent = text_view("mln-rs tests")
	when FEATURE_SQLITE_CACHE {
		testing.expect_value(t, _export_mln_runtime_create(&options, &runtime_, out), mln_status.OK)
		testing.expect_value(t, message(out), "")
		testing.expect(t, runtime_ != NULL)
		testing.expect(t, os.exists(cache), "the runtime opens its cache database")
		release(runtime_)
	} else {
		expect_refused(
			t,
			out,
			_export_mln_runtime_create(&options, &runtime_, out),
			.UNSUPPORTED,
			"mln-rs was built without its `sqlite-cache` feature, so it has no cache database",
		)
	}
}

// The cache database's operations each complete, and one that names none is
// refused before the runtime is looked up.
@(test)
port__runtime__cache_calls_check_their_arguments_and_complete :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	for operation in ([?]u32{0, 5}) {
		expect_refused(
			t,
			out,
			_export_mln_runtime_run_cache_database_operation(NULL, mln_cache_database_operation(operation), nil, out),
			.INVALID_ARGUMENT,
			fmt.tprintf("cache database operation %d is out of range", operation),
		)
	}
	NO_RUNTIME :: "mln_runtime handle must not be null"
	expect_refused(
		t,
		out,
		_export_mln_runtime_run_cache_database_operation(NULL, .CLEAR, nil, out),
		.INVALID_ARGUMENT,
		NO_RUNTIME,
	)
	expect_refused(
		t,
		out,
		_export_mln_runtime_set_maximum_ambient_cache_size(NULL, 1, nil, out),
		.INVALID_ARGUMENT,
		NO_RUNTIME,
	)

	runtime_ := create()
	// Both need a completion.
	testing.expect_value(
		t,
		_export_mln_runtime_run_cache_database_operation(runtime_, .CLEAR, nil, out),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(
		t,
		_export_mln_runtime_set_maximum_ambient_cache_size(runtime_, 1, nil, out),
		mln_status.INVALID_ARGUMENT,
	)
	for operation in ([?]mln_cache_database_operation{.CLEAR, .INVALIDATE, .PACK, .RESET}) {
		ran := waiter_make()
		testing.expect_value(
			t,
			_export_mln_runtime_run_cache_database_operation(runtime_, operation, &ran.descriptor, out),
			mln_status.OK,
		)
		testing.expect_value(t, waiter_status(ran), mln_status.OK)
	}
	sized_ := waiter_make()
	testing.expect_value(
		t,
		_export_mln_runtime_set_maximum_ambient_cache_size(runtime_, 1 << 20, &sized_.descriptor, out),
		mln_status.OK,
	)
	testing.expect_value(t, waiter_status(sized_), mln_status.OK)
	release(runtime_)
}

// A runtime is released once; a call that comes after leaves its completion with
// the caller, and a disposal does nothing.
@(test)
port__runtime__a_released_runtime_is_stale :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	runtime_ := create()
	testing.expect_value(t, _export_mln_runtime_release(runtime_, nil, out), mln_status.INVALID_ARGUMENT)
	release(runtime_)

	again := waiter_make()
	testing.expect_value(t, _export_mln_runtime_release(runtime_, &again.descriptor, out), mln_status.INVALID_STATE)
	testing.expect(t, strings.has_suffix(message(out), "is stale; the object it named has been released"))
	testing.expect_value(
		t,
		_export_mln_runtime_set_event_handler(runtime_, nil, &again.descriptor, out),
		mln_status.INVALID_STATE,
	)
	testing.expect_value(
		t,
		_export_mln_runtime_run_cache_database_operation(runtime_, .PACK, &again.descriptor, out),
		mln_status.INVALID_STATE,
	)
	testing.expect_value(
		t,
		_export_mln_runtime_set_maximum_ambient_cache_size(runtime_, 1, &again.descriptor, out),
		mln_status.INVALID_STATE,
	)
	waiter_unused(again)
	tests_dispose(runtime_)

	disposed := create()
	tests_dispose(disposed)
	tests_dispose(disposed)
	waiter := waiter_make()
	testing.expect_value(t, _export_mln_runtime_release(disposed, &waiter.descriptor, out), mln_status.INVALID_STATE)
	waiter_unused(waiter)
}

@(test)
port__runtime__network_calls_refuse_what_names_no_mode :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	expect_refused(
		t,
		out,
		_export_mln_network_set_mode(mln_network_mode(9), out),
		.INVALID_ARGUMENT,
		"network mode 9 names no mode",
	)
	expect_refused(t, out, _export_mln_network_get_state(nil, out), .INVALID_ARGUMENT, "out_state must not be null")
	undersized := mln_network_state{}
	testing.expect_value(t, _export_mln_network_get_state(&undersized, out), mln_status.INVALID_ARGUMENT)
}

// `mln_handle_dispose()` hands a handle to the table of its kind, whose fault
// names the kind's type, and refuses what names no kind.
@(test)
port__base__a_disposal_reaches_the_table_of_its_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	for kind in Handle_Kind {
		// The last handle that the table could ever issue.
		handle := encode(kind, 1 << 20 - 1, MAX_GENERATION)
		testing.expect_value(t, _export_mln_handle_dispose(handle, out), mln_status.INVALID_ARGUMENT)
		expected := fmt.tprintf("%s handle ", handle_kind_name(kind))
		testing.expectf(t, strings.has_prefix(message(out), expected), "%v: %s", kind, message(out))
		testing.expectf(t, strings.has_suffix(message(out), "was never created by this process"), "%v", kind)
	}
	expect_refused(
		t,
		out,
		_export_mln_handle_dispose(0xFF00_0000_0000_00AB, out),
		.INVALID_ARGUMENT,
		"0xff000000000000ab is not a handle",
	)
	testing.expect_value(t, _export_mln_c_version(), u32(MLN_C_VERSION))
	expected := mln_render_backend_flags{}
	when BACKEND_METAL {
		expected += {.METAL}
	}
	when BACKEND_VULKAN {
		expected += {.VULKAN}
	}
	when BACKEND_D3D12 {
		expected += {.D3D12}
	}
	when BACKEND_GL {
		expected += {.OPEN_GL}
	}
	testing.expect_value(t, library_capabilities().render_backends, expected)
	testing.expect_value(t, library_capabilities().size, size_of(mln_library_capabilities))
	expect_refused(
		t,
		out,
		_export_mln_library_get_capabilities(nil, out),
		.INVALID_ARGUMENT,
		"out_capabilities must not be null",
	)
}

// A name that is taken is another status than a registration that is malformed.
@(test)
port__registry__a_refused_registration_keeps_its_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, map_register_error(nil) == nil)
	taken := map_register_error(mln_style.Register_Error_Duplicate("fill"))
	testing.expect_value(t, error_status(taken), mln_status.ALREADY_EXISTS)
	testing.expect_value(t, taken.message, "registration 'fill' already exists")
	malformed := map_register_error(mln_style.Register_Error_Special_Form("case"))
	testing.expect_value(t, error_status(malformed), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, malformed.message, `"case" is an expression form, not a function`)
}

// A registration is let go of once, after the builder, the registry, a runtime
// and an extracted registry have all let go of it.
@(test)
port__registry__a_registration_outlives_every_handle_but_its_last_owner :: proc(t: ^testing.T) {
	testkit.begin(t)
	releases: int // atomic
	builder := mln_registry_builder(NULL)
	testing.expect_value(t, _export_mln_registry_builder_create(true, &builder, nil), mln_status.OK)
	{
		state, _, err := builder_lock(builder)
		if !testing.expect(t, err == nil) {
			return
		}
		defer builder_unlock(state)
		allocator := support.process_allocator()
		erased := support.erased_make(&releases, proc(count: ^^int) {count_release(count^)}, allocator)
		append(&state.keep_alive, support.arc_erased_create(erased, allocator))
	}
	reg := mln_registry(NULL)
	testing.expect_value(t, _export_mln_registry_builder_build(builder, &reg, nil), mln_status.OK)
	tests_dispose(builder)

	options := mln_runtime_options {
		size     = size_of(mln_runtime_options),
		registry = reg,
	}
	runtime_ := mln_runtime_(NULL)
	testing.expect_value(t, _export_mln_runtime_create(&options, &runtime_, nil), mln_status.OK)
	extracted, live := extract_registry(u64(reg))
	testing.expect(t, live)
	tests_dispose(reg)
	_, live = extract_registry(u64(reg))
	testing.expect(t, !live)
	extracted_registry_destroy(&extracted)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Acquire), 0)
	release(runtime_)
	testing.expect_value(t, sync.atomic_load_explicit(&releases, .Acquire), 1)
}

when FEATURE_PLUGINS {
	// A load holds the builder until it returns, also with an error, and gives
	// back what it changed.
	@(test)
	port__registry__a_load_checks_the_builder_out_and_puts_it_back :: proc(t: ^testing.T) {
		testkit.begin(t)
		builder := mln_registry_builder(NULL)
		testing.expect_value(t, _export_mln_registry_builder_create(false, &builder, nil), mln_status.OK)
		load_and_fail :: proc(builder: mln_registry_builder) -> Error {
			load := builder_load_begin(builder) or_return
			defer builder_load_end(&load)
			fmt.assertf(
				_export_mln_registry_builder_enable_experimental_style(builder, nil) == .INVALID_STATE,
				"a builder is unusable while it loads a plugin",
			)
			reg := mln_registry(NULL)
			fmt.assertf(
				_export_mln_registry_builder_build(builder, &reg, nil) == .INVALID_STATE,
				"a builder can't be built while it loads a plugin",
			)
			_, nested := builder_load_begin(builder)
			fmt.assertf(
				nested != nil && nested.message == "mln_registry_builder is already loading a plugin",
				"a builder loads one plugin at a time",
			)
			mln_engine.registry_builder_enable_experimental_style(&load.builder)
			return error_failed("the load failed")
		}
		err := load_and_fail(builder)
		testing.expect(t, err != nil && err.message == "the load failed")

		reg := mln_registry(NULL)
		testing.expect_value(t, _export_mln_registry_builder_build(builder, &reg, nil), mln_status.OK)
		extracted, live := extract_registry(u64(reg))
		testing.expect(t, live)
		engine_registry := extracted_registry_registry(&extracted)
		extracted_registry_destroy(&extracted)
		testing.expect(t, engine_registry.style.parser.experimental_style)
		support.arc_release(engine_registry)
		tests_dispose(builder)
		tests_dispose(reg)
	}
}

// Which sizes and alignments `mln_web_alloc` takes.
@(test)
port__web__alloc_takes_only_what_makes_a_layout :: proc(t: ^testing.T) {
	testkit.begin(t)
	for arguments in ([?][2]uint{{0, 8}, {8, 0}, {8, 3}, {uint(max(int)), 8}, {max(uint), 1}, {1, uint(1) << 63}}) {
		testing.expect(t, _export_mln_web_alloc(arguments[0], arguments[1]) == nil)
	}
	for align in ([?]uint{1, 2, 8, 64, 4096}) {
		pointer := _export_mln_web_alloc(24, align)
		if testing.expect(t, pointer != nil) {
			testing.expect_value(t, uintptr(pointer) % uintptr(align), 0)
			mem.set(pointer, 0xa5, 24)
		}
		_export_mln_web_free(pointer, 24, align)
	}
	_export_mln_web_free(nil, 24, 8)
}
