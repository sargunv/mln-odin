#+test
#+private file
package mln_ffi_runtime

@(require) import "core:slice" // feature: sqlite-cache, memory-cache
import "core:strings"
import "core:sync"
import "core:testing"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// A callback that sends the result, whose error becomes a copy from the
// process's allocator, to `tx`. Takes ownership of `tx`.
sending :: proc(tx: support.Sender(Reply_Result($T))) -> support.Task(Reply_Result(T)) {
	return support.task_make(tx, proc(tx: ^support.Sender(Reply_Result(T)), result: Reply_Result(T)) {
		sent := Reply_Result(T) {
			value = result.value,
			err   = mln_style.error_clone(result.err, support.process_allocator()),
		}
		assert(support.sender_send(tx^, sent))
	}, proc(tx: ^support.Sender(Reply_Result(T))) {
		support.sender_destroy(tx)
	})
}

// What such a callback sent, its error in temp memory. A reply that was
// destroyed without running fails with an error of its own.
receive :: proc(rx: support.Receiver(Reply_Result($T))) -> (value: T, err: mln_style.Error) {
	result, ok := support.receiver_recv(rx)
	if !ok {
		return {}, mln_style.error_failed("the reply dropped without running")
	}
	if result.err != nil {
		defer mln_style.error_destroy(&result.err, support.process_allocator())
		return {}, mln_style.error_clone(result.err, context.temp_allocator)
	}
	return result.value, nil
}

// Sends a command with `send`, which gets `data`, and waits for its result.
// `err`, in temp memory, is what either fails with.
wait :: proc(
	send: proc(reply: Reply($T), data: ^$D) -> mln_style.Error,
	data: ^D,
) -> (
	value: T,
	err: mln_style.Error,
) {
	tx, rx := support.channel_make(Reply_Result(T))
	defer support.receiver_destroy(&rx)
	send(reply_callback(sending(tx)), data) or_return
	return receive(rx)
}

// Expects success.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) -> bool {
	return testing.expectf(t, err == nil, "failed: %s", err.message if err != nil else "", loc = loc)
}

Shared_Flag :: struct {
	using arc: support.Arc,
	set:       bool, // atomic
	raised:    sync.One_Shot_Event, // Signaled once `set` is.
}

flag_raise :: proc(flag: ^Shared_Flag) {
	sync.atomic_store_explicit(&flag.set, true, .Seq_Cst)
	sync.one_shot_event_signal(&flag.raised)
}

// Raises `flag` as this thread ends. Takes ownership of `flag`, a strong
// reference.
set_as_the_thread_ends :: proc(flag: ^Shared_Flag) {
	support.thread_destructor_register({
		run = proc(data: rawptr) {
			flag := (^Shared_Flag)(data)
			flag_raise(flag)
			support.arc_release(flag)
		},
		data = flag,
	})
}

@(test)
runtime__tests__releasing_a_runtime_joins_its_worker_pool_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The runtime's thread frees its memory after the release completed.
	context.allocator = support.process_allocator()

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)
	ended := support.arc_create(Shared_Flag{})
	defer support.arc_release(ended)
	started, worker_started := support.channel_make(struct {})
	defer support.receiver_destroy(&worker_started)
	Work :: struct {
		flag:    ^Shared_Flag, // Strong.
		started: support.Sender(struct {}),
	}
	mln_engine.pool_spawn(
		&runtime_.shared.renderer_factory.pool,
		support.job_make(Work{support.arc_clone(ended), started}, proc(work: ^Work) {
				set_as_the_thread_ends(work.flag)
				work.flag = nil
				assert(support.sender_send(work.started))
			}, proc(work: ^Work) {
				support.arc_release(work.flag)
				support.sender_destroy(&work.started)
			}),
	)
	_, ok := support.receiver_recv(worker_started)
	testing.expect(t, ok)
	_, release_err := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
			return runtime_release(env, reply)
		}, &runtime_)
	expect_ok(t, release_err)
	testing.expect(
		t,
		sync.atomic_load_explicit(&ended.set, .Seq_Cst),
		"the runtime's worker pool thread still ran after release completed",
	)
}

@(test)
runtime__tests__releasing_core_sessions_runs_on_the_runtimes_thread_and_clears_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The runtime's thread frees its memory after the release completed.
	context.allocator = support.process_allocator()

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)
	created_tx, created_rx := support.channel_make(Reply_Result(Applied))
	defer support.receiver_destroy(&created_rx)
	map_, map_err := runtime_create_map(&runtime_, MAP_OPTIONS_DEFAULT, reply_callback(sending(created_tx)))
	if !expect_ok(t, map_err) do return
	defer map_destroy(&map_)
	_, created_err := receive(created_rx)
	expect_ok(t, created_err)
	runtime_thread := runtime_.shared.thread

	for detach_first in ([]bool{false, true}) {
		_, attach_err := wait(proc(reply: Reply(struct {}), env: ^Map) -> mln_style.Error {
				target := mln_engine.Map_Target_Offscreen {
					size = {width = 16, height = 16},
					device = nil,
				}
				return map_attach_target(env, target, {}, reply)
			}, &map_)
		// The machine has no GPU; any other error fails the test.
		if !testkit.require_device(t, attach_err == nil || attach_err.kind != .Unsupported) do return
		expect_ok(t, attach_err)

		tx, rx := support.channel_make(int)
		defer support.receiver_destroy(&rx)
		barrier_err := map_render_barrier(
			&map_,
			reply_callback(support.task_make(tx, proc(tx: ^support.Sender(int), _: Reply_Result(struct {})) {
						assert(support.sender_send(tx^, platform.thread_current_id()))
					}, proc(tx: ^support.Sender(int)) {
						support.sender_destroy(tx)
					})),
		)
		expect_ok(t, barrier_err)
		thread_, ok := support.receiver_recv(rx)
		testing.expect(t, ok)
		testing.expect(t, thread_ == runtime_thread, "core-worker target should run on the runtime thread")

		if detach_first {
			_, detach_err := wait(proc(reply: Reply(struct {}), env: ^Map) -> mln_style.Error {
					return map_detach_target(env, reply)
				}, &map_)
			expect_ok(t, detach_err)
		} else {
			_, abandon_err := map_abandon_target(&map_)
			expect_ok(t, abandon_err)
		}
		remaining, remaining_err := wait(proc(reply: Reply(int), env: ^Runtime) -> mln_style.Error {
				count := support.task_from_proc(proc(call: ^Runtime_Apply_Call(int)) {
					call.value = len(call.core.drivers)
				})
				return runtime_apply(env, reply, count, nil)
			}, &runtime_)
		expect_ok(t, remaining_err)
		testing.expectf(
			t,
			remaining == 0,
			"core session entry was not removed after teardown (detach_first=%v)",
			detach_first,
		)
	}

	_, map_release_err := wait(proc(reply: Reply(struct {}), env: ^Map) -> mln_style.Error {
			return map_release(env, reply)
		}, &map_)
	expect_ok(t, map_release_err)
	_, release_err := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
			return runtime_release(env, reply)
		}, &runtime_)
	expect_ok(t, release_err)
}

// An outbox sends what it holds in order, once, and its emptied buffer is the
// caller's.
@(test)
port__runtime__an_outbox_delivers_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	log: [dynamic]int
	log = make([dynamic]int)
	defer delete(log)
	Delivery :: struct {
		log:   ^[dynamic]int,
		value: int,
	}
	outbox := outbox_make()
	for value in 1 ..= 3 {
		outbox_push(&outbox, support.job_make(Delivery{&log, value}, proc(d: ^Delivery) {
				append(d.log, d.value)
			}))
	}
	testing.expect_value(t, len(log), 0)
	outbox_send(&outbox)
	testing.expect_value(t, len(log), 3)
	deliveries := outbox_deliver(outbox)
	defer delete(deliveries)
	testing.expect_value(t, len(deliveries), 0)
	testing.expect_value(t, len(log), 3)
	for value, i in log {
		testing.expect_value(t, value, i + 1)
	}
}

// A result that an outbox never sent cancels its command as the outbox drops,
// and one that it sent reaches its callback, its error a copy.
@(test)
port__runtime__an_unsent_result_cancels :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	tx, rx := support.channel_make(Reply_Result(u32))
	defer support.receiver_destroy(&rx)

	outbox := outbox_make()
	resolver := reply_into_resolver(reply_callback(sending(support.sender_clone(tx))), nil)
	outbox_resolve(&outbox, resolver, 7)
	outbox_destroy(&outbox)
	_, err := receive(rx)
	testing.expect(t, err != nil && err.kind == .Cancelled)

	outbox = outbox_make()
	resolver = reply_into_resolver(reply_callback(sending(tx)), nil)
	outbox_resolve(&outbox, resolver, 0, mln_style.error_busy("busy"))
	free_all(context.temp_allocator)
	outbox_send(&outbox)
	_, sent_err := receive(rx)
	testing.expect(t, sent_err != nil && sent_err.kind == .Busy && sent_err.message == "busy")
	outbox_destroy(&outbox)
}

// A registry without registrations: the runtime needs none to run commands.
empty_registry :: proc() -> ^mln_engine.Registry {
	return mln_engine.registry_builder_build(mln_engine.registry_builder_make())
}

// Sends an `apply` command that only answers, and waits for it.
settle :: proc(runtime_: ^Runtime) -> mln_style.Error {
	_, err := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
			nothing := support.task_from_proc(proc(_: ^Runtime_Apply_Call(struct {})) {})
			return runtime_apply(env, reply, nothing, nil)
		}, runtime_)
	return err
}

// A handler that counts its batches' events, and whose drop sets a flag.
Watched :: struct {
	events:  ^Shared_Count, // Strong.
	dropped: ^Shared_Flag, // Strong.
}

Shared_Count :: struct {
	using arc: support.Arc,
	count:     int, // atomic
}

watched_handler :: proc(events: ^Shared_Count, dropped: ^Shared_Flag) -> Event_Handler {
	watched := Watched{support.arc_clone(events), support.arc_clone(dropped)}
	return support.arc_closure_create(watched, proc(env: rawptr, events: []Runtime_Event) {
		sync.atomic_add_explicit(&(^Watched)(env).events.count, len(events), .Seq_Cst)
	}, proc(watched: ^Watched) {
		flag_raise(watched.dropped)
		support.arc_release(watched.events)
		support.arc_release(watched.dropped)
	})
}

// The destroy of the last handle runs what was sent, frees the host's handler
// on the runtime's thread, and returns once the thread ended. The test's own
// allocator checks that nothing of the runtime is left then.
@(test)
port__runtime__the_last_drop_waits_for_the_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := support.arc_create(Shared_Count{})
	defer support.arc_release(events)
	dropped := support.arc_create(Shared_Flag{})
	defer support.arc_release(dropped)

	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	other := runtime_clone(&runtime_)
	expect_ok(t, runtime_set_event_handler(&runtime_, watched_handler(events, dropped), reply_ignore(struct {})))
	runtime_destroy(&runtime_)
	expect_ok(t, settle(&other))
	testing.expect(t, !sync.atomic_load_explicit(&dropped.set, .Seq_Cst), "a handle still kept the runtime")
	runtime_destroy(&other)
	testing.expect(t, sync.atomic_load_explicit(&dropped.set, .Seq_Cst), "the drop didn't wait for the runtime")
	testing.expect(t, support.arc_strong_count(dropped) == 1)
	runtime_destroy(&other)
}

// A replaced or cleared handler drops once the command that took it is done
// with the runtime's state, before the command's reply.
@(test)
port__runtime__a_replaced_handler_drops_before_the_reply :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := support.arc_create(Shared_Count{})
	defer support.arc_release(events)
	dropped := support.arc_create(Shared_Flag{})
	defer support.arc_release(dropped)

	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)
	expect_ok(t, runtime_set_event_handler(&runtime_, watched_handler(events, dropped), reply_ignore(struct {})))
	_, cleared := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
			return runtime_clear_event_handler(env, reply)
		}, &runtime_)
	expect_ok(t, cleared)
	testing.expect(t, sync.atomic_load_explicit(&dropped.set, .Seq_Cst))
}

// A released or disposed runtime refuses every call, and drops its reply
// without running it.
@(test)
port__runtime__a_released_runtime_refuses_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The runtime's thread frees its memory after the release completed.
	context.allocator = support.process_allocator()

	for dispose in ([]bool{false, true}) {
		options: mln_engine.Context_Options
		runtime_, err := runtime_with_registry(&options, empty_registry())
		if !expect_ok(t, err) do return
		defer runtime_destroy(&runtime_)
		if dispose {
			expect_ok(t, runtime_dispose(&runtime_))
		} else {
			_, released_err := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
					return runtime_release(env, reply)
				}, &runtime_)
			expect_ok(t, released_err)
		}

		tx, rx := support.channel_make(Reply_Result(struct {}))
		defer support.receiver_destroy(&rx)
		refused := runtime_clear_resource_provider(&runtime_, reply_callback(sending(support.sender_clone(tx))))
		testing.expect(t, refused != nil && refused.message == "the runtime was released")
		refused = runtime_release(&runtime_, reply_callback(sending(tx)))
		testing.expect(t, refused != nil && refused.kind == .Invalid_State)
		refused = runtime_dispose(&runtime_)
		testing.expect(t, refused != nil && refused.kind == .Invalid_State)
		_, ran, disconnected := support.receiver_try_recv(rx)
		testing.expect(t, !ran && disconnected, "a refused reply must drop without running")
	}
}

// `runtime_shared_remove_map`: the removal of a disposed runtime's last map runs
// on its thread before the shutdown that it triggers, and one that comes after
// the runtime let go of its state runs `stopped`.
@(test)
port__runtime__the_last_maps_removal_shuts_a_disposed_runtime_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The runtime's thread frees its memory after its last map's removal.
	context.allocator = support.process_allocator()

	Sent :: enum {
		Removed,
		Stopped,
	}
	Sender :: support.Sender(Sent)
	remove_a_map :: proc(runtime_: ^Runtime, tx: Sender) {
		runtime_shared_remove_map(runtime_.shared, tx, support.task_from_proc(proc(removal: Remove_Map_Task(Sender)) {
			tx := removal.payload
			support.sender_send(tx, Sent.Removed)
			support.sender_destroy(&tx)
		}), support.task_from_proc(proc(tx: Sender) {
			tx := tx
			support.sender_send(tx, Sent.Stopped)
			support.sender_destroy(&tx)
		}), proc(tx: ^Sender) {support.sender_destroy(tx)})
	}

	events := support.arc_create(Shared_Count{})
	defer support.arc_release(events)
	dropped := support.arc_create(Shared_Flag{})
	defer support.arc_release(dropped)
	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)
	expect_ok(t, runtime_set_event_handler(&runtime_, watched_handler(events, dropped), reply_ignore(struct {})))
	if sync.guard(&runtime_.shared.lifecycle_mutex) {
		runtime_.shared.lifecycle.live_maps = 2
	}
	refused := runtime_release(&runtime_, reply_ignore(struct {}))
	testing.expect(t, refused != nil && refused.message == "release the runtime's maps first")
	expect_ok(t, runtime_dispose(&runtime_))

	tx, rx := support.channel_make(Sent)
	defer support.receiver_destroy(&rx)
	remove_a_map(&runtime_, support.sender_clone(tx))
	sent, ok := support.receiver_recv(rx)
	testing.expect(t, ok && sent == .Removed)
	testing.expect(t, !sync.atomic_load_explicit(&dropped.set, .Seq_Cst), "a map is left")
	remove_a_map(&runtime_, support.sender_clone(tx))
	sent, ok = support.receiver_recv(rx)
	testing.expect(t, ok && sent == .Removed)
	if sync.guard(&runtime_.shared.lifecycle_mutex) {
		testing.expect(t, runtime_.shared.lifecycle.shut_down)
		runtime_.shared.lifecycle.live_maps = 1
	}
	// Whether the queue closed or still runs its last turn, the state is gone.
	remove_a_map(&runtime_, tx)
	sent, ok = support.receiver_recv(rx)
	testing.expect(t, ok && sent == .Stopped)
	testing.expect(t, sync.atomic_load_explicit(&dropped.set, .Seq_Cst))
}

// A failure in a task of the runtime's work destroys its state and fails the
// commands sent after with the failure.
@(test)
port__runtime__a_failure_stops_the_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := support.arc_create(Shared_Count{})
	defer support.arc_release(events)
	dropped := support.arc_create(Shared_Flag{})
	defer support.arc_release(dropped)
	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)
	expect_ok(t, runtime_set_event_handler(&runtime_, watched_handler(events, dropped), reply_ignore(struct {})))
	expect_ok(t, settle(&runtime_))

	pool := &runtime_.shared.renderer_factory.pool
	handler := pool.workers.shared.panic_handler
	handler.closure.call(handler.closure.env, "boom")
	// What waited is cancelled, and what comes after fails.
	failed: mln_style.Error
	for failed == nil || failed.kind == .Cancelled {
		failed = settle(&runtime_)
	}
	testing.expect(
		t,
		failed.kind == .Failed && failed.message == "the runtime stopped after a panic in the library: boom",
	)
	// Commands fail from just before the state drops, on its own thread: the
	// runtime still has a handle, so only the failure can drop the handler.
	sync.one_shot_event_wait(&dropped.raised)
}

// A burst counts the tasks queued when its first one starts, and each task of it
// once: a task sent during a burst is in the next one.
@(test)
port__runtime__tasks_queued_together_run_in_one_burst :: proc(t: ^testing.T) {
	testkit.begin(t)
	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)

	Burst :: struct {
		left:    int,
		holding: bool,
	}
	tx, rx := support.channel_make(Burst)
	defer support.receiver_destroy(&rx)
	started, hold := support.channel_make(struct {})
	defer support.receiver_destroy(&hold)
	waiting, go := support.channel_make(struct {})
	// The first task holds the thread, so the three after it wait together.
	Hold :: struct {
		started: support.Sender(struct {}),
		go:      support.Receiver(struct {}),
	}
	runtime_shared_post(runtime_.shared, support.task_make(Hold{started, go}, proc(hold: ^Hold, _: Run_Task) {
			support.sender_send(hold.started)
			support.receiver_recv(hold.go)
		}, proc(hold: ^Hold) {
			support.sender_destroy(&hold.started)
			support.receiver_destroy(&hold.go)
		}))
	_, _ = support.receiver_recv(hold)
	for _ in 0 ..< 3 {
		runtime_shared_post(
			runtime_.shared,
			support.task_make(support.sender_clone(tx), proc(tx: ^support.Sender(Burst), task: Run_Task) {
					support.sender_send(tx^, Burst{task.core.burst_left, task.core.holding})
				}, proc(tx: ^support.Sender(Burst)) {support.sender_destroy(tx)}),
		)
	}
	support.sender_send(waiting)
	support.sender_destroy(&waiting)
	support.sender_destroy(&tx)
	for left := 3; left > 0; left -= 1 {
		burst, ok := support.receiver_recv(rx)
		testing.expect(t, ok)
		testing.expect_value(t, burst, Burst{left, true})
	}
	expect_ok(t, settle(&runtime_))
}

// A task posted apart neither counts in the burst that it runs in nor ends it,
// and the end of a burst lets its maps go.
@(test)
port__runtime__a_task_posted_apart_is_in_no_burst :: proc(t: ^testing.T) {
	testkit.begin(t)
	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)

	Burst :: struct {
		left:    int,
		holding: bool,
	}
	tx, rx := support.channel_make(Burst)
	defer support.receiver_destroy(&rx)
	reading :: proc(tx: support.Sender(Burst)) -> support.Task(Run_Task) {
		return support.task_make(tx, proc(tx: ^support.Sender(Burst), task: Run_Task) {
			support.sender_send(tx^, Burst{task.core.burst_left, task.core.holding})
		}, proc(tx: ^support.Sender(Burst)) {support.sender_destroy(tx)})
	}
	started, holding := support.channel_make(struct {})
	defer support.receiver_destroy(&holding)
	waiting, go := support.channel_make(struct {})
	Hold :: struct {
		started: support.Sender(struct {}),
		go:      support.Receiver(struct {}),
	}
	// Holds the thread outside a burst, so what follows waits together.
	hold := support.task_make(Hold{started, go}, proc(hold: ^Hold, _: Run_Task) {
		support.sender_send(hold.started)
		support.receiver_recv(hold.go)
	}, proc(hold: ^Hold) {
		support.sender_destroy(&hold.started)
		support.receiver_destroy(&hold.go)
	})
	mln_engine.post_effect_finish(runtime_shared_post_apart(runtime_.shared, hold))
	_, _ = support.receiver_recv(holding)
	runtime_shared_post(runtime_.shared, reading(support.sender_clone(tx)))
	mln_engine.post_effect_finish(runtime_shared_post_apart(runtime_.shared, reading(support.sender_clone(tx))))
	mln_engine.post_effect_finish(runtime_shared_post_if_running(runtime_.shared, reading(support.sender_clone(tx))))
	post(&runtime_.shared.queue, reading(tx))
	support.sender_send(waiting)
	support.sender_destroy(&waiting)
	for expected in ([]Burst{{2, true}, {1, true}, {1, true}, {0, false}}) {
		burst, ok := support.receiver_recv(rx)
		testing.expect(t, ok)
		testing.expect_value(t, burst, expected)
	}
}

// A runtime that was disposed, whose memory comes from the process's allocator,
// as its thread frees it after this returned: what a refused call leaks is then
// the test's own.
disposed_runtime :: proc() -> (runtime_: Runtime, err: mln_style.Error) {
	context.allocator = support.process_allocator()
	options: mln_engine.Context_Options
	runtime_ = runtime_with_registry(&options, empty_registry()) or_return
	return runtime_, runtime_dispose(&runtime_)
}

// Once a runtime shuts down, `runtime_shared_post_if_running` posts nothing: the
// task drops as its effect finishes, on this thread and unrun.
@(test)
port__runtime__a_stopping_runtime_takes_no_more_tasks :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_, err := disposed_runtime()
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)

	Watch :: struct {
		ran, dropped: ^bool,
	}
	ran, dropped: bool
	effect := runtime_shared_post_if_running(
		runtime_.shared,
		support.task_make(
			Watch{&ran, &dropped},
			proc(watch: ^Watch, _: Run_Task) {watch.ran^ = true},
			proc(watch: ^Watch) {watch.dropped^ = true},
		),
	)
	testing.expect(t, !dropped, "the drop runs host code, so it waits for the unlock")
	mln_engine.post_effect_finish(effect)
	testing.expect(t, dropped && !ran)
}

// A map that a runtime refuses isn't counted among its live ones, and frees its
// options and its reply.
@(test)
port__runtime__a_refused_map_leaves_nothing_behind :: proc(t: ^testing.T) {
	testkit.begin(t)
	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)

	tx, rx := support.channel_make(Reply_Result(Applied))
	defer support.receiver_destroy(&rx)
	refuse :: proc(
		runtime_: ^Runtime,
		tx: support.Sender(Reply_Result(Applied)),
		width: u32,
		scale_factor: f64,
	) -> mln_style.Error {
		options := MAP_OPTIONS_DEFAULT
		options.map_.size.width = width
		options.map_.scale_factor = scale_factor
		options.map_.text_language = strings.clone("sr")
		_, err := runtime_create_map(runtime_, options, reply_callback(sending(tx)))
		return err
	}
	refused := refuse(&runtime_, support.sender_clone(tx), 0, 0)
	testing.expect(t, refused != nil && refused.kind == .Invalid_Argument)
	testing.expect(t, refused != nil && refused.message == "the map's size must not be empty")
	refused = refuse(&runtime_, support.sender_clone(tx), 64, 0)
	testing.expect(t, refused != nil && refused.kind == .Invalid_Argument)
	testing.expect(t, refused != nil && refused.message == "scale factor 0 isn't finite and positive")
	if sync.guard(&runtime_.shared.lifecycle_mutex) {
		testing.expect_value(t, runtime_.shared.lifecycle.live_maps, 0)
	}
	disposed, disposed_err := disposed_runtime()
	if !expect_ok(t, disposed_err) do return
	defer runtime_destroy(&disposed)
	refused = refuse(&disposed, tx, 64, 1)
	testing.expect(t, refused != nil && refused.message == "the runtime was released")
	if sync.guard(&disposed.shared.lifecycle_mutex) {
		testing.expect_value(t, disposed.shared.lifecycle.live_maps, 0)
	}
	_, ran, disconnected := support.receiver_try_recv(rx)
	testing.expect(t, !ran && disconnected, "a refused reply must drop without running")
}

// A runtime owns the provider and the transform that it is given: it drops a
// provider as it is replaced or cleared, a transform, which its network thread
// lets go of too, by the time that it is gone, and both at once when it refuses
// them.
@(test)
port__runtime__providers_and_transforms_drop_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)

	drops := support.arc_create(Shared_Count{})
	defer support.arc_release(drops)
	transform_drops := support.arc_create(Shared_Count{})
	defer support.arc_release(transform_drops)
	destroy :: proc(drops: ^^Shared_Count) {
		sync.atomic_add_explicit(&drops^.count, 1, .Seq_Cst)
		support.arc_release(drops^)
	}
	provide :: proc(runtime_: ^Runtime, drops: ^Shared_Count) -> mln_style.Error {
		provider := mln_engine.resource_provider_from_closure(
			support.closure_create(
				support.arc_clone(drops),
				proc(env: rawptr, request: mln_engine.Resource_Request) {},
				destroy,
			),
		)
		return runtime_set_resource_provider(runtime_, provider, reply_ignore(struct {}))
	}
	transform :: proc(runtime_: ^Runtime, drops: ^Shared_Count) -> mln_style.Error {
		return runtime_set_resource_transform(
			runtime_,
			support.closure_create(
				support.arc_clone(drops),
				proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback) {},
				destroy,
			),
			reply_ignore(struct {}),
		)
	}
	destroyed_count :: proc(drops: ^Shared_Count) -> int {
		return sync.atomic_load_explicit(&drops.count, .Seq_Cst)
	}

	expect_ok(t, provide(&runtime_, drops))
	expect_ok(t, transform(&runtime_, transform_drops))
	expect_ok(t, settle(&runtime_))
	testing.expect_value(t, destroyed_count(drops), 0)
	expect_ok(t, provide(&runtime_, drops))
	expect_ok(t, settle(&runtime_))
	testing.expect_value(t, destroyed_count(drops), 1)
	expect_ok(t, runtime_clear_resource_provider(&runtime_, reply_ignore(struct {})))
	expect_ok(t, settle(&runtime_))
	testing.expect_value(t, destroyed_count(drops), 2)
	expect_ok(t, runtime_clear_resource_transform(&runtime_, reply_ignore(struct {})))
	expect_ok(t, settle(&runtime_))
	// Waits for the runtime's threads.
	runtime_destroy(&runtime_)
	testing.expect_value(t, destroyed_count(transform_drops), 1)
	disposed, disposed_err := disposed_runtime()
	if !expect_ok(t, disposed_err) do return
	defer runtime_destroy(&disposed)
	testing.expect(t, provide(&disposed, drops) != nil)
	testing.expect(t, transform(&disposed, transform_drops) != nil)
	testing.expect_value(t, destroyed_count(drops), 3)
	testing.expect_value(t, destroyed_count(transform_drops), 2)
}

// The cache commands answer from the cache that the build has, and fail in a
// build without one, as its offline regions do.
@(test)
port__runtime__cache_commands_answer_as_the_build_can :: proc(t: ^testing.T) {
	testkit.begin(t)
	options: mln_engine.Context_Options
	runtime_, err := runtime_with_registry(&options, empty_registry())
	if !expect_ok(t, err) do return
	defer runtime_destroy(&runtime_)
	answers :: proc(t: ^testing.T, err: mln_style.Error, supported: bool, loc := #caller_location) {
		if supported {
			expect_ok(t, err, loc)
			return
		}
		testing.expect(t, err != nil && err.kind == .Unsupported, loc = loc)
		testing.expect(
			t,
			err != nil &&
			err.message == "mln-rs was built without its `sqlite-cache` feature, so it has no cache database",
			loc = loc,
		)
	}
	for operation in mln_engine.Cache_Database_Operation {
		Call :: struct {
			runtime:   ^Runtime,
			operation: mln_engine.Cache_Database_Operation,
		}
		call := Call{&runtime_, operation}
		_, ran := wait(proc(reply: Reply(struct {}), call: ^Call) -> mln_style.Error {
				return runtime_run_cache_database_operation(call.runtime, call.operation, reply)
			}, &call)
		answers(t, ran, HAS_CACHE_DATABASE || HAS_MEMORY_CACHE)
	}
	_, sized := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
			return runtime_set_maximum_ambient_cache_size(env, 0, reply)
		}, &runtime_)
	answers(t, sized, HAS_CACHE_DATABASE || HAS_MEMORY_CACHE)
	offline := runtime_offline(&runtime_)
	answers(t, offline_delete_region(&offline, 1, reply_ignore(struct {})), HAS_CACHE_DATABASE)
	metadata := make(mln_engine.Offline_Region_Metadata)
	append(&metadata, 1)
	updated := offline_update_region(&offline, 1, {metadata = metadata}, reply_ignore(mln_engine.Offline_Region))
	answers(t, updated, HAS_CACHE_DATABASE)
}

// Runs `send` and expects that its command succeeds, for one whose result owns
// nothing.
expect_done :: proc(
	t: ^testing.T,
	env: ^$E,
	$T: typeid,
	send: proc(env: ^E, reply: Reply(T)) -> mln_style.Error,
	loc := #caller_location,
) -> bool {
	tx, rx := support.channel_make(Reply_Result(T))
	defer support.receiver_destroy(&rx)
	expect_ok(t, send(env, reply_callback(sending(tx))), loc) or_return
	_, err := receive(rx)
	return expect_ok(t, err, loc)
}

// A runtime that ends while the host still views a frame of a core worker's
// session returns at once, and its thread keeps the frame's target until the
// last view goes, which ends it.
@(test)
port__runtime__an_open_frame_view_outlives_the_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The runtime's thread frees its memory after the runtime is gone.
	context.allocator = support.process_allocator()

	for release in ([]bool{false, true}) {
		options: mln_engine.Context_Options
		runtime_, err := runtime_make(&options)
		if !expect_ok(t, err) do return
		defer runtime_destroy(&runtime_)
		map_, map_err := runtime_create_map(&runtime_, MAP_OPTIONS_DEFAULT, reply_ignore(Applied))
		if !expect_ok(t, map_err) do return
		defer map_destroy(&map_)
		tx, rx := support.channel_make(Reply_Result(struct {}))
		defer support.receiver_destroy(&rx)
		target := mln_engine.Map_Target_Exported {
			size = {width = 16, height = 16},
			ring = {depth = 2, kinds = {.Io_Surface, .Dma_Buf, .Opaque_Fd}},
		}
		attach_err := map_attach_target(&map_, target, {}, reply_callback(sending(tx)))
		if attach_err == nil {
			_, attach_err = receive(rx)
		}
		// The machine has no GPU that exports a ring; any other error fails the test.
		if !testkit.require_device(t, attach_err == nil || attach_err.kind != .Unsupported) do return
		if !expect_ok(t, attach_err) do return
		styled := expect_done(t, &map_, Applied, proc(map_: ^Map, reply: Reply(Applied)) -> mln_style.Error {
			return map_set_style_json(
				map_,
				`{"version":8,"sources":{},"layers":[{"id":"b","type":"background","paint":{"background-color":"red"}}]}`,
				reply,
			)
		})
		if !styled do return
		if !expect_ok(t, map_demand_frame(&map_, {mode = .Force, token = 1})) do return
		if !expect_done(t, &map_, struct {}, map_render_barrier) do return
		frame, some, frame_err := map_acquire_frame(&map_)
		if !expect_ok(t, frame_err) || !testing.expect(t, some) do return
		defer acquired_frame_destroy(&frame)
		view, view_err := acquired_frame_view(&frame)
		if !expect_ok(t, view_err) do return
		defer frame_view_destroy(&view)

		// What says that the runtime's thread ended.
		ending, ended := support.channel_make(struct {})
		defer support.receiver_destroy(&ended)
		Ending :: struct {
			using arc: support.Arc,
			tx:        support.Sender(struct {}), // Owned.
		}
		runtime_shared_post(
			runtime_.shared,
			support.task_make(ending, proc(ending: ^support.Sender(struct {}), _: Run_Task) {
					support.thread_destructor_register({
						run = proc(data: rawptr) {
							ending := (^Ending)(data)
							support.sender_send(ending.tx)
							support.arc_release(ending)
						},
						data = support.arc_create(Ending{tx = ending^}, proc(self: ^Ending) {
								support.sender_destroy(&self.tx)
							}, support.process_allocator()),
					})
					ending^ = {}
				}, proc(ending: ^support.Sender(struct {})) {support.sender_destroy(ending)}),
		)

		if !expect_done(t, &map_, struct {}, map_dispose) do return
		map_destroy(&map_)
		if release {
			expect_done(t, &runtime_, struct {}, runtime_release)
		}
		runtime_destroy(&runtime_)
		_, late_err := acquired_frame_view(&frame)
		testing.expect(t, late_err != nil && late_err.kind == .Target_Lost)
		_, over, _ := support.receiver_try_recv(ended)
		testing.expect(t, !over, "the runtime's thread let go of a target that a view holds")
		frame_view_destroy(&view)
		_, over = support.receiver_recv(ended)
		testing.expect(t, over, "the thread ends with the last view")
	}
}

when HAS_CACHE_DATABASE {
	// The commands of the offline regions run on the database's thread and
	// reply on the runtime's, and an observed region's events reach the
	// runtime's handler.
	@(test)
	port__runtime__offline_commands_reach_the_database :: proc(t: ^testing.T) {
		testkit.begin(t)
		events := support.arc_create(Shared_Count{})
		defer support.arc_release(events)
		dropped := support.arc_create(Shared_Flag{})
		defer support.arc_release(dropped)
		options: mln_engine.Context_Options
		runtime_, err := runtime_with_registry(&options, empty_registry())
		if !expect_ok(t, err) do return
		defer runtime_destroy(&runtime_)
		expect_ok(t, runtime_set_event_handler(&runtime_, watched_handler(events, dropped), reply_ignore(struct {})))

		_, created_err := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
				return runtime_set_maximum_ambient_cache_size(env, 1 << 20, reply)
			}, &runtime_)
		expect_ok(t, created_err)
		_, clear_err := wait(proc(reply: Reply(struct {}), env: ^Runtime) -> mln_style.Error {
				return runtime_run_cache_database_operation(env, .Clear, reply)
			}, &runtime_)
		expect_ok(t, clear_err)

		region, region_err := wait(proc(reply: Reply(mln_engine.Offline_Region), env: ^Runtime) -> mln_style.Error {
				offline := runtime_offline(env)
				definition, err := mln_engine.offline_tile_pyramid_region_definition_make(
					"unknown://style.json",
					{},
					0,
					1,
					1,
					false,
				)
				assert(err == nil)
				metadata := make(mln_engine.Offline_Region_Metadata)
				append(&metadata, 1, 2, 3)
				return offline_create_region(&offline, definition, metadata, reply)
			}, &runtime_)
		expect_ok(t, region_err)
		defer mln_engine.offline_region_destroy(&region)
		testing.expect(t, slice.equal(region.metadata[:], []u8{1, 2, 3}))

		Update :: struct {
			runtime:   ^Runtime,
			region_id: i64,
			events:    Event_Mask,
		}
		update :: proc(update: Update) -> (region: mln_engine.Offline_Region, err: mln_style.Error) {
			update := update
			return wait(proc(reply: Reply(mln_engine.Offline_Region), update: ^Update) -> mln_style.Error {
					offline := runtime_offline(update.runtime)
					metadata := make(mln_engine.Offline_Region_Metadata)
					append(&metadata, 4)
					return offline_update_region(&offline, update.region_id, {metadata, .Active, update.events}, reply)
				}, &update)
		}
		updated, update_err := update({&runtime_, region.id, EVENT_MASK_ALL_RUNTIME_EVENTS})
		expect_ok(t, update_err)
		defer mln_engine.offline_region_destroy(&updated)
		testing.expect(t, slice.equal(updated.metadata[:], []u8{4}))
		_, refused := update({&runtime_, region.id, EVENT_MASK_ALL})
		testing.expect(t, refused != nil && refused.message == "an offline region reports only runtime events")
		_, missing := update({&runtime_, region.id + 1, {}})
		testing.expect(t, missing != nil && missing.kind == .Not_Found)

		regions, regions_err := wait(
			proc(reply: Reply([dynamic]mln_engine.Offline_Region), env: ^Runtime) -> mln_style.Error {
				offline := runtime_offline(env)
				return offline_regions(&offline, reply)
			},
			&runtime_,
		)
		expect_ok(t, regions_err)
		testing.expect_value(t, len(regions), 1)
		support.destroy_list(&regions, mln_engine.offline_region_destroy)

		// A result that nobody takes is dropped, from the runtime's allocator.
		offline := runtime_offline(&runtime_)
		expect_ok(t, offline_regions(&offline, reply_ignore([dynamic]mln_engine.Offline_Region)))
		expect_ok(t, offline_region(&offline, region.id, reply_ignore(Maybe(mln_engine.Offline_Region))))
		merge_err := offline_merge_regions(&offline, "", reply_ignore([dynamic]mln_engine.Offline_Region))
		testing.expect(t, merge_err != nil && merge_err.kind == .Invalid_Argument)
		expect_ok(t, offline_region_status(&offline, region.id, reply_ignore(mln_engine.Offline_Region_Status)))
		expect_ok(t, offline_region_expiry(&offline, region.id, reply_ignore(mln_engine.Offline_Region_Expiry)))
		expect_ok(t, offline_invalidate_region(&offline, region.id, reply_ignore(struct {})))

		// The download reported its status as it started, which reached the
		// runtime's thread before the update's reply.
		testing.expect(t, sync.atomic_load_explicit(&events.count, .Seq_Cst) > 0)

		// The commands above, whose replies went nowhere, ran before this one.
		_, deleted := wait(proc(reply: Reply(struct {}), update: ^Update) -> mln_style.Error {
				offline := runtime_offline(update.runtime)
				return offline_delete_region(&offline, update.region_id, reply)
			}, &Update{&runtime_, region.id, {}})
		expect_ok(t, deleted)
	}
}
