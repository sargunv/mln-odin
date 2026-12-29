#+test
#+private file
package mln_ffi_runtime_tests_integration

// Render sessions that the host's thread drives: the driver work, its wake, and
// the session's lifecycle without a thread of its own.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

SIZE :: mln_style.Size{64, 64}

// A continuous map with a style of one color. Free it with
// `mln_runtime.map_destroy`.
map_of :: proc(runtime_: ^mln_runtime.Runtime, color: string) -> mln_runtime.Map {
	return solid_map(runtime_, .Continuous, color)
}

// Hides the harness's `offscreen`, which takes a size.
offscreen :: proc() -> mln_engine.Map_Target {
	return mln_engine.Map_Target_Offscreen{size = SIZE, device = test_device()}
}

CALLER_OPTIONS :: mln_runtime.Attach_Options {
	driver = .Caller_Thread,
}

// A reply whose delivery also adds to `wakes`, so a servicing loop waiting on
// `wakes` wakes when a reply completes on another thread. `driven_serviced`
// takes `receiver` over.
@(private = "package")
waking_reply :: proc(
	$T: typeid,
	wakes: ^Count,
) -> (
	reply: mln_runtime.Reply(T),
	receiver: support.Receiver(mln_runtime.Reply_Result(T)),
) {
	Captures :: struct {
		sender: support.Sender(mln_runtime.Reply_Result(T)), // Owned.
		wakes:  Count, // Owned.
	}
	sender, received := result_channel(T)
	callback := support.task_make(
		Captures{sender, count_clone(wakes)},
		proc(c_: ^Captures, result: mln_runtime.Reply_Result(T)) {
			support.sender_send(c_.sender, result_keep(result))
			count_add(&c_.wakes)
		},
		proc(c_: ^Captures) {
			support.sender_destroy(&c_.sender)
			count_destroy(&c_.wakes)
		},
	)
	return mln_runtime.reply_callback(callback), received
}

// A caller-driven session's driver work, and a count of the session's
// driver work wakes and of the replies that the test waits for, which
// the host waits on between services. Free it with `driven_destroy`.
@(private = "package")
Driven :: struct {
	driver: mln_runtime.Driver_Work, // Owned.
	wakes:  Count, // Owned.
}

@(private = "package")
driven_destroy :: proc(self: ^Driven) {
	mln_runtime.driver_work_destroy(&self.driver)
	count_destroy(&self.wakes)
}

// Takes the driver work of `map_`, whose driver work wake adds to `wakes`.
// Takes ownership of `wakes`.
driven_of :: proc(map_: ^mln_runtime.Map, wakes: Count, loc := #caller_location) -> Driven {
	driver, err := mln_runtime.map_take_driver_work(map_)
	expect_ok(err, loc)
	return {driver = driver, wakes = wakes}
}

driven_service :: proc(self: ^Driven) -> (outcome: mln_runtime.Service_Outcome, err: mln_style.Error) {
	return mln_runtime.driver_work_service(&self.driver)
}

// Services the session until `done`, which gets `data`, holds, and not once it
// does: a service after the session's end fails.
driven_service_until :: proc(self: ^Driven, done: proc(data: ^$D) -> bool, data: ^D, loc := #caller_location) {
	for {
		seen := count_get(&self.wakes)
		if done(data) {
			return
		}
		_, err := mln_runtime.driver_work_service(&self.driver)
		expect_ok(err, loc)
		if done(data) {
			return
		}
		count_wait_for(&self.wakes, seen + 1)
	}
}

// As `waking_reply`, on the count that the driver waits on.
driven_reply :: proc(
	self: ^Driven,
	$T: typeid,
) -> (
	reply: mln_runtime.Reply(T),
	receiver: support.Receiver(mln_runtime.Reply_Result(T)),
) {
	return waking_reply(T, &self.wakes)
}

// Services the session until `receiver` completes, and returns its result,
// which the caller owns; the error is in temp memory. Takes ownership of
// `receiver`.
@(private = "package")
driven_serviced :: proc(
	self: ^Driven,
	receiver: support.Receiver(mln_runtime.Reply_Result($T)),
	loc := #caller_location,
) -> (
	value: T,
	err: mln_style.Error,
) {
	Env :: struct {
		receiver: support.Receiver(mln_runtime.Reply_Result(T)),
		result:   mln_runtime.Reply_Result(T),
		ok:       bool,
	}
	env := Env {
		receiver = receiver,
	}
	defer support.receiver_destroy(&env.receiver)
	driven_service_until(self, proc(c_: ^Env) -> bool {
			if !c_.ok {
				c_.result, c_.ok, _ = support.receiver_try_recv(c_.receiver)
			}
			return c_.ok
		}, &env, loc)
	return result_take(env.result)
}

// Sends a command with a reply that wakes the host, services the session
// until it completes, and returns its result, which the caller owns. `f`, a
// borrowed closure, is `start`'s.
driven_send :: proc(
	self: ^Driven,
	f: support.Closure(proc(env: rawptr, reply: mln_runtime.Reply($T)) -> mln_style.Error),
	loc := #caller_location,
) -> (
	value: T,
	err: mln_style.Error,
) {
	reply, receiver := driven_reply(self, T)
	if refused := f.call(f.env, reply); refused != nil {
		support.receiver_destroy(&receiver)
		return value, refused
	}
	return driven_serviced(self, receiver, loc)
}

// Services the session until it has a frame result, and takes it. Free it with
// `mln_engine.frame_result_destroy`.
@(private = "package")
driven_take_one :: proc(self: ^Driven, map_: ^mln_runtime.Map, loc := #caller_location) -> mln_engine.Frame_Result {
	Env :: struct {
		map_:    ^mln_runtime.Map,
		results: [dynamic]mln_engine.Frame_Result,
		loc:     runtime.Source_Code_Location,
	}
	env := Env {
		map_    = map_,
		results = make([dynamic]mln_engine.Frame_Result),
		loc     = loc,
	}
	defer delete(env.results)
	driven_service_until(self, proc(c_: ^Env) -> bool {
			extend_with_frame_results(&c_.results, c_.map_, c_.loc)
			return len(c_.results) != 0
		}, &env, loc)
	fmt.assertf(len(env.results) == 1, "%v", env.results, loc = loc)
	return env.results[0]
}

driven_center_pixel :: proc(self: ^Driven, map_: ^mln_runtime.Map, loc := #caller_location) -> [4]u8 {
	image, err := driven_send(self, command(map_, mln_runtime.map_read_texture), loc)
	expect_ok(err, loc)
	defer mln_style.bitmap_image_destroy(&image)
	return center_pixel(&image)
}

// Releases `map_`, servicing its target until the release completes.
driven_release :: proc(self: ^Driven, map_: ^mln_runtime.Map, loc := #caller_location) {
	_, err := driven_send(self, command(map_, mln_runtime.map_release), loc)
	expect_ok(err, loc)
}

// Services until a service leaves no wake behind, once the runtime's
// thread has run what the service sent it: work that comes in during a
// service wakes the host again.
driven_settle :: proc(self: ^Driven, map_: ^mln_runtime.Map, loc := #caller_location) {
	for {
		seen := count_get(&self.wakes)
		_, err := driven_service(self)
		expect_ok(err, loc)
		wait(command(map_, mln_runtime.map_camera), loc)
		if count_get(&self.wakes) == seen {
			return
		}
	}
}

// Starts attaching a caller-driven target to `map_`, whose driver work wake
// adds to `wakes` after it calls the one of `options`. Takes ownership of
// `target`, `options` and `wakes`; `driven_serviced` takes `attached` over.
@(private = "package")
start_attach :: proc(
	map_: ^mln_runtime.Map,
	target: mln_engine.Map_Target,
	options: mln_runtime.Attach_Options,
	wakes: Count,
	loc := #caller_location,
) -> (
	attached: support.Receiver(mln_runtime.Reply_Result(struct {})),
	driven: Driven,
) {
	options, wakes := options, wakes
	options.driver = .Caller_Thread
	options.driver_work_wake = count_wake_after(&wakes, options.driver_work_wake)
	reply, receiver := waking_reply(struct {}, &wakes)
	expect_ok(mln_runtime.map_attach_target(map_, target, options, reply), loc)
	return receiver, driven_of(map_, wakes, loc)
}

// Attaches a caller-driven offscreen target to `map_`, and returns its driver
// work. Takes ownership of `options`.
attach :: proc(map_: ^mln_runtime.Map, options: mln_runtime.Attach_Options, loc := #caller_location) -> Driven {
	return attach_counting(map_, options, count_make(), loc)
}

// `attach`, with a driver work wake that adds to `wakes`. Takes ownership of
// `options` and `wakes`.
attach_counting :: proc(
	map_: ^mln_runtime.Map,
	options: mln_runtime.Attach_Options,
	wakes: Count,
	loc := #caller_location,
) -> Driven {
	attached, driven := start_attach(map_, offscreen(), options, wakes, loc)
	_, err := driven_serviced(&driven, attached, loc)
	expect_ok(err, loc)
	return driven
}

// Services `driver`, which must not fail.
service :: proc(driver: ^mln_runtime.Driver_Work, loc := #caller_location) -> mln_runtime.Service_Outcome {
	outcome, err := mln_runtime.driver_work_service(driver)
	expect_ok(err, loc)
	return outcome
}

@(test)
driver__a_demand_made_while_attaching_fails_when_the_map_cant_bind_the_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	options := map_options()
	options.map_.fallback_font_faces = strings.clone("not font faces")
	map_, created := create_map(&runtime_, options)
	defer mln_runtime.map_destroy(&map_)
	_, created_err := reply_waiter_wait(created)
	testing.expect(t, created_err != nil)
	attached, driven := start_attach(&map_, offscreen(), CALLER_OPTIONS, count_make())
	defer driven_destroy(&driven)
	// The runtime refused the bind before it ran this command.
	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_event_handler))
	demand_frame(&map_, .Force, 3)
	_, attached_err := driven_serviced(&driven, attached)
	testing.expect(t, attached_err != nil)
	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, host(3), .Failed)
}

@(test)
driver__a_caller_driven_session_works_only_when_serviced :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	wakes := count_make()
	defer count_destroy(&wakes)
	attached, driven := start_attach(&map_, offscreen(), CALLER_OPTIONS, count_clone(&wakes))
	defer driven_destroy(&driven)
	capabilities, capabilities_err := mln_runtime.map_render_capabilities(&map_)
	expect_ok(capabilities_err)
	testing.expect_value(t, capabilities.driver, mln_runtime.Driver.Caller_Thread)
	// The attach waits for the host's thread, and woke it before it returned.
	testing.expect_value(t, count_get(&wakes), 1)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Attaching)
	_, early, _ := support.receiver_try_recv(attached)
	testing.expect(t, !early)

	_, attached_err := driven_serviced(&driven, attached)
	expect_ok(attached_err)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Attached)

	demand_frame(&map_, .Force, 3)
	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, host(3), .Rendered)
	testing.expect_value(t, driven_center_pixel(&driven, &map_), [4]u8{255, 0, 0, 255})

	driven_release(&driven, &map_)
}

@(test)
driver__driver_work_is_taken_once_and_only_from_a_caller_driven_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_attach_target, offscreen(), mln_runtime.Attach_Options{}))
	_, core_err := mln_runtime.map_take_driver_work(&map_)
	expect_kind(t, core_err, .Unsupported)
	wait(command(&map_, mln_runtime.map_detach_target))

	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	_, again_err := mln_runtime.map_take_driver_work(&map_)
	expect_kind(t, again_err, .Invalid_State)
	// Another thread can't take it either.
	taken := spawn(mln_runtime.map_clone(&map_), proc(other: ^mln_runtime.Map) -> Maybe(mln_style.Error_Kind) {
		defer mln_runtime.map_destroy(other)
		work, err := mln_runtime.map_take_driver_work(other)
		if err == nil {
			mln_runtime.driver_work_destroy(&work)
			return nil
		}
		return err.kind
	})
	testing.expect_value(t, spawned_join(taken), mln_style.Error_Kind.Invalid_State)
	driven_release(&driven, &map_)
}

@(test)
driver__the_driver_wake_runs_once_until_a_service :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	wakes := count_clone(&driven.wakes)
	defer count_destroy(&wakes)
	driven_settle(&driven, &map_)

	before := count_get(&wakes)
	for token in u64(0) ..< 3 {
		demand_frame(&map_, .Force, token)
	}
	testing.expect_value(t, count_get(&wakes), before + 1)
	service(&driven.driver)
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	testing.expect_value(t, len(results), 3)
	driven_settle(&driven, &map_)
	before = count_get(&wakes)
	demand_frame(&map_, .Force, 4)
	testing.expect_value(t, count_get(&wakes), before + 1)
	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.origin, host(4))
	driven_release(&driven, &map_)
}

// The driver work of the session whose wakes service it again. The test that
// sets it takes it back before it ends.
@(thread_local)
reentrant_work: Maybe(mln_runtime.Driver_Work)

// Services the driver work in `slot`; `ok` is false while the slot is empty.
service_slot :: proc(slot: ^Maybe(mln_runtime.Driver_Work)) -> (ok: bool, err: mln_style.Error) {
	driver, held := &slot.?
	if !held {
		return false, nil
	}
	_, err = mln_runtime.driver_work_service(driver)
	return true, err
}

// Takes the driver work out of `slot`, which must hold it.
take_slot :: proc(slot: ^Maybe(mln_runtime.Driver_Work), loc := #caller_location) -> mln_runtime.Driver_Work {
	driver, ok := slot.?
	fmt.assertf(ok, "unwrap: no driver work", loc = loc)
	slot^ = nil
	return driver
}

@(test)
driver__a_service_inside_a_service_is_busy :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	busy := atomic_create(0)
	defer support.arc_release(busy)
	Captures :: struct {
		counted: ^Shared_Atomic(int), // Strong.
		host:    int,
	}
	// The frame wake runs inside the service that publishes the result.
	options := CALLER_OPTIONS
	options.frame_wake = support.arc_closure_create(
		Captures{support.arc_clone(busy), sync.current_thread_id()},
		proc(env: rawptr) {
			c_ := (^Captures)(env)
			if sync.current_thread_id() == c_.host {
				if ok, err := service_slot(&reentrant_work); ok && err != nil {
					fmt.assertf(err.kind == .Busy, "%v: %s", err.kind, err.message)
					atomic_add(c_.counted, 1)
				}
			}
		},
		proc(env: ^Captures) {support.arc_release(env.counted)},
	)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	reentrant_work = driven.driver
	driven.driver = {}
	demand_frame(&map_, .Force, 1)
	until(&driven.wakes, proc(env: ^Shared_Atomic(int)) -> bool {
			ok, err := service_slot(&reentrant_work)
			fmt.assertf(ok, "unwrap: no driver work")
			expect_ok(err)
			return atomic_load(env) > 0
		}, busy)
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	testing.expect_value(t, len(results), 1)
	driven.driver = take_slot(&reentrant_work)
	driven_release(&driven, &map_)
}

@(test)
driver__a_detached_target_detaches_at_its_next_service :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	demand_frame(&map_, .Force, 1)
	frame_result_discard(driven_take_one(&driven, &map_))

	reply, detached := driven_reply(&driven, struct {})
	expect_ok(mln_runtime.map_detach_target(&map_, reply))
	// The runtime's thread runs what it had to before the read.
	wait(command(&map_, mln_runtime.map_camera))
	_, early, _ := support.receiver_try_recv(detached)
	testing.expect(t, !early, "the target retired before its detach was serviced")
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Detaching)
	_, detached_err := driven_serviced(&driven, detached)
	expect_ok(detached_err)
	testing.expect(t, driven.driver.finished)
	testing.expect_value(t, service(&driven.driver), mln_runtime.Service_Outcome.Ended)

	wait(command(&map_, mln_runtime.map_attach_target, offscreen(), mln_runtime.Attach_Options{}))
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
driver__a_target_released_while_attaching_lets_go_without_a_service :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	attached := start(command(&map_, mln_runtime.map_attach_target, offscreen(), CALLER_OPTIONS))
	driver, driver_err := mln_runtime.map_take_driver_work(&map_)
	expect_ok(driver_err)
	defer mln_runtime.driver_work_destroy(&driver)
	wait(command(&map_, mln_runtime.map_release))
	_, attached_err := reply_waiter_wait(attached)
	expect_kind(t, attached_err, .Target_Lost)
	testing.expect_value(t, service(&driver), mln_runtime.Service_Outcome.Ended)
	testing.expect(t, driver.finished)
}

@(test)
driver__an_abandon_completes_pending_work_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	pending := start(command(&map_, mln_runtime.map_reduce_memory_use))
	defer reply_waiter_destroy(&pending)
	demand_frame(&map_, .Force, 6)
	_, abandon_err := mln_runtime.map_abandon_target(&map_)
	expect_ok(abandon_err)
	ended, came, _ := reply_waiter_try_recv(&pending)
	testing.expect(t, came)
	expect_kind(t, ended.err, .Target_Lost)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Abandoned)

	// The next service lets go of the graphics objects, reports that the
	// session ended, and finishes the queued demand.
	testing.expect_value(t, service(&driven.driver), mln_runtime.Service_Outcome.Ended)
	testing.expect(t, driven.driver.finished)
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	if testing.expectf(t, len(results) == 1, "%v", results) {
		expect_end(t, &results[0], host(6), .Target_Not_Ready)
	}

	// And an abandoned target frees the map at once, even before its driver is
	// serviced again.
	second := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&second)
	_, abandon_err = mln_runtime.map_abandon_target(&map_)
	expect_ok(abandon_err)
	wait(command(&map_, mln_runtime.map_attach_target, offscreen(), mln_runtime.Attach_Options{}))
	testing.expect_value(t, service(&second.driver), mln_runtime.Service_Outcome.Ended)
	testing.expect(t, second.driver.finished)
	wait(command(&map_, mln_runtime.map_release))
}

// A release of a map whose target waits for its first service abandons it at
// once, and completes the work on its way there, on the releasing thread,
// inside `release`: a target command sent from one of those callbacks runs at
// once instead of deadlocking.
@(test)
driver__a_send_from_a_completion_that_a_release_settles_runs_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	attached := start(command(&map_, mln_runtime.map_attach_target, offscreen(), CALLER_OPTIONS))
	Unit_Result :: mln_runtime.Reply_Result(struct {})
	Captures :: struct {
		sent: support.Sender(Unit_Result), // Owned.
		map_: mln_runtime.Map, // Owned.
	}
	// The barrier's result, then that of the command sent from its callback.
	sent, received := result_channel(struct {})
	defer support.receiver_destroy(&received)
	barrier := support.task_make(
		Captures{sent, mln_runtime.map_clone(&map_)},
		proc(c_: ^Captures, result: Unit_Result) {
			ran := support.task_from_proc(proc(_: Unit_Result) {
					fmt.panicf("the callback ran")
				})
			resent := mln_runtime.map_render_barrier(&c_.map_, mln_runtime.reply_callback(ran))
			support.sender_send(c_.sent, result_keep(result))
			support.sender_send(c_.sent, result_keep(Unit_Result{err = resent}))
		},
		proc(c_: ^Captures) {
			support.sender_destroy(&c_.sent)
			mln_runtime.map_destroy(&c_.map_)
		},
	)
	expect_ok(mln_runtime.map_render_barrier(&map_, mln_runtime.reply_callback(barrier)))
	released := support.task_from_proc(proc(result: Unit_Result) {expect_ok(result.err)})
	expect_ok(mln_runtime.map_release(&map_, mln_runtime.reply_callback(released)))
	_, result_err := result_take(receive(received))
	_, resent_err := result_take(receive(received))
	expect_kind(t, result_err, .Target_Lost)
	expect_kind(t, resent_err, .Invalid_State)
	_, attached_err := reply_waiter_wait(attached)
	expect_kind(t, attached_err, .Target_Lost)
}

@(test)
driver__a_map_dispose_abandons_a_caller_driven_target_without_a_service :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	wait(command(&map_, mln_runtime.map_dispose))
	testing.expect_value(t, service(&driven.driver), mln_runtime.Service_Outcome.Ended)
	testing.expect(t, driven.driver.finished)
}

@(test)
driver__an_abandon_on_the_drivers_thread_keeps_only_open_gl_objects :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	// What an abandon keeps before the first frame and after it: an OpenGL
	// session's target, and its renderer's objects once it drew.
	Case :: struct {
		backend: mln_gfx.Type,
		kept:    [2]u32,
	}
	for case_ in ([?]Case{{.Vulkan, {0, 0}}, {.D3_D12, {0, 0}}, {.Open_GL, {1, 2}}}) {
		device, has_device := device_of(case_.backend)
		if !has_device do continue
		defer mln_engine.target_device_destroy(&device)
		for kept, rendered in case_.kept {
			target := mln_engine.Map_Target_Offscreen {
				size   = SIZE,
				device = mln_engine.target_device_clone(&device),
			}
			attached, driven := start_attach(&map_, target, CALLER_OPTIONS, count_make())
			defer driven_destroy(&driven)
			_, attached_err := driven_serviced(&driven, attached)
			expect_ok(attached_err)
			if rendered == 1 {
				demand_frame(&map_, .Force, 1)
				frame_result_discard(driven_take_one(&driven, &map_))
			}
			abandoned, abandon_err := mln_runtime.map_abandon_target(&map_)
			expect_ok(abandon_err)
			testing.expectf(t, abandoned == kept, "%v: kept %d, expected %d", case_.backend, abandoned, kept)
			testing.expect_value(t, service(&driven.driver), mln_runtime.Service_Outcome.Ended)
		}
	}
}

// The case of the test above for Metal, which frees its objects on the driver's
// thread, before the first frame and after it.
@(test)
port__driver__an_abandon_on_the_drivers_thread_keeps_no_metal_objects :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	device, has_device := device_of(.Metal)
	if !has_device do return
	defer mln_engine.target_device_destroy(&device)
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	for rendered in ([?]bool{false, true}) {
		target := mln_engine.Map_Target_Offscreen {
			size   = SIZE,
			device = mln_engine.target_device_clone(&device),
		}
		attached, driven := start_attach(&map_, target, CALLER_OPTIONS, count_make())
		defer driven_destroy(&driven)
		_, attached_err := driven_serviced(&driven, attached)
		expect_ok(attached_err)
		if rendered {
			demand_frame(&map_, .Force, 1)
			frame_result_discard(driven_take_one(&driven, &map_))
		}
		kept, abandon_err := mln_runtime.map_abandon_target(&map_)
		expect_ok(abandon_err)
		testing.expect_value(t, kept, 0)
		testing.expect_value(t, service(&driven.driver), mln_runtime.Service_Outcome.Ended)
	}
}

@(test)
driver__a_map_command_that_no_work_waits_for_wakes_no_driver :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	driven_settle(&driven, &map_)
	before := count_get(&driven.wakes)
	url := wait(command(&map_, mln_runtime.map_style_url))
	defer delete(url.? or_else "")
	testing.expect_value(t, count_get(&driven.wakes), before)
	// A demand waits for the commands sent before it, and wakes the driver.
	demand_frame(&map_, .Force, 1)
	testing.expect_value(t, count_get(&driven.wakes), before + 1)
	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.Rendered)
	driven_release(&driven, &map_)
}

@(test)
driver__a_caller_driven_session_asks_for_a_redraw_before_a_service :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	redraws := count_make()
	defer count_destroy(&redraws)
	options := CALLER_OPTIONS
	options.redraw_wake = count_wake(&redraws)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	demand_frame(&map_, .Force, 1)
	frame_result_discard(driven_take_one(&driven, &map_))
	before := count_get(&redraws)
	// The host hears of the change from the map's thread, and services the
	// session only once it demands the frame.
	wait(command(&map_, mln_runtime.map_set_style_json, solid_style("#0000ff")))
	count_wait_for(&redraws, before + 1)
	demand_frame(&map_, .If_Changed, 2)
	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.Rendered)
	// The queued update that woke the host doesn't wake it again once its
	// demand answers it.
	testing.expect_value(t, count_get(&redraws), before + 1)
	driven_release(&driven, &map_)
}

@(test)
driver__dropping_the_driver_work_abandons_the_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	pending := start(command(&map_, mln_runtime.map_reduce_memory_use))
	driven_destroy(&driven)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Abandoned)
	_, pending_err := reply_waiter_wait(pending)
	expect_kind(t, pending_err, .Target_Lost)
	wait(command(&map_, mln_runtime.map_attach_target, offscreen(), mln_runtime.Attach_Options{}))
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
driver__one_thread_drives_the_sessions_of_two_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	red := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&red)
	blue := map_of(&runtime_, "#0000ff")
	defer mln_runtime.map_destroy(&blue)
	// One count of both sessions' wakes, which the thread waits on.
	wakes := count_make()
	defer count_destroy(&wakes)
	Side :: struct {
		map_:    ^mln_runtime.Map,
		driven:  Driven,
		results: [dynamic]mln_engine.Frame_Result,
	}
	sides := [2]Side{{map_ = &red}, {map_ = &blue}}
	for &side in sides {
		side.driven = attach_counting(side.map_, CALLER_OPTIONS, count_clone(&wakes))
		side.results = make([dynamic]mln_engine.Frame_Result)
	}
	defer for &side in sides {
		driven_destroy(&side.driven)
		frame_results_destroy(&side.results)
	}
	demand_frame(&red, .Force, 1)
	demand_frame(&blue, .Force, 2)
	until(&wakes, proc(sides: ^[2]Side) -> bool {
			for &side in sides {
				service(&side.driven.driver)
			}
			for &side in sides {
				extend_with_frame_results(&side.results, side.map_)
			}
			return len(sides[0].results) != 0 && len(sides[1].results) != 0
		}, &sides)
	testing.expect_value(t, driven_center_pixel(&sides[0].driven, &red), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, driven_center_pixel(&sides[1].driven, &blue), [4]u8{0, 0, 255, 255})
	driven_release(&sides[0].driven, &red)
	driven_release(&sides[1].driven, &blue)
}

@(test)
driver__a_read_before_resize_sees_the_frame_demanded_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	demand_frame(&map_, .Force, 0)
	pixels_reply, pixels := driven_reply(&driven, mln_style.Premultiplied_Image)
	expect_ok(mln_runtime.map_read_texture(&map_, pixels_reply))
	resized_reply, resized := driven_reply(&driven, mln_runtime.Applied)
	expect_ok(
		mln_runtime.map_resize(&map_, mln_engine.Logical_Extent{size = {32, 48}, scale_factor = 1.0}, resized_reply),
	)
	// Let the map start resizing before the driver services the earlier draw.
	wait(command(&map_, mln_runtime.map_camera))
	image, image_err := driven_serviced(&driven, pixels)
	expect_ok(image_err)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, image.size, SIZE)
	_, resized_err := driven_serviced(&driven, resized)
	expect_ok(resized_err)
	driven_release(&driven, &map_)
}

@(test)
driver__a_caller_driven_session_resizes_in_order_with_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	reply, resized := driven_reply(&driven, mln_runtime.Applied)
	expect_ok(mln_runtime.map_resize(&map_, mln_engine.Logical_Extent{size = {32, 48}, scale_factor = 1.0}, reply))
	demand_frame(&map_, .Force, 1)
	applied, applied_err := driven_serviced(&driven, resized)
	expect_ok(applied_err)
	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.Rendered)
	testing.expect(t, result.map_update_generation >= applied.render_update_generation)
	testing.expect_value(t, frame_view(&result).extent.size, mln_style.Size{32, 48})
	testing.expect_value(t, render_snapshot(&map_).generation, 2)
	driven_release(&driven, &map_)
}

// A layer that panics as it draws and as it deinitializes.
Panicking_Layer :: struct {
	using arc:     support.Arc,
	lending_host:  Lending_Host,
	deinitialized: ^Shared_Atomic(bool), // Strong.
}

@(rodata)
panicking_layer_vtable := Lending_Host_VTable {
	prerender    = panicking_layer_prerender,
	deinitialize = panicking_layer_deinitialize,
}

panicking_layer_prerender :: proc(self: ^Lending_Host, _: ^Prerender_Parameters) {
	fmt.panicf("drawing the layer")
}

panicking_layer_deinitialize :: proc(self: ^Lending_Host) {
	atomic_store(container_of(self, Panicking_Layer, "lending_host").deinitialized, true)
	fmt.panicf("deinitializing the layer")
}

@(test)
driver__a_deferred_barrier_completes_when_drawing_and_deinitializing_a_layer_both_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	if !testkit.in_child_run() {
		if !testkit.require_service(t, testkit.HAS_THREAD_END, "the message of a panic") do return
		expect_child_panics(t, #procedure, "drawing the layer")
		return
	}
	runtime_ := lends_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	deinitialized := atomic_create(false)
	defer support.arc_release(deinitialized)
	layer_ := support.arc_create(
		Panicking_Layer{deinitialized = support.arc_clone(deinitialized)},
		proc(self: ^Panicking_Layer) {support.arc_release(self.deinitialized)},
	)
	layer_.lending_host = {
		owner  = &layer_.arc,
		vtable = &panicking_layer_vtable,
	}
	wait(command(&map_, add_layer, "panics", &layer_.lending_host))

	// Let the driver defer the barrier behind a frame waiting for a map command.
	open, gate := support.channel_make(struct {})
	defer support.sender_destroy(&open)
	post_with_core(&map_, gate, proc(gate: ^support.Receiver(struct {}), _: ^mln_engine.Map) {
		receive(gate^)
	}, proc(gate: ^support.Receiver(struct {})) {support.receiver_destroy(gate)})
	demand_frame(&map_, .Force, 1)
	barrier := start(command(&map_, mln_runtime.map_render_barrier))
	defer reply_waiter_destroy(&barrier)
	service(&driven.driver)
	_, early, _ := reply_waiter_try_recv(&barrier)
	testing.expect(t, !early)
	testing.expect(t, support.sender_send(open))

	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.Failed)
	testing.expect(t, atomic_load(deinitialized))
	completed, came, _ := reply_waiter_try_recv(&barrier)
	testing.expect(t, came, "the driver completed the deferred barrier")
	expect_ok(completed.err)
	driven_release(&driven, &map_)
}

@(test)
driver__panicking_wakes_leave_the_frame_and_the_reentrant_barrier_reply_intact :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	if !testkit.in_child_run() {
		if !testkit.require_service(t, testkit.HAS_THREAD_END, "the message of a panic") do return
		expect_child_panics(t, #procedure, "host driver wake panicked")
		return
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	frames := count_make()
	defer count_destroy(&frames)
	Unit_Result :: mln_runtime.Reply_Result(struct {})
	tx, rx := result_channel(struct {})
	defer support.receiver_destroy(&rx)
	armed := atomic_create(false)
	defer support.arc_release(armed)
	Captures :: struct {
		once:   ^Shared_Atomic(bool), // Strong.
		tx:     support.Sender(Unit_Result), // Owned.
		reader: mln_runtime.Map, // Owned.
	}
	options := CALLER_OPTIONS
	options.driver_work_wake = support.arc_closure_create(
		Captures{support.arc_clone(armed), tx, mln_runtime.map_clone(&map_)},
		proc(env: rawptr) {
			c_ := (^Captures)(env)
			if atomic_swap(c_.once, false) {
				callback := support.task_make(
					support.sender_clone(c_.tx),
					proc(tx: ^support.Sender(Unit_Result), result: Unit_Result) {
						fmt.assertf(support.sender_send(tx^, result_keep(result)), "unwrap: the test is gone")
					},
					proc(tx: ^support.Sender(Unit_Result)) {support.sender_destroy(tx)},
				)
				expect_ok(mln_runtime.map_render_barrier(&c_.reader, mln_runtime.reply_callback(callback)))
				fmt.panicf("host driver wake panicked")
			}
		},
		proc(c_: ^Captures) {
			support.arc_release(c_.once)
			support.sender_destroy(&c_.tx)
			mln_runtime.map_destroy(&c_.reader)
		},
	)
	options.frame_wake = support.arc_closure_create(count_clone(&frames), proc(env: rawptr) {
			count_add((^Count)(env))
			fmt.panicf("host frame wake panicked")
		}, count_destroy)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	driven_settle(&driven, &map_)
	atomic_store(armed, true)
	demand_frame(&map_, .Force, 1)
	service(&driven.driver)
	testing.expect_value(t, count_get(&frames), 1)
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	testing.expect(t, len(results) > 0 && results[0].origin == host(1))
	completed, came, _ := support.receiver_try_recv(rx)
	testing.expect(t, came)
	_, completed_err := result_take(completed)
	expect_ok(completed_err)
	driven_release(&driven, &map_)
}

@(test)
driver__a_driver_wake_can_retire_itself_even_if_both_the_wake_and_its_drop_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	if !testkit.in_child_run() {
		if !testkit.require_service(t, testkit.HAS_THREAD_END, "the message of a panic") do return
		expect_child_panics(t, #procedure, "host driver wake panicked after retiring itself")
		return
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	drops := count_make()
	defer count_destroy(&drops)
	Captures :: struct {
		held:   Count, // Owned.
		target: mln_runtime.Map, // Owned.
	}
	options := CALLER_OPTIONS
	options.driver_work_wake = support.arc_closure_create(
		Captures{count_clone(&drops), mln_runtime.map_clone(&map_)},
		proc(env: rawptr) {
			driver, err := mln_runtime.map_take_driver_work(&(^Captures)(env).target)
			expect_ok(err)
			mln_runtime.driver_work_destroy(&driver)
			fmt.panicf("host driver wake panicked after retiring itself")
		},
		proc(c_: ^Captures) {
			count_add(&c_.held)
			count_destroy(&c_.held)
			mln_runtime.map_destroy(&c_.target)
			fmt.panicf("host driver wake panicked on drop")
		},
	)
	on_claim :: proc(_, _: u64, map_: ^mln_runtime.Map) {
		// Let the bind reply land before the initial wake on this thread.
		wait(command(map_, mln_runtime.map_camera))
	}
	attached := start_attach_with(&map_, offscreen(), options, on_claim, &map_)
	testing.expect_value(t, count_get(&drops), 1)
	_, attached_err := reply_waiter_wait(attached)
	expect_kind(t, attached_err, .Target_Lost)
	wait(command(&map_, mln_runtime.map_release))
}

// What the runtime does once the callbacks of the three panic tests above have
// returned, on hosts that don't panic: a panic ends the process.

// A barrier that waits behind a frame completes with it.
@(test)
port__driver__a_deferred_barrier_completes_with_the_frame_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)

	open, gate := support.channel_make(struct {})
	defer support.sender_destroy(&open)
	post_with_core(&map_, gate, proc(gate: ^support.Receiver(struct {}), _: ^mln_engine.Map) {
		receive(gate^)
	}, proc(gate: ^support.Receiver(struct {})) {support.receiver_destroy(gate)})
	demand_frame(&map_, .Force, 1)
	barrier := start(command(&map_, mln_runtime.map_render_barrier))
	defer reply_waiter_destroy(&barrier)
	service(&driven.driver)
	_, early, _ := reply_waiter_try_recv(&barrier)
	testing.expect(t, !early)
	testing.expect(t, support.sender_send(open))

	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, host(1), .Rendered)
	completed, came, _ := reply_waiter_try_recv(&barrier)
	testing.expect(t, came, "the driver completed the deferred barrier")
	expect_ok(completed.err)
	driven_release(&driven, &map_)
}

// A barrier that the driver wake sends as a demand wakes it completes in the
// service that draws the frame, whose wake comes once.
@(test)
port__driver__a_barrier_from_the_driver_wake_completes_beside_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	frames := count_make()
	defer count_destroy(&frames)
	Unit_Result :: mln_runtime.Reply_Result(struct {})
	tx, rx := result_channel(struct {})
	defer support.receiver_destroy(&rx)
	armed := atomic_create(false)
	defer support.arc_release(armed)
	Captures :: struct {
		once:   ^Shared_Atomic(bool), // Strong.
		tx:     support.Sender(Unit_Result), // Owned.
		reader: mln_runtime.Map, // Owned.
	}
	options := CALLER_OPTIONS
	options.driver_work_wake = support.arc_closure_create(
		Captures{support.arc_clone(armed), tx, mln_runtime.map_clone(&map_)},
		proc(env: rawptr) {
			c_ := (^Captures)(env)
			if atomic_swap(c_.once, false) {
				callback := support.task_make(
					support.sender_clone(c_.tx),
					proc(tx: ^support.Sender(Unit_Result), result: Unit_Result) {
						fmt.assertf(support.sender_send(tx^, result_keep(result)), "unwrap: the test is gone")
					},
					proc(tx: ^support.Sender(Unit_Result)) {support.sender_destroy(tx)},
				)
				expect_ok(mln_runtime.map_render_barrier(&c_.reader, mln_runtime.reply_callback(callback)))
			}
		},
		proc(c_: ^Captures) {
			support.arc_release(c_.once)
			support.sender_destroy(&c_.tx)
			mln_runtime.map_destroy(&c_.reader)
		},
	)
	options.frame_wake = count_wake(&frames)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	driven_settle(&driven, &map_)
	atomic_store(armed, true)
	demand_frame(&map_, .Force, 1)
	service(&driven.driver)
	testing.expect_value(t, count_get(&frames), 1)
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	if testing.expectf(t, len(results) == 1, "%v", results) {
		expect_end(t, &results[0], host(1), .Rendered)
	}
	completed, came, _ := support.receiver_try_recv(rx)
	testing.expect(t, came)
	_, completed_err := result_take(completed)
	expect_ok(completed_err)
	driven_release(&driven, &map_)
}

// A driver wake that drops the session's driver work, and so the session's
// reference to the wake itself, stays whole while it runs and drops once.
@(test)
port__driver__a_driver_wake_can_retire_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	drops := count_make()
	defer count_destroy(&drops)
	early := atomic_create(-1)
	defer support.arc_release(early)
	Captures :: struct {
		held:   Count, // Owned. Its drops.
		early:  ^Shared_Atomic(int), // Strong. The drops as the wake ends.
		target: mln_runtime.Map, // Owned.
	}
	options := CALLER_OPTIONS
	options.driver_work_wake = support.arc_closure_create(
	Captures{count_clone(&drops), support.arc_clone(early), mln_runtime.map_clone(&map_)},
	proc(env: rawptr) {
		c_ := (^Captures)(env)
		// References of the call's own, which still read if the captures drop
		// before the wake returns.
		drops := count_clone(&c_.held)
		defer count_destroy(&drops)
		early := support.arc_clone(c_.early)
		defer support.arc_release(early)
		driver, err := mln_runtime.map_take_driver_work(&c_.target)
		expect_ok(err)
		mln_runtime.driver_work_destroy(&driver)
		atomic_store(early, count_get(&drops))
	},
	proc(c_: ^Captures) {
		count_add(&c_.held)
		count_destroy(&c_.held)
		support.arc_release(c_.early)
		mln_runtime.map_destroy(&c_.target)
	},
	)
	on_claim :: proc(_, _: u64, map_: ^mln_runtime.Map) {
		// Let the bind reply land before the initial wake on this thread.
		wait(command(map_, mln_runtime.map_camera))
	}
	attached := start_attach_with(&map_, offscreen(), options, on_claim, &map_)
	testing.expect_value(t, atomic_load(early), 0)
	testing.expect_value(t, count_get(&drops), 1)
	_, attached_err := reply_waiter_wait(attached)
	expect_kind(t, attached_err, .Target_Lost)
	wait(command(&map_, mln_runtime.map_release))
}

// A map that a wake reads once the test has set it. Crosses threads.
Map_Cell :: struct {
	using arc: support.Arc,
	map_:      mln_runtime.Map, // Owned. Written once, before `is_set`.
	is_set:    bool, // atomic
}

map_cell_create :: proc() -> ^Map_Cell {
	return support.arc_create(Map_Cell{}, proc(self: ^Map_Cell) {mln_runtime.map_destroy(&self.map_)})
}

// Takes ownership of `map_`.
map_cell_set :: proc(self: ^Map_Cell, map_: mln_runtime.Map) {
	self.map_ = map_
	sync.atomic_store_explicit(&self.is_set, true, .Release)
}

// Nil until the cell is set. Borrowed: valid as long as the cell.
map_cell_get :: proc(self: ^Map_Cell) -> ^mln_runtime.Map {
	return &self.map_ if sync.atomic_load_explicit(&self.is_set, .Acquire) else nil
}

@(test)
driver__the_driver_wake_runs_with_the_session_unlocked :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	cell := map_cell_create()
	defer support.arc_release(cell)
	reads := count_make()
	defer count_destroy(&reads)
	Captures :: struct {
		reader:  ^Map_Cell, // Strong.
		counted: Count, // Owned.
	}
	// The wake reads the session's state, which a lock held across the wake
	// would deadlock.
	options := CALLER_OPTIONS
	options.driver_work_wake = support.arc_closure_create(
		Captures{support.arc_clone(cell), count_clone(&reads)},
		proc(env: rawptr) {
			c_ := (^Captures)(env)
			if map_ := map_cell_get(c_.reader); map_ != nil {
				_ = render_snapshot(map_)
				_, err := mln_runtime.map_render_capabilities(map_)
				expect_ok(err)
				count_add(&c_.counted)
			}
		},
		proc(c_: ^Captures) {
			support.arc_release(c_.reader)
			count_destroy(&c_.counted)
		},
	)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	map_cell_set(cell, mln_runtime.map_clone(&map_))
	driven_settle(&driven, &map_)
	before := count_get(&reads)
	demand_frame(&map_, .Force, 1)
	testing.expect_value(t, count_get(&reads), before + 1)
	frame_result_discard(driven_take_one(&driven, &map_))
	driven_settle(&driven, &map_)
	before = count_get(&reads)
	reply, detached := driven_reply(&driven, struct {})
	expect_ok(mln_runtime.map_detach_target(&map_, reply))
	testing.expect_value(t, count_get(&reads), before + 1)
	_, detached_err := driven_serviced(&driven, detached)
	expect_ok(detached_err)
	wait(command(&map_, mln_runtime.map_release))
}

// The driver work that `a_service_from_the_driver_wake_is_never_busy`'s
// wake services. A `From_Wake_Guard` empties it.
@(thread_local)
from_wake_work: Maybe(mln_runtime.Driver_Work)

// Stops the wake and drops the driver work before the thread's locals go,
// so that a failing test fails with its own message.
From_Wake_Guard :: distinct ^Shared_Atomic(bool) // Strong.

from_wake_guard_destroy :: proc(self: ^From_Wake_Guard) {
	if self^ == nil {
		return
	}
	flag := (^Shared_Atomic(bool))(self^)
	atomic_store(flag, false)
	slot := &from_wake_work
	driver := slot^
	slot^ = nil
	if work, held := &driver.?; held {
		mln_runtime.driver_work_destroy(work)
	}
	support.arc_release(flag)
	self^ = nil
}

// The frame wake of two tests: it demands frame 2 of the map in `reader`'s
// cell, once, and adds one to `demanded`. Takes ownership of `reader`, a strong
// reference.
demand_once_wake :: proc(reader: ^Map_Cell, demanded: ^Shared_Atomic(bool)) -> mln_runtime.Wake {
	Captures :: struct {
		reader: ^Map_Cell, // Strong.
		once:   ^Shared_Atomic(bool), // Strong.
	}
	return support.arc_closure_create(Captures{reader, support.arc_clone(demanded)}, proc(env: rawptr) {
		c_ := (^Captures)(env)
		if map_ := map_cell_get(c_.reader); map_ != nil && !atomic_swap(c_.once, true) {
			demand_frame(map_, .Force, 2)
		}
	}, proc(c_: ^Captures) {
		support.arc_release(c_.reader)
		support.arc_release(c_.once)
	})
}

@(test)
driver__a_service_from_the_driver_wake_is_never_busy :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	busy := atomic_create(0)
	defer support.arc_release(busy)
	active := atomic_create(true)
	defer support.arc_release(active)
	Captures :: struct {
		live:    ^Shared_Atomic(bool), // Strong.
		counted: ^Shared_Atomic(int), // Strong.
		host:    int,
	}
	// The host services from the wake whenever it comes on its own thread,
	// until the test ends.
	options := CALLER_OPTIONS
	options.driver_work_wake = support.arc_closure_create(
		Captures{support.arc_clone(active), support.arc_clone(busy), sync.current_thread_id()},
		proc(env: rawptr) {
			c_ := (^Captures)(env)
			if atomic_load(c_.live) && sync.current_thread_id() == c_.host {
				if ok, err := service_slot(&from_wake_work); ok && err != nil && err.kind == .Busy {
					atomic_add(c_.counted, 1)
				}
			}
		},
		proc(c_: ^Captures) {
			support.arc_release(c_.live)
			support.arc_release(c_.counted)
		},
	)
	cell := map_cell_create()
	defer support.arc_release(cell)
	demanded := atomic_create(false)
	defer support.arc_release(demanded)
	// The first frame demands another from inside the service, which used to
	// wake the driver there.
	options.frame_wake = demand_once_wake(support.arc_clone(cell), demanded)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	map_cell_set(cell, mln_runtime.map_clone(&map_))
	from_wake_work = driven.driver
	driven.driver = {}
	guard := From_Wake_Guard(support.arc_clone(active))
	defer from_wake_guard_destroy(&guard)
	Env :: struct {
		map_:   ^mln_runtime.Map,
		tokens: [dynamic]u64,
		want:   int,
	}
	env := Env {
		map_   = &map_,
		tokens = make([dynamic]u64),
	}
	defer delete(env.tokens)
	for token in ([?]u64{1, 3, 4, 5}) {
		demand_frame(&map_, .Force, token)
		env.want = 2 if token == 1 else len(env.tokens) + 1
		until(&driven.wakes, proc(c_: ^Env) -> bool {
				ok, err := service_slot(&from_wake_work)
				fmt.assertf(ok, "unwrap: no driver work")
				expect_ok(err)
				results := drain_frame_results(c_.map_)
				defer frame_results_destroy(&results)
				for result in results {
					if token, is_host := result.origin.(u64); is_host {
						append(&c_.tokens, token)
					}
				}
				return len(c_.tokens) >= c_.want
			}, &env)
	}
	testing.expectf(t, len(env.tokens) == 5, "%v", env.tokens)
	for token, i in env.tokens {
		testing.expect_value(t, token, u64(i + 1))
	}
	testing.expect(t, atomic_load(busy) == 0, "a service from the wake was busy")
	atomic_store(active, false)
	driven.driver = take_slot(&from_wake_work)
	driven_release(&driven, &map_)
}

@(test)
driver__work_sent_inside_a_service_runs_there_without_a_wake :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	cell := map_cell_create()
	defer support.arc_release(cell)
	demanded := atomic_create(false)
	defer support.arc_release(demanded)
	// The frame wake runs inside the service, and demands another frame
	// there, once.
	options := CALLER_OPTIONS
	options.frame_wake = demand_once_wake(support.arc_clone(cell), demanded)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	wakes := count_clone(&driven.wakes)
	defer count_destroy(&wakes)
	map_cell_set(cell, mln_runtime.map_clone(&map_))
	driven_settle(&driven, &map_)
	demand_frame(&map_, .Force, 1)
	before := count_get(&wakes)
	service(&driven.driver)
	testing.expect(t, atomic_load(demanded))
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	if testing.expectf(t, len(results) == 2, "%v", results) {
		testing.expect_value(t, results[0].origin, host(1))
		testing.expect_value(t, results[1].origin, host(2))
	}
	// The service ran the demand sent inside it without a wake, and the host
	// gets the wake for work that comes after the service.
	testing.expect(t, count_get(&wakes) == before, "a wake inside the service")
	demand_frame(&map_, .Force, 3)
	testing.expect(t, count_get(&wakes) > before, "no wake for work after the service")
	result := driven_take_one(&driven, &map_)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.origin, host(3))
	driven_release(&driven, &map_)
}

// What a callback that abandons its session sends: the callback's own error,
// and the abandon's, as kinds, nil for none.
Abandoned :: struct {
	result:  Maybe(mln_style.Error_Kind),
	abandon: Maybe(mln_style.Error_Kind),
}

// The kind of `err`, or nil for none.
kind_of :: proc(err: mln_style.Error) -> Maybe(mln_style.Error_Kind) {
	return nil if err == nil else err.kind
}

@(test)
driver__an_abandon_from_a_completion_inside_a_service_is_busy :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	Captures :: struct {
		sender:    support.Sender(Abandoned), // Owned.
		abandoned: mln_runtime.Map, // Owned.
	}
	sender, receiver := support.channel_make(Abandoned)
	callback := support.task_make(
		Captures{sender, mln_runtime.map_clone(&map_)},
		proc(c_: ^Captures, result: mln_runtime.Reply_Result(struct {})) {
			_, err := mln_runtime.map_abandon_target(&c_.abandoned)
			support.sender_send(c_.sender, Abandoned{kind_of(result.err), kind_of(err)})
		},
		proc(c_: ^Captures) {
			support.sender_destroy(&c_.sender)
			mln_runtime.map_destroy(&c_.abandoned)
		},
	)
	expect_ok(mln_runtime.map_render_barrier(&map_, mln_runtime.reply_callback(callback)))
	Env :: struct {
		receiver: support.Receiver(Abandoned),
		received: Abandoned,
		ok:       bool,
	}
	env := Env {
		receiver = receiver,
	}
	defer support.receiver_destroy(&env.receiver)
	driven_service_until(&driven, proc(c_: ^Env) -> bool {
			if !c_.ok {
				c_.received, c_.ok, _ = support.receiver_try_recv(c_.receiver)
			}
			return c_.ok
		}, &env)
	testing.expect_value(t, env.received.result, nil)
	testing.expect_value(t, env.received.abandon, mln_style.Error_Kind.Busy)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Attached)
	driven_release(&driven, &map_)
}

// Abandons the target of `map_` on another thread, and waits for it. Takes
// ownership of `map_`.
@(private = "package")
abandon_elsewhere :: proc(map_: mln_runtime.Map) -> (kept: u32, kind: Maybe(mln_style.Error_Kind)) {
	Kept :: struct {
		kept: u32,
		kind: Maybe(mln_style.Error_Kind),
	}
	abandon := spawn(map_, proc(other: ^mln_runtime.Map) -> Kept {
		defer mln_runtime.map_destroy(other)
		kept, err := mln_runtime.map_abandon_target(other)
		return {kept, kind_of(err)}
	})
	result := spawned_join(abandon)
	return result.kept, result.kind
}

@(test)
driver__an_abandon_while_another_thread_services_is_busy :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	cell := map_cell_create()
	defer support.arc_release(cell)
	Captures :: struct {
		reader: ^Map_Cell, // Strong.
		sender: support.Sender(Maybe(mln_style.Error_Kind)), // Owned.
		host:   int,
	}
	sender, receiver := support.channel_make(Maybe(mln_style.Error_Kind))
	defer support.receiver_destroy(&receiver)
	// The frame wake runs inside the host's service, and has another thread
	// abandon the session meanwhile.
	options := CALLER_OPTIONS
	options.frame_wake = support.arc_closure_create(
		Captures{support.arc_clone(cell), sender, sync.current_thread_id()},
		proc(env: rawptr) {
			c_ := (^Captures)(env)
			if sync.current_thread_id() != c_.host {
				return
			}
			if map_ := map_cell_get(c_.reader); map_ != nil {
				_, kind := abandon_elsewhere(mln_runtime.map_clone(map_))
				support.sender_send(c_.sender, kind)
			}
		},
		proc(c_: ^Captures) {
			support.arc_release(c_.reader)
			support.sender_destroy(&c_.sender)
		},
	)
	driven := attach(&map_, options)
	defer driven_destroy(&driven)
	map_cell_set(cell, mln_runtime.map_clone(&map_))
	demand_frame(&map_, .Force, 1)
	frame_result_discard(driven_take_one(&driven, &map_))
	abandon, came, _ := support.receiver_try_recv(receiver)
	testing.expect(t, came)
	testing.expect_value(t, abandon, mln_style.Error_Kind.Busy)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Attached)
	driven_release(&driven, &map_)
}

@(test)
driver__an_abandon_off_the_drivers_thread_keeps_the_graphics_objects :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	demand_frame(&map_, .Force, 1)
	frame_result_discard(driven_take_one(&driven, &map_))
	// Only the driver's thread may free them, and the host may destroy what
	// they were made on once the abandon returns.
	kept, kind := abandon_elsewhere(mln_runtime.map_clone(&map_))
	testing.expect_value(t, kind, nil)
	testing.expect_value(t, kept, 2)
	testing.expect_value(t, render_snapshot(&map_).state, mln_runtime.Render_Session_State.Abandoned)
	testing.expect_value(t, service(&driven.driver), mln_runtime.Service_Outcome.Ended)
	testing.expect(t, driven.driver.finished)
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
driver__a_caller_driven_session_renders_the_tiles_that_its_workers_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	style := `{"version":8,"sources":{"points":{"type":"geojson","data":{"type":"Feature","properties":{},
        "geometry":{"type":"Point","coordinates":[0,0]}}}},"layers":[{"id":"bg","type":"background",
        "paint":{"background-color":"#ff0000"}},{"id":"circle","type":"circle","source":"points",
        "paint":{"circle-radius":20,"circle-color":"#0000ff"}}]}`
	wait(command(&map_, mln_runtime.map_set_style_json, style))
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)
	// The first frame finds the tile still parsing, and a frame after it
	// has parsed draws the circle.
	token: u64
	for center_pixel_after(&driven, &map_, &token) != {0, 0, 255, 255} {}
	driven_release(&driven, &map_)
}

// Renders a frame, forced the first time and then one that waits for the
// map's next update, and reads its center pixel.
center_pixel_after :: proc(driven: ^Driven, map_: ^mln_runtime.Map, token: ^u64, loc := #caller_location) -> [4]u8 {
	token^ += 1
	mode := mln_engine.Demand_Mode.Force if token^ == 1 else .Wait_For_Update
	demand_frame(map_, mode, token^, loc)
	frame_result_discard(driven_take_one(driven, map_, loc))
	return driven_center_pixel(driven, map_, loc)
}

// A still image that fails while the next one waits behind it ends its own
// demand, and the next one gets a demand of its own: each image's demand
// finishes with a result.
@(test)
driver__each_still_image_ends_its_own_demand :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	// The first tile fails, and every later one is empty.
	requests := atomic_create(0)
	defer support.arc_release(requests)
	Captures :: struct {
		counter: ^Shared_Atomic(int), // Strong.
	}
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(
			Captures{support.arc_clone(requests)},
			proc(env: rawptr, request: mln_engine.Resource_Request) {
				response: mln_engine.Response
				if atomic_add((^Captures)(env).counter, 1) == 0 {
					response = mln_engine.response_error(mln_engine.resource_error_make(.Other, "no tile here"))
				} else {
					response = mln_engine.response_no_content()
				}
				_ = mln_engine.resource_request_respond(request, response)
			},
			proc(env: ^Captures) {support.arc_release(env.counter)},
		),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_resource_provider, provider))
	options := map_options()
	options.map_.size = SIZE
	options.map_.map_mode = .Static
	map_ := map_with(&runtime_, options)
	defer mln_runtime.map_destroy(&map_)
	wait(
		command(
			&map_,
			mln_runtime.map_set_style_json,
			`{"version":8,"sources":{"tiles":{"type":"vector","tiles":["custom://tiles/{z}/{x}/{y}.pbf"],"minzoom":0,"maxzoom":0}},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff0000"}},{"id":"fill","type":"fill","source":"tiles","source-layer":"any"}]}`,
		),
	)
	driven := attach(&map_, CALLER_OPTIONS)
	defer driven_destroy(&driven)

	// The session renders the first image until its tile fails, and the map
	// fails the image on the runtime's thread, then tells the session. The
	// test syncs with the runtime's thread before each service, and stops
	// servicing once the image has failed, so that the session hears of the
	// failure only after the map waits for the second image already. The
	// failure needs no service, so it wakes the loop itself.
	first_reply, failed := driven_reply(&driven, struct {})
	defer support.receiver_destroy(&failed)
	expect_ok(mln_runtime.map_request_still_image(&map_, first_reply))
	first: mln_runtime.Reply_Result(struct {})
	for {
		seen := count_get(&driven.wakes)
		// A read behind the task that fails the image completes after it.
		wait(command(&map_, mln_runtime.map_camera))
		if result, came, _ := support.receiver_try_recv(failed); came {
			first = result
			break
		}
		service(&driven.driver)
		count_wait_for(&driven.wakes, seen + 1)
	}
	_, first_err := result_take(first)
	expect_kind(t, first_err, .Failed)
	second_reply, second := driven_reply(&driven, struct {})
	expect_ok(mln_runtime.map_request_still_image(&map_, second_reply))
	// A read behind the request: the map waits for the second image.
	wait(command(&map_, mln_runtime.map_camera))
	_, second_err := driven_serviced(&driven, second)
	expect_ok(second_err)
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	if testing.expectf(t, len(results) == 2, "%v", results) {
		expect_end(t, &results[0], mln_engine.Demand_Origin_Still_Image{}, .No_Update)
		expect_end(t, &results[1], mln_engine.Demand_Origin_Still_Image{}, .Rendered)
	}
	driven_release(&driven, &map_)
}

@(test)
driver__a_caller_driven_attach_wakes_the_driver_only_after_with_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_of(&runtime_, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	// Abandoning inside `on_claim` must leave the driver unwoken: the wake must
	// neither have been queued before `on_claim` nor run from the runtime's
	// thread while `on_claim` is still publishing the target.
	first_wakes := count_make()
	defer count_destroy(&first_wakes)
	wake := count_wake(&first_wakes)
	registered := support.arc_downgrade(wake)
	defer support.weak_release(&registered)
	options := CALLER_OPTIONS
	options.driver_work_wake = wake
	Abandon :: struct {
		t:     ^testing.T,
		map_:  ^mln_runtime.Map,
		wakes: ^Count,
	}
	abandon := Abandon{t, &map_, &first_wakes}
	abandon_claim :: proc(_, _: u64, c_: ^Abandon) {
		wait(command(c_.map_, mln_runtime.map_camera))
		testing.expect(c_.t, count_get(c_.wakes) == 0, "driver-work wake ran before attach_target_with returned")
		_, err := mln_runtime.map_abandon_target(c_.map_)
		expect_ok(err)
	}
	lost := start_attach_with(&map_, offscreen(), options, abandon_claim, &abandon)
	testing.expect(
		t,
		count_get(&first_wakes) == 0,
		"driver-work wake ran for a target abandoned inside attach_target_with",
	)
	_, lost_err := reply_waiter_wait(lost)
	expect_kind(t, lost_err, .Target_Lost)

	testing.expect(t, support.weak_upgrade(registered) == nil)

	// A normal attach wakes the driver once after `on_claim` returns.
	published := atomic_create(false)
	defer support.arc_release(published)
	seen_early := atomic_create(false)
	defer support.arc_release(seen_early)
	wakes := count_make()
	Captures :: struct {
		flag:  ^Shared_Atomic(bool), // Strong.
		early: ^Shared_Atomic(bool), // Strong.
	}
	early_wake := support.arc_closure_create(
		Captures{support.arc_clone(published), support.arc_clone(seen_early)},
		proc(env: rawptr) {
			c_ := (^Captures)(env)
			if !atomic_load(c_.flag) {
				atomic_store(c_.early, true)
			}
		},
		proc(c_: ^Captures) {
			support.arc_release(c_.flag)
			support.arc_release(c_.early)
		},
	)
	options = CALLER_OPTIONS
	options.driver_work_wake = count_wake_after(&wakes, early_wake)
	reply, attached := waking_reply(struct {}, &wakes)
	Publish :: struct {
		map_:      ^mln_runtime.Map,
		published: ^Shared_Atomic(bool),
	}
	publish := Publish{&map_, published}
	publish_claim :: proc(_, _: u64, c_: ^Publish) {
		wait(command(c_.map_, mln_runtime.map_camera))
		atomic_store(c_.published, true)
	}
	expect_ok(mln_runtime.map_attach_target_with(&map_, offscreen(), options, reply, publish_claim, &publish))
	testing.expect(t, !atomic_load(seen_early), "driver-work wake ran before attach_target_with published the target")
	testing.expect(t, count_get(&wakes) == 1, "driver-work wake did not run after attach_target_with returned")
	driven := driven_of(&map_, wakes)
	defer driven_destroy(&driven)
	_, attached_err := driven_serviced(&driven, attached)
	expect_ok(attached_err)
	driven_release(&driven, &map_)
}
