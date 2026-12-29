#+test
#+private file
package mln_ffi_runtime

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// The text of the error with which the Metal backend's device fails on a
// machine that has none (crates/backends/metal/src/device.rs).
NO_METAL_DEVICE :: "No Metal device"

// Whether the machine has a Metal device, which a session that is serviced
// builds its renderer on: only a machine without one skips a test. A device
// that fails otherwise fails the test in the attach.
has_metal_device :: proc() -> bool {
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// What a reply of these tests sends: a command's result, with only the kind of
// its error, which is all that they read of it.
Sent :: struct {
	err: Maybe(mln_style.Error_Kind),
}

// A reply that sends a result, which owns nothing, to `tx`. Takes ownership of
// `tx`.
sending :: proc($T: typeid, tx: support.Sender(Sent)) -> Reply(T) {
	return reply_callback(support.task_make(tx, proc(tx: ^support.Sender(Sent), result: Reply_Result(T)) {
			sent := Sent{}
			if result.err != nil {
				sent.err = result.err.kind
			}
			assert(support.sender_send(tx^, sent))
		}, proc(tx: ^support.Sender(Sent)) {
			support.sender_destroy(tx)
		}))
}

// Whether the command that reports to the receiver succeeded.
succeeded :: proc(t: ^testing.T, rx: support.Receiver(Sent), loc := #caller_location) -> bool {
	sent, ok := support.receiver_recv(rx)
	return testing.expect(t, ok && sent.err == nil, "the command failed", loc = loc)
}

// It services no session, so it needs no GPU.
@(test)
render__session__tests__an_untaken_driver_does_not_keep_its_session_alive_through_queued_demands :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The runtime's thread frees the runtime's memory after its last handle
	// went.
	context.allocator = support.process_allocator()
	runtime_options := mln_engine.Context_Options{}
	runtime_, runtime_err := runtime_make(&runtime_options)
	if !testing.expect(t, runtime_err == nil) do return
	defer runtime_destroy(&runtime_)
	for abandon in ([2]bool{false, true}) {
		map_, map_err := runtime_create_map(&runtime_, MAP_OPTIONS_DEFAULT, reply_ignore(Applied))
		if !testing.expect(t, map_err == nil) do return
		defer map_destroy(&map_)
		target := mln_engine.Map_Target_Offscreen {
			size   = {16, 16},
			device = nil,
		}
		options := Attach_Options {
			driver = .Caller_Thread,
		}
		if !testing.expect(t, map_attach_target(&map_, target, options, reply_ignore(struct {})) == nil) do return
		attached := map_shared_target(map_.handle.shared)
		if !testing.expect(t, attached != nil) do return
		session := support.arc_downgrade(attached)
		defer support.weak_release(&session)
		support.arc_release(attached)
		if !testing.expect(t, map_demand_frame(&map_, mln_engine.Frame_Demand{}) == nil) do return
		if abandon {
			_, abandon_err := map_abandon_target(&map_)
			if !testing.expect(t, abandon_err == nil) do return
		} else {
			if !testing.expect(t, map_detach_target(&map_, reply_ignore(struct {})) == nil) do return
		}
		tx, rx := support.channel_make(Sent)
		defer support.receiver_destroy(&rx)
		if !testing.expect(t, map_release(&map_, sending(struct {}, tx)) == nil) do return
		if !succeeded(t, rx) do return
		map_destroy(&map_)
		upgraded := support.weak_upgrade(session)
		testing.expectf(t, upgraded == nil, "abandon=%v", abandon)
		support.arc_release(upgraded)
	}
}

// The captures of the callback that holds the barrier up.
Gate :: struct {
	gate: support.Receiver(struct {}), // Owned.
}

// The captures of the callback that counts the map's holders.
Holders :: struct {
	held:   support.Sender(int), // Owned.
	shared: ^Map_Shared, // Strong.
}

@(test)
render__session__tests__a_detached_target_has_let_go_of_its_map_when_the_detach_completes :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	// The runtime's thread frees the runtime's memory after its last handle
	// went.
	context.allocator = support.process_allocator()
	runtime_options := mln_engine.Context_Options{}
	runtime_, runtime_err := runtime_make(&runtime_options)
	if !testing.expect(t, runtime_err == nil) do return
	defer runtime_destroy(&runtime_)
	options := MAP_OPTIONS_DEFAULT
	options.map_.size = {64, 64}
	tx, rx := support.channel_make(Sent)
	defer support.receiver_destroy(&rx)
	map_, map_err := runtime_create_map(&runtime_, options, sending(Applied, tx))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	if !succeeded(t, rx) do return
	unattached := support.arc_strong_count(map_.handle.shared)
	target := mln_engine.Map_Target_Offscreen {
		size   = {64, 64},
		device = nil,
	}
	attach_tx, attach_rx := support.channel_make(Sent)
	defer support.receiver_destroy(&attach_rx)
	attach_err := map_attach_target(&map_, target, Attach_Options{}, sending(struct {}, attach_tx))
	if !testing.expect(t, attach_err == nil) do return
	if !succeeded(t, attach_rx) do return

	open, gate := support.channel_make(struct {})
	defer support.sender_destroy(&open)
	barrier_reply := reply_callback(support.task_make(Gate{gate}, proc(captured: ^Gate, _: Reply_Result(struct {})) {
			_, ok := support.receiver_recv(captured.gate)
			assert(ok)
		}, proc(captured: ^Gate) {
			support.receiver_destroy(&captured.gate)
		}))
	if !testing.expect(t, map_render_barrier(&map_, barrier_reply) == nil) do return
	held, holders := support.channel_make(int)
	defer support.receiver_destroy(&holders)
	detach_reply := reply_callback(
		support.task_make(
			Holders{held, support.arc_clone(map_.handle.shared)},
			proc(captured: ^Holders, _: Reply_Result(struct {})) {
				assert(support.sender_send(captured.held, support.arc_strong_count(captured.shared) - 1))
			},
			proc(captured: ^Holders) {
				support.sender_destroy(&captured.held)
				support.arc_release(captured.shared)
			},
		),
	)
	if !testing.expect(t, map_detach_target(&map_, detach_reply) == nil) do return
	if !testing.expect(t, support.sender_send(open)) do return
	count, counted := support.receiver_recv(holders)
	testing.expect(t, counted)
	testing.expect_value(t, count, unattached)
}

// A session of no map or target, for the tests of what its state holds. Release
// it with `support.arc_release`.
bare_session :: proc(allocator := context.allocator) -> ^Session_Shared {
	return support.arc_create(
		Session_Shared {
			id = 1,
			queue = session_queue_make(allocator),
			state = Session_State {
				lifecycle = .Attached,
				results = make([dynamic]mln_engine.Frame_Result, allocator),
				detach_waiters = make([dynamic]Resolver(struct {}), allocator),
				release_waiters = make([dynamic]Resolver(struct {}), allocator),
				pending = mln_style.sorted_map_make(
					Work_Id,
					^Pending_Work,
					nil,
					proc(work: ^^Pending_Work) {pending_work_destroy(work^)},
					allocator = allocator,
				),
				ring = mln_engine.ring_state_make(0, allocator),
				allocator = allocator,
			},
			driver_armed = support.arc_create(Session_Shared_Driver_Armed{}, allocator),
			awaited_command = support.arc_create(
				Session_Shared_Awaited_Command{awaited_command = max(u64)},
				allocator,
			),
		},
		session_shared_destroy,
		allocator,
	)
}

// Puts a completion in each place where a session's state holds one: the
// attach, the pending work, the detaches and the releases, in that order.
// Returns where each reports; destroy the receivers.
fill_with_waiters :: proc(shared: ^Session_Shared) -> (reported: [4]support.Receiver(Sent)) {
	resolvers: [4]Resolver(struct {})
	for i in 0 ..< len(reported) {
		tx, rx := support.channel_make(Sent)
		reported[i] = rx
		resolvers[i] = reply_into_resolver(sending(struct {}, tx), nil)
	}
	shared.state.attach = resolvers[0]
	_ = session_state_register(&shared.state, resolvers[1])
	append(&shared.state.detach_waiters, resolvers[2])
	append(&shared.state.release_waiters, resolvers[3])
	return reported
}

// Expects that each of `reported` got its one result, with the error of the
// same index.
expect_reported :: proc(
	t: ^testing.T,
	reported: ^[4]support.Receiver(Sent),
	expected: [4]Maybe(mln_style.Error_Kind),
	loc := #caller_location,
) {
	wanted := expected
	for &rx, i in reported {
		sent, ok, _ := support.receiver_try_recv(rx)
		testing.expectf(t, ok && sent.err == wanted[i], "completion %d: %v %v", i, ok, sent, loc = loc)
		_, again, _ := support.receiver_try_recv(rx)
		testing.expectf(t, !again, "completion %d reported twice", i, loc = loc)
	}
}

// The destroy of a session's state cancels the commands of the resolvers that
// wait.
@(test)
port__render__session__a_dropped_session_cancels_what_waits :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	reported := fill_with_waiters(shared)
	defer for &rx in reported {
		support.receiver_destroy(&rx)
	}
	support.arc_release(shared)
	expect_reported(t, &reported, {.Cancelled, .Cancelled, .Cancelled, .Cancelled})
}

@(test)
port__render__session__settled_waiters_report_how_the_session_ended :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	reported := fill_with_waiters(shared)
	defer for &rx in reported {
		support.receiver_destroy(&rx)
	}
	waiters := session_state_take_waiters(&shared.state)
	waiters_settle(waiters, mln_style.error_busy("detached"), mln_style.error_target_lost("lost"))
	expect_reported(t, &reported, {.Target_Lost, .Target_Lost, .Busy, nil})
}

@(test)
port__render__session__work_is_taken_once_and_reports_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	tx, rx := support.channel_make(Sent)
	defer support.receiver_destroy(&rx)
	id := session_state_register(&shared.state, reply_into_resolver(sending(u32, tx), nil))
	resolver, ok := session_shared_take_work(shared, u32, id)
	if !testing.expect(t, ok) do return
	_, again := session_shared_take_work(shared, u32, id)
	testing.expect(t, !again)
	resolver_resolve(resolver, 3)
	_ = succeeded(t, rx)
}

// A demand is counted out by its guard, once, when it is destroyed.
@(test)
port__render__session__a_dropped_demand_is_counted_out_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	shared.state.pending_demands = 2
	demand := Prepared_Demand {
		origin = mln_engine.Demand_Origin_Paced{},
		guard  = Demand_Guard(support.arc_clone(shared)),
	}
	prepared_demand_destroy(&demand)
	prepared_demand_destroy(&demand)
	testing.expect_value(t, shared.state.pending_demands, 1)
	testing.expect_value(t, support.arc_strong_count(shared), 1)
}

// A worker of `shared`'s session with neither a map nor a renderer, which runs
// what the session's queue holds. Free it with `worker_destroy`.
bare_worker :: proc(shared: ^Session_Shared, allocator := context.allocator) -> Worker {
	return Worker {
		outbox = outbox_make(allocator),
		shared = support.arc_clone(shared),
		events = mln_engine.event_queue_make(
			mln_engine.Renderer_Event,
			proc(event: ^mln_engine.Renderer_Event) {mln_engine.renderer_event_destroy(event)},
			allocator,
		),
		waiting = make([dynamic]Waiting_Demand, allocator),
	}
}

// What the callback of a `Session_Reply` sends: a `u32` or the kind of its
// error.
Answered :: struct {
	value: u32,
	err:   Maybe(mln_style.Error_Kind),
}

// The session of a command that never ran gets a cancellation, once. That of
// one that was sent gets the outcome alone.
@(test)
port__map__shared__a_dropped_session_reply_cancels :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	worker := bare_worker(shared)
	defer worker_destroy(&worker)
	tx, rx := support.channel_make(Answered)
	defer support.receiver_destroy(&rx)
	answering :: proc(tx: support.Sender(Answered)) -> support.Task(Session_Reply_Task(u32)) {
		return support.task_make(tx, proc(tx: ^support.Sender(Answered), reply: Session_Reply_Task(u32)) {
			answered := Answered {
				value = reply.result.value,
			}
			if reply.result.err != nil {
				answered.err = reply.result.err.kind
			}
			assert(support.sender_send(tx^, answered))
		}, proc(tx: ^support.Sender(Answered)) {
			support.sender_destroy(tx)
		})
	}

	dropped := Session_Reply(u32) {
		session_queue_clone(&shared.queue),
		answering(support.sender_clone(tx)),
		nil,
		context.allocator,
	}
	session_reply_destroy(&dropped)
	session_reply_destroy(&dropped)
	_, early, _ := support.receiver_try_recv(rx)
	testing.expect(t, !early, "the reply ran outside the session's turn")
	session_queue_run_one(&shared.queue, &worker)
	answered, ok, _ := support.receiver_try_recv(rx)
	testing.expect(t, ok)
	testing.expect_value(t, answered.err, mln_style.Error_Kind.Cancelled)
	testing.expect(t, !session_queue_has_pending(&shared.queue))

	session_reply_send(
		Session_Reply(u32){session_queue_clone(&shared.queue), answering(tx), nil, context.allocator},
		3,
	)
	session_queue_run_one(&shared.queue, &worker)
	answered, ok, _ = support.receiver_try_recv(rx)
	testing.expect(t, ok)
	testing.expect_value(t, answered.err, nil)
	testing.expect_value(t, answered.value, 3)
	testing.expect(t, !session_queue_has_pending(&shared.queue))
}

// A resize that never reaches the session lands all the same, once, and one
// that landed doesn't again.
@(test)
port__render__worker__a_dropped_resize_landing_lands :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	worker := bare_worker(shared)
	defer worker_destroy(&worker)
	turn := outbox_make()
	defer outbox_destroy(&turn)

	dropped := Resize_Landing {
		queue = session_queue_clone(&shared.queue),
	}
	resize_landing_destroy(&dropped)
	resize_landing_destroy(&dropped)
	testing.expect_value(t, worker.resizes_landed, 0)
	session_queue_run_one(&shared.queue, &worker)
	testing.expect_value(t, worker.resizes_landed, 1)
	testing.expect(t, !session_queue_has_pending(&shared.queue))

	resize_landing_land(Resize_Landing{queue = session_queue_clone(&shared.queue)}, &worker, &turn)
	testing.expect_value(t, worker.resizes_landed, 2)
	testing.expect(t, !session_queue_has_pending(&shared.queue))
}

// A cancelled change of the target is counted out once and has the worker
// resume the demands that waited for it, unless another change is on its way;
// one that ran is only counted out.
@(test)
port__render__session__a_cancelled_retarget_resumes_the_worker :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)

	first := retarget_guard_make(shared, &shared.state)
	second := retarget_guard_make(shared, &shared.state)
	testing.expect_value(t, shared.state.pending_retargets, 2)
	retarget_guard_destroy(&first)
	retarget_guard_destroy(&first)
	testing.expect_value(t, shared.state.pending_retargets, 1)
	testing.expect(t, !session_queue_has_pending(&shared.queue))
	retarget_guard_finish(second)
	testing.expect_value(t, shared.state.pending_retargets, 0)
	testing.expect(t, !session_queue_has_pending(&shared.queue))

	cancelled := retarget_guard_make(shared, &shared.state)
	retarget_guard_destroy(&cancelled)
	testing.expect_value(t, shared.state.pending_retargets, 0)
	testing.expect(t, session_queue_has_pending(&shared.queue))
	testing.expect_value(t, support.arc_strong_count(shared), 1)
}

// How often a counted wake ran, and whether it was let go of.
Wake_Count :: struct {
	runs:    int,
	dropped: bool,
}

// A wake that counts in `count`, which outlives it: a new strong reference.
counting_wake :: proc(count: ^Wake_Count) -> Wake {
	return support.arc_closure_create(count, proc(env: rawptr) {
		(^^Wake_Count)(env)^.runs += 1
	}, proc(env: ^^Wake_Count) {
		env^.dropped = true
	})
}

// Expects `err` to be of `kind` with `message`.
expect_error :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	message: string,
	loc := #caller_location,
) {
	if !testing.expect(t, err != nil, "expected an error", loc = loc) do return
	testing.expect_value(t, err.kind, kind, loc = loc)
	testing.expect_value(t, err.message, message, loc = loc)
}

// Expects that each of `shared`'s waiting completions ended with the error of
// the same index of `expected`, once `end` ended the session.
expect_ends_waiters :: proc(
	t: ^testing.T,
	shared: ^Session_Shared,
	end: proc(t: ^testing.T, shared: ^Session_Shared),
	expected: [4]Maybe(mln_style.Error_Kind),
	loc := #caller_location,
) {
	reported := fill_with_waiters(shared)
	defer for &rx in reported {
		support.receiver_destroy(&rx)
	}
	end(t, shared)
	expect_reported(t, &reported, expected, loc = loc)
}

@(test)
port__render__session__work_is_refused_with_the_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	state := &shared.state
	NOT_ATTACHED :: "the render session is not attached: it was detached or abandoned"
	for lifecycle in ([2]Render_Session_State{.Attaching, .Attached}) {
		state.lifecycle = lifecycle
		testing.expect(t, check_usable(state) == nil)
	}
	for lifecycle in ([3]Render_Session_State{.Detaching, .Detached, .Abandoned}) {
		state.lifecycle = lifecycle
		expect_error(t, check_usable(state), .Invalid_State, NOT_ATTACHED)
	}
	state.lifecycle = .Failed
	expect_error(t, check_usable(state), .Failed, "the render session failed")
	state.failure = mln_style.error_clone(mln_style.error_target_lost("the device was lost"), state.allocator)
	expect_error(t, check_usable(state), .Target_Lost, "the device was lost")
	state.released = true
	expect_error(t, check_usable(state), .Invalid_State, "the render session was released")
}

@(test)
port__render__session__a_core_worker_builds_for_a_detach_behind_a_resize :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := Session_State {
		lifecycle = .Attaching,
	}
	testing.expect(t, session_state_needs_renderer(&state, .Core_Worker))
	testing.expect(t, session_state_needs_renderer(&state, .Caller_Thread))
	state.lifecycle = .Detaching
	testing.expect(t, !session_state_needs_renderer(&state, .Core_Worker))
	state.resizes_sent = 1
	testing.expect(t, session_state_needs_renderer(&state, .Core_Worker))
	testing.expect(t, !session_state_needs_renderer(&state, .Caller_Thread))
	state.lifecycle = .Attached
	testing.expect(t, !session_state_needs_renderer(&state, .Core_Worker))
}

@(test)
port__render__session__a_redraw_wake_is_taken_once_per_demand :: proc(t: ^testing.T) {
	testkit.begin(t)
	count: Wake_Count
	shared := bare_session()
	state := &shared.state
	state.redraw_wake = counting_wake(&count)
	state.has_target = true
	testing.expect(t, session_shared_take_redraw_wake(shared) == nil, "no demand armed the wake")

	state.redraw_armed = true
	state.pending_demands = 1
	testing.expect(t, session_shared_take_redraw_wake(shared) == nil, "a demand is on its way")
	state.pending_demands = 0
	state.has_target = false
	testing.expect(t, session_shared_take_redraw_wake(shared) == nil, "the session has no target")
	state.has_target = true
	state.lifecycle = .Detaching
	testing.expect(t, session_shared_take_redraw_wake(shared) == nil, "the session ends")
	state.lifecycle = .Attached
	testing.expect(t, state.redraw_armed)

	wake := session_shared_take_redraw_wake(shared)
	if !testing.expect(t, wake != nil) do return
	testing.expect(t, !state.redraw_armed)
	testing.expect(t, session_shared_take_redraw_wake(shared) == nil, "the wake was taken already")
	run_wake(wake)
	testing.expect_value(t, count.runs, 1)
	testing.expect(t, !count.dropped)
	support.arc_release(shared)
	testing.expect(t, count.dropped)
}

@(test)
port__render__session__a_stopped_runtime_ends_its_sessions :: proc(t: ^testing.T) {
	testkit.begin(t)
	for driver in Driver {
		frame, redraw, driver_work: Wake_Count
		shared := bare_session()
		defer support.arc_release(shared)
		shared.driver = driver
		shared.state.frame_wake = counting_wake(&frame)
		shared.state.redraw_wake = counting_wake(&redraw)
		shared.state.driver_work_wake = counting_wake(&driver_work)
		expect_ends_waiters(t, shared, proc(t: ^testing.T, shared: ^Session_Shared) {
			session_shared_runtime_stopped(shared)
		}, {.Cancelled, .Cancelled, nil, nil})
		testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Failed)
		expect_error(t, shared.state.failure, .Failed, "the runtime stopped")
		testing.expect(t, frame.dropped && redraw.dropped && driver_work.dropped)

		// The queue is closed: what comes later drops.
		shared.state.pending_demands = 1
		session_queue_post(
			&shared.queue,
			support.task_make(
				Prepared_Demand {
					origin = mln_engine.Demand_Origin_Paced{},
					guard = Demand_Guard(support.arc_clone(shared)),
				},
				proc(_: ^Prepared_Demand, _: Worker_Run_Task) {},
				prepared_demand_destroy,
			),
		)
		testing.expect_value(t, shared.state.pending_demands, 0)
	}
	detaching := bare_session()
	defer support.arc_release(detaching)
	detaching.state.lifecycle = .Detaching
	session_shared_runtime_stopped(detaching)
	testing.expect_value(t, detaching.state.lifecycle, Render_Session_State.Detached)
	testing.expect(t, detaching.state.failure == nil)
}

@(test)
port__render__session__an_undriven_session_detaches_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	shared.driver = .Caller_Thread
	expect_ends_waiters(t, shared, proc(t: ^testing.T, shared: ^Session_Shared) {
		sync.mutex_lock(&shared.state_mutex)
		session_shared_start_detach(shared)
	}, {.Target_Lost, .Target_Lost, nil, nil})
	testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Detached)
}

@(test)
port__render__session__an_undriven_session_is_abandoned_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	shared.state.graphics_objects = 5
	expect_ends_waiters(t, shared, proc(t: ^testing.T, shared: ^Session_Shared) {
		kept, err := session_shared_abandon(shared, .Host, true)
		testing.expect_value(t, kept, 0)
		testing.expect(t, err == nil)
	}, {.Target_Lost, .Target_Lost, nil, nil})
	testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Abandoned)
	_, again := session_shared_abandon(shared, .Library, false)
	expect_error(t, again, .Invalid_State, "the render session was detached or abandoned")
	testing.expect(t, sync.mutex_try_lock(&shared.gate), "the abandon left the gate locked")
	sync.mutex_unlock(&shared.gate)
}

@(test)
port__render__session__an_abandon_is_refused_with_the_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	sync.atomic_store_explicit(&shared.thread, platform.thread_current_id(), .Seq_Cst)
	refused :: proc(
		t: ^testing.T,
		shared: ^Session_Shared,
		kind: mln_style.Error_Kind,
		message: string,
		loc := #caller_location,
	) {
		_, err := session_shared_abandon(shared, .Host, false)
		expect_error(t, err, kind, message, loc = loc)
		testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Attached, loc = loc)
	}

	sync.atomic_store_explicit(&shared.in_call, true, .Seq_Cst)
	refused(t, shared, .Busy, "the render session's driver call is running on this thread")
	shared.driver = .Caller_Thread
	sync.atomic_add_explicit(&shared.thread, 1, .Seq_Cst)
	refused(t, shared, .Busy, "the render session's driver work is running on another thread")
	sync.atomic_store_explicit(&shared.in_call, false, .Seq_Cst)
	sync.atomic_sub_explicit(&shared.thread, 1, .Seq_Cst)

	sync.mutex_lock(&shared.gate)
	refused(t, shared, .Busy, "the render session is rendering on this thread")
	sync.mutex_unlock(&shared.gate)

	shared.state.views = 1
	refused(t, shared, .Busy, "a view is open on one of the render session's acquired frames")
	shared.state.released = true
	refused(t, shared, .Invalid_State, "the render session was released")

	// The library abandons it all the same.
	_, err := session_shared_abandon(shared, .Library, false)
	testing.expect(t, err == nil)
	testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Abandoned)
}

@(test)
port__render__session__an_abandon_counts_what_it_keeps :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		// Whether the abandon runs on the thread that drives the session.
		on_driver:              bool,
		keep_graphics:          bool,
		abandon_keeps_graphics: bool,
		kept:                   u32,
	}
	cases := [4]Case{{true, false, false, 0}, {true, true, false, 5}, {true, false, true, 5}, {false, false, false, 5}}
	for c in cases {
		wake: Wake_Count
		shared := bare_session()
		defer support.arc_release(shared)
		shared.driver = .Caller_Thread
		sync.atomic_store_explicit(&shared.thread, platform.thread_current_id() + (0 if c.on_driver else 1), .Seq_Cst)
		shared.state.graphics_objects = 5
		shared.state.abandon_keeps_graphics = c.abandon_keeps_graphics
		shared.state.driver_work_wake = counting_wake(&wake)
		kept, err := session_shared_abandon(shared, .Host, c.keep_graphics)
		testing.expect(t, err == nil)
		testing.expectf(t, kept == c.kept, "%v: %d", c, kept)
		testing.expect_value(t, shared.state.keep_graphics, c.kept != 0)
		// The driver ends its graphics at its next service, which the wake
		// asks for.
		testing.expect(t, session_queue_has_pending(&shared.queue))
		testing.expect(t, !wake.dropped)
		testing.expect(t, sync.mutex_try_lock(&shared.gate), "the abandon left the gate locked")
		sync.mutex_unlock(&shared.gate)
	}
}

// `done` completes once, whether the release succeeded or not.
@(test)
port__render__session__a_release_reports_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	wake: Wake_Count
	shared := bare_session()
	defer support.arc_release(shared)
	shared.driver = .Caller_Thread
	shared.state.driver_work_wake = counting_wake(&wake)
	first_tx, first := support.channel_make(Sent)
	defer support.receiver_destroy(&first)
	testing.expect(t, session_shared_dispose(shared, reply_into_resolver(sending(struct {}, first_tx), nil)) == nil)
	_ = succeeded(t, first)
	testing.expect(t, session_shared_is_released(shared))
	testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Abandoned)
	testing.expect(t, wake.dropped)

	second_tx, second := support.channel_make(Sent)
	defer support.receiver_destroy(&second)
	err := session_shared_dispose(shared, reply_into_resolver(sending(struct {}, second_tx), nil))
	expect_error(t, err, .Invalid_State, "the render session was released")
	sent, reported, _ := support.receiver_try_recv(second)
	testing.expect(t, reported)
	testing.expect_value(t, sent.err, mln_style.Error_Kind.Cancelled)

	// A map's release of the target that ended completes at once.
	third_tx, third := support.channel_make(Sent)
	defer support.receiver_destroy(&third)
	session_shared_finish_release_for_map(shared, reply_into_resolver(sending(struct {}, third_tx), nil), false, false)
	_ = succeeded(t, third)
}

@(test)
port__render__session__a_maps_release_waits_for_acquired_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	shared.state.acquired_frames = 1
	err := session_shared_reserve_for_map_release(shared, true, true)
	expect_error(t, err, .Invalid_State, "release every acquired frame before the map is released")
	testing.expect(t, !shared.state.released && !shared.state.keep_graphics)
	testing.expect(t, session_shared_reserve_for_map_release(shared, false, true) == nil)
	testing.expect(t, shared.state.released && shared.state.keep_graphics)

	failed := bare_session()
	defer support.arc_release(failed)
	failed.state.lifecycle = .Failed
	failed.state.acquired_frames = 1
	testing.expect(t, session_shared_reserve_for_map_release(failed, true, false) == nil)
	testing.expect(t, failed.state.released && !failed.state.keep_graphics)
}

// A frame of `shared`'s ring that the host acquired from the only slot.
acquire_bare_frame :: proc(shared: ^Session_Shared) -> Acquired_Frame {
	shared.state.acquired_frames += 1
	shared.state.ring.slots[0].acquired = true
	return Acquired_Frame {
		shared = support.arc_clone(shared),
		frame = mln_engine.Acquired_Frame{consumer_sync_kinds = {.Cpu_Complete}},
	}
}

// The destroy, discard and release of an acquired frame, while the session
// lives: each gives the slot back once, through the session's queue.
@(test)
port__render__session__each_end_of_a_frame_gives_it_back_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	Ending :: enum {
		Drop,
		Release,
		Discard,
	}
	for ending in Ending {
		for live in ([2]bool{true, false}) {
			shared := bare_session()
			defer support.arc_release(shared)
			mln_engine.ring_state_destroy(&shared.state.ring)
			shared.state.ring = mln_engine.ring_state_make(1)
			shared.state.lifecycle = .Attached if live else .Failed
			frame := acquire_bare_frame(shared)
			shared.state.acquired_frames = 2
			testing.expect_value(t, acquired_frame_session_live(&frame), live)
			switch ending {
			case .Drop:
				acquired_frame_destroy(&frame)
				acquired_frame_destroy(&frame)
			case .Release:
				// A kind that the frame doesn't take hands both back.
				refused, unused, err := acquired_frame_release(frame, mln_gfx.Consumer_Sync{sync = {.Sync_Fd, 7, 8}})
				expect_error(t, err, .Unsupported, "render backend does not support this gpu sync kind")
				testing.expect_value(t, unused.sync, mln_gfx.Gpu_Sync{.Sync_Fd, 7, 8})
				testing.expect_value(t, shared.state.acquired_frames, 2)
				testing.expect(t, !refused.done)
				_, _, err = acquired_frame_release(refused, mln_gfx.Consumer_Sync{sync = {kind = .Cpu_Complete}})
				testing.expect(t, err == nil)
			case .Discard:
				acquired_frame_discard(frame)
			}
			testing.expect_value(t, shared.state.acquired_frames, 1)
			slot := shared.state.ring.slots[0]
			testing.expectf(t, slot.quarantined == (ending == .Discard), "%v, live: %v", ending, live)
			// The session's thread frees a live session's slot, after the
			// host's reads end.
			testing.expectf(t, slot.acquired == (live && ending != .Discard), "%v, live: %v", ending, live)
			testing.expect_value(t, session_queue_has_pending(&shared.queue), live)
			testing.expect_value(t, support.arc_strong_count(shared), 1)
		}
	}
}

// Only the last view ends a teardown that waited for the views.
@(test)
port__render__session__the_last_view_ends_a_teardown_that_waited :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	mln_engine.ring_state_destroy(&shared.state.ring)
	shared.state.ring = mln_engine.ring_state_make(1)
	shared.driver = .Caller_Thread
	frame := acquire_bare_frame(shared)
	frame.done = true
	defer acquired_frame_destroy(&frame)

	early, early_err := acquired_frame_view(&frame)
	testing.expect(t, early_err == nil)
	frame_view_destroy(&early)
	testing.expect(t, !session_queue_has_pending(&shared.queue), "no teardown waited for the view")

	first, first_err := acquired_frame_view(&frame)
	last, last_err := acquired_frame_view(&frame)
	testing.expect(t, first_err == nil && last_err == nil)
	testing.expect_value(t, shared.state.views, 2)
	shared.state.viewed_teardown = true
	shared.state.views_closed = true
	testing.expect(t, !acquired_frame_session_live(&frame))
	_, closed := acquired_frame_view(&frame)
	expect_error(t, closed, .Target_Lost, "the render session failed, or was detached, abandoned, or disposed")
	testing.expect_value(t, shared.state.views, 2)

	frame_view_destroy(&first)
	frame_view_destroy(&first)
	testing.expect_value(t, shared.state.views, 1)
	testing.expect(t, shared.state.viewed_teardown)
	testing.expect(t, !session_queue_has_pending(&shared.queue))
	frame_view_destroy(&last)
	testing.expect_value(t, shared.state.views, 0)
	testing.expect(t, !shared.state.viewed_teardown)
	testing.expect(t, session_queue_has_pending(&shared.queue))
}

// For each driver, and for work that ended.
@(test)
port__render__driver__dropped_work_ends_its_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	for driver in Driver {
		wake: Wake_Count
		shared := bare_session()
		defer support.arc_release(shared)
		shared.driver = driver
		shared.state.driver_work_wake = counting_wake(&wake)
		work := Driver_Work {
			shared = support.arc_clone(shared),
		}
		testing.expect(t, !work.finished)
		testing.expect(t, !driver_work_shut_down(&work))
		driver_work_destroy(&work)
		driver_work_destroy(&work)
		expected: Render_Session_State = .Abandoned if driver == .Caller_Thread else .Failed
		testing.expect_value(t, shared.state.lifecycle, expected)
		testing.expect(t, wake.dropped)
		testing.expect_value(t, support.arc_strong_count(shared), 1)
	}
	ended := bare_session()
	defer support.arc_release(ended)
	work := Driver_Work {
		shared = support.arc_clone(ended),
	}
	// No plan waits in a bare session, so its service builds nothing.
	outcome, err := driver_work_service(&work)
	testing.expect(t, err == nil)
	testing.expect_value(t, outcome, Service_Outcome.Ended)
	testing.expect(t, work.finished)
	testing.expect(t, !sync.atomic_load_explicit(&ended.in_call, .Seq_Cst))
	outcome, err = driver_work_service(&work)
	testing.expect(t, err == nil)
	testing.expect_value(t, outcome, Service_Outcome.Ended)
	driver_work_destroy(&work)
	testing.expect_value(t, ended.state.lifecycle, Render_Session_State.Attached)
}

@(test)
port__render__driver__a_service_waits_for_what_the_build_needs :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := bare_session()
	defer support.arc_release(shared)
	shared.state.lifecycle = .Attaching
	sync.atomic_store_explicit(&shared.preparing, true, .Seq_Cst)
	work := Driver_Work {
		shared = support.arc_clone(shared),
	}
	defer driver_work_destroy(&work)
	outcome, err := driver_work_service(&work)
	testing.expect(t, err == nil)
	testing.expect_value(t, outcome, Service_Outcome.Ran)
	testing.expect(t, !work.finished)
	testing.expect(t, sync.atomic_load_explicit(&shared.driver_armed.driver_armed, .Seq_Cst))
	testing.expect(t, !sync.atomic_load_explicit(&shared.in_call, .Seq_Cst))

	sync.atomic_store_explicit(&shared.in_call, true, .Seq_Cst)
	_, busy := driver_work_service(&work)
	expect_error(t, busy, .Busy, "the render session's driver work is running on this thread")
	testing.expect(t, sync.atomic_load_explicit(&shared.in_call, .Seq_Cst))
	sync.atomic_store_explicit(&shared.in_call, false, .Seq_Cst)
}

// The driver-work wake runs once until a service arms it again.
@(test)
port__render__session__a_driver_waker_runs_once_until_it_is_armed :: proc(t: ^testing.T) {
	testkit.begin(t)
	count: Wake_Count
	shared := bare_session()
	defer support.arc_release(shared)
	session_shared_set_driver_waker(shared, support.closure_create(&count, proc(env: rawptr) {
			(^^Wake_Count)(env)^.runs += 1
		}, proc(env: ^^Wake_Count) {
			env^.dropped = true
		}))
	session_queue_wake(&shared.queue)
	testing.expect_value(t, count.runs, 0)
	sync.atomic_store_explicit(&shared.driver_armed.driver_armed, true, .Seq_Cst)
	session_queue_wake(&shared.queue)
	session_queue_wake(&shared.queue)
	testing.expect_value(t, count.runs, 1)
	testing.expect(t, !sync.atomic_load_explicit(&shared.driver_armed.driver_armed, .Seq_Cst))
	session_shared_clear_driver_waker(shared)
	testing.expect(t, count.dropped)
}

@(test)
port__render__target__attach_options_share_their_wakes :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame, redraw, driver_work: Wake_Count
	options := Attach_Options {
		driver           = .Caller_Thread,
		frame_wake       = counting_wake(&frame),
		redraw_wake      = counting_wake(&redraw),
		driver_work_wake = counting_wake(&driver_work),
	}
	clone := attach_options_clone(&options)
	attach_options_destroy(&options)
	attach_options_destroy(&options)
	testing.expect(t, !frame.dropped && !redraw.dropped && !driver_work.dropped)
	testing.expect_value(t, clone.driver, Driver.Caller_Thread)
	run_wake(support.arc_clone(clone.driver_work_wake))
	testing.expect_value(t, driver_work.runs, 1)
	b := strings.builder_make(context.temp_allocator)
	attach_options_debug_format(&b, &clone)
	testing.expect_value(
		t,
		strings.to_string(b),
		"AttachOptions { driver: CallerThread, frame_wake: true, redraw_wake: true, driver_work_wake: true }",
	)
	attach_options_destroy(&clone)
	testing.expect(t, frame.dropped && redraw.dropped && driver_work.dropped)
}

// A display that the test refreshes, for one pacer on the test's thread.
Fake_Refreshes :: struct {
	vsyncs:    mln_engine.Vsyncs, // Owned.
	// How many refreshes the pacer asked for that the test hasn't sent.
	scheduled: int,
	time:      time.Duration,
}

Fake_Refresh_Source :: struct {
	vsync_source: mln_engine.Vsync_Source,
	refreshes:    ^Fake_Refreshes, // Borrowed: valid for the test.
}

@(rodata)
fake_refresh_source_vtable := mln_engine.Vsync_Source_VTable {
	schedule = proc(source: ^mln_engine.Vsync_Source) {
		container_of(source, Fake_Refresh_Source, "vsync_source").refreshes.scheduled += 1
	},
	destroy = proc(source: ^mln_engine.Vsync_Source) {
		free(container_of(source, Fake_Refresh_Source, "vsync_source"), support.process_allocator())
	},
}

// A pacer on `display`: a new strong reference.
fake_refreshes_pacer :: proc(display: ^Fake_Refreshes) -> (pacer: ^mln_engine.Frame_Pacer, err: mln_style.Error) {
	source :: proc(
		vsyncs: mln_engine.Vsyncs,
		_: Maybe(mln_engine.Limit),
		display: ^Fake_Refreshes,
	) -> (
		source: ^mln_engine.Vsync_Source,
		err: mln_style.Error,
	) {
		display.vsyncs = vsyncs
		made := new_clone(Fake_Refresh_Source{refreshes = display}, support.process_allocator())
		made.vsync_source.vtable = &fake_refresh_source_vtable
		return &made.vsync_source, nil
	}
	return mln_engine.frame_pacer_with_source(nil, source, display, support.process_allocator())
}

// Sends the one refresh that the pacer asked for.
send_refresh :: proc(t: ^testing.T, display: ^Fake_Refreshes, loc := #caller_location) {
	testing.expect_value(t, display.scheduled, 1, loc = loc)
	display.scheduled = 0
	display.time += 16 * time.Millisecond
	mln_engine.vsyncs_vsync(&display.vsyncs, display.time)
}

// A paced session demands a frame at the refresh after the map changed, asks
// for one more, and spends the credit that a quiet one leaves at once.
@(test)
port__render__session__a_paced_session_demands_at_refreshes :: proc(t: ^testing.T) {
	testkit.begin(t)
	display: Fake_Refreshes
	defer mln_engine.vsyncs_destroy(&display.vsyncs)
	pacer, pacer_err := fake_refreshes_pacer(&display)
	if !testing.expect(t, pacer_err == nil) do return
	shared := bare_session()
	defer support.arc_release(shared)
	// A queued demand holds the session, so the queue closes first.
	defer session_queue_close(&shared.queue)
	state := &shared.state
	state.has_target = true
	state.redraw_armed = true
	state.pacing = pacing_make(pacer, support.arc_downgrade(shared))
	pacing := &state.pacing.?

	// The map has something to draw: ask for a refresh, and demand at it.
	wake := session_shared_take_redraw_wake(shared)
	if !testing.expect(t, wake != nil) do return
	testing.expect(t, !state.redraw_armed)
	testing.expect_value(t, display.scheduled, 0)
	run_wake(wake)
	send_refresh(t, &display)
	testing.expect_value(t, state.pending_demands, 1)
	testing.expect(t, state.redraw_armed)
	testing.expect(t, session_queue_has_pending(&shared.queue))

	// Nothing changed since: the refresh after leaves a credit, which waits
	// for the demand on its way.
	send_refresh(t, &display)
	testing.expect_value(t, state.pending_demands, 1)
	testing.expect(t, mln_engine.pacing_controller_has_credit(pacing.controller))
	_, early := session_shared_take_redraw_action(shared)
	testing.expect(t, !early)
	state.pending_demands = 0
	action, spends := session_shared_take_redraw_action(shared)
	testing.expect(t, spends)
	demand, demands := &action.(Redraw_Action_Demand)
	if testing.expect(t, demands) {
		testing.expect_value(t, demand.demand.mode, mln_engine.Demand_Mode.If_Changed)
		_, paced := demand.demand.origin.(mln_engine.Demand_Origin_Paced)
		testing.expect(t, paced)
		testing.expect(t, demand.follow_up != nil)
	}
	testing.expect_value(t, state.pending_demands, 1)
	testing.expect(t, state.redraw_armed)
	testing.expect(t, !mln_engine.pacing_controller_has_credit(pacing.controller))
	redraw_action_destroy(&action)
	redraw_action_destroy(&action)
	testing.expect_value(t, state.pending_demands, 0)

	// An unspent credit ends at the next refresh, and the pacer sleeps.
	send_refresh(t, &display)
	testing.expect(t, mln_engine.pacing_controller_has_credit(pacing.controller))
	send_refresh(t, &display)
	testing.expect(t, !mln_engine.pacing_controller_has_credit(pacing.controller))
	testing.expect_value(t, display.scheduled, 0)

	// A session without a target draws nothing, and one that takes no work
	// keeps its wake armed.
	state.redraw_armed = false
	state.has_target = false
	run_wake(pacing_request(pacing))
	send_refresh(t, &display)
	testing.expect_value(t, state.pending_demands, 0)
	testing.expect(t, !state.redraw_armed)
	testing.expect_value(t, display.scheduled, 0)
	state.has_target = true
	state.released = true
	run_wake(pacing_request(pacing))
	send_refresh(t, &display)
	testing.expect_value(t, state.pending_demands, 0)
	testing.expect(t, state.redraw_armed)
	testing.expect_value(t, display.scheduled, 0)

	// A refresh that an ended pacing asked for demands nothing.
	state.released = false
	state.redraw_armed = false
	run_wake(pacing_request(pacing))
	replaced := pacing^
	state.pacing = pacing_make(support.arc_clone(replaced.pacer), support.arc_downgrade(shared))
	pacing_destroy(&replaced)
	send_refresh(t, &display)
	testing.expect_value(t, state.pending_demands, 0)
	testing.expect(t, !state.redraw_armed)
}

// What an attached session answers and refuses before its driver services it,
// which needs no GPU.
@(test)
port__render__session__an_unserviced_session_answers_for_its_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The runtime's thread frees the runtime's memory after its last handle
	// went.
	context.allocator = support.process_allocator()
	runtime_options := mln_engine.Context_Options{}
	runtime_, runtime_err := runtime_make(&runtime_options)
	if !testing.expect(t, runtime_err == nil) do return
	defer runtime_destroy(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, MAP_OPTIONS_DEFAULT, reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	NO_TARGET :: "the map has no attached render target"
	testing.expect(t, testkit.maybe(map_target_id(&map_)) == nil)
	expect_error(t, map_demand_frame(&map_, {}), .Invalid_State, NO_TARGET)
	_, attached, no_snapshot := map_render_snapshot(&map_)
	testing.expect(t, !attached && no_snapshot == nil)

	// A plan that fails drops the reply, and claims nothing.
	Claim :: struct {
		id, order: u64,
		calls:     int,
	}
	claim: Claim
	on_claim :: proc(id, claim_order: u64, claim: ^Claim) {
		claim^ = {id, claim_order, claim.calls + 1}
	}
	tx, rx := support.channel_make(Sent)
	defer support.receiver_destroy(&rx)
	refused_err := map_attach_target_with(
		&map_,
		mln_engine.Map_Target_Offscreen{},
		{},
		sending(struct {}, support.sender_clone(tx)),
		on_claim,
		&claim,
	)
	testing.expect(t, refused_err != nil && refused_err.kind == .Invalid_Argument)
	testing.expect_value(t, claim.calls, 0)

	driver_wake, other_wake: Wake_Count
	target := mln_engine.Map_Target_Offscreen {
		size = {16, 24},
	}
	attach_err := map_attach_target_with(
		&map_,
		target,
		{driver = .Caller_Thread, driver_work_wake = counting_wake(&driver_wake)},
		sending(struct {}, support.sender_clone(tx)),
		on_claim,
		&claim,
	)
	if !testing.expect(t, attach_err == nil) do return
	testing.expect_value(t, claim.calls, 1)
	testing.expect(t, claim.order > 1)
	testing.expect_value(t, testkit.maybe(map_target_id(&map_)), Maybe(u64)(claim.id))

	// A second target finds the map claimed.
	second_err := map_attach_target_with(
		&map_,
		target,
		{driver = .Caller_Thread, driver_work_wake = counting_wake(&other_wake)},
		sending(struct {}, support.sender_clone(tx)),
		on_claim,
		&claim,
	)
	expect_error(t, second_err, .Invalid_State, "the map already has an attached render target")
	testing.expect(t, other_wake.dropped && other_wake.runs == 0)
	testing.expect_value(t, claim.calls, 1)
	_, reported, _ := support.receiver_try_recv(rx)
	testing.expect(t, !reported, "a refused attach ran its reply")

	capabilities, capabilities_err := map_render_capabilities(&map_)
	testing.expect(t, capabilities_err == nil)
	testing.expect_value(t, capabilities.driver, Driver.Caller_Thread)
	testing.expect_value(t, capabilities.texture_ring_depth, 1)
	testing.expect(t, capabilities.readback && !capabilities.presentation && !capabilities.frame_acquisition)
	testing.expect_value(t, capabilities.consumer_sync_kinds, mln_gfx.SYNC_KINDS_NONE)
	testing.expect(t, capabilities.producer_sync_kind == nil && capabilities.export_kind == nil)

	snapshot, some, snapshot_err := map_render_snapshot(&map_)
	testing.expect(t, some && snapshot_err == nil)
	testing.expect_value(t, snapshot.state, Render_Session_State.Attaching)
	testing.expect_value(t, snapshot.extent, mln_engine.Logical_Extent{{16, 24}, 1})
	testing.expect_value(t, snapshot.frame_generation, 0)
	testing.expect(t, snapshot.failure == nil && !snapshot.has_target && snapshot.acquired_frames == 0)
	results, results_err := map_drain_frame_results(&map_)
	testing.expect(t, results_err == nil && len(results) == 0)
	delete(results)

	testing.expect(t, map_check_target_replacement(&map_, nil) == nil)
	testing.expect(t, map_check_target_replacement(&map_, mln_style.Size{8, 8}) == nil)
	expect_error(
		t,
		map_check_target_replacement(&map_, mln_style.Size{}),
		.Invalid_Argument,
		"logical size dimensions must be positive",
	)
	_, _, acquire_err := map_acquire_frame(&map_)
	expect_error(t, acquire_err, .Unsupported, "only a ring target exposes acquired frames")

	// Each refusal drops its reply without running it.
	KEEPS_TARGET :: "an offscreen session keeps its target"
	ring := mln_gfx.Exported_Ring {
		depth = 2,
	}
	expect_error(
		t,
		map_set_exported(&map_, {8, 8}, &ring, sending(Applied, support.sender_clone(tx))),
		.Unsupported,
		KEEPS_TARGET,
	)
	expect_error(t, map_release_target(&map_, reply_ignore(Maybe(mln_gfx.Gpu_Sync))), .Unsupported, KEEPS_TARGET)
	expect_error(
		t,
		map_query_source_features(&map_, "", {}, reply_ignore([dynamic]mln_engine.Tile_Feature)),
		.Invalid_Argument,
		"the source ID must not be empty",
	)
	expect_error(
		t,
		map_cluster_expansion_zoom(&map_, "", 1, reply_ignore(u8)),
		.Invalid_Argument,
		"the source ID must not be empty",
	)
	empty_resize := map_resize(&map_, {{0, 8}, 2}, sending(Applied, support.sender_clone(tx)))
	expect_error(t, empty_resize, .Invalid_Argument, "logical size dimensions must be positive")
	_, reported, _ = support.receiver_try_recv(rx)
	testing.expect(t, !reported, "a refused command ran its reply")

	// An accepted resize counts, and keeps its scale for the next.
	shared := map_shared_target(map_.handle.shared)
	defer support.arc_release(shared)
	resized_tx, resized := support.channel_make(Sent)
	defer support.receiver_destroy(&resized)
	testing.expect(t, map_resize(&map_, {{32, 16}, 2}, sending(Applied, resized_tx)) == nil)
	if sync.guard(&shared.state_mutex) {
		testing.expect_value(t, shared.state.resizes_sent, 1)
		testing.expect_value(t, shared.state.sent_scale_factor, 2)
		testing.expect_value(t, shared.state.scale_factor, 1)
		testing.expect_value(t, shared.state.pending_retargets, 0)
	}
	too_large := map_check_target_replacement(&map_, mln_style.Size{max(u32), 1})
	expect_error(t, too_large, .Invalid_Argument, "scaled extent dimensions are too large")

	// The driver's work is taken once.
	testing.expect(t, driver_wake.runs == 1 && !driver_wake.dropped)
	work, work_err := map_take_driver_work(&map_)
	testing.expect(t, work_err == nil)
	defer driver_work_destroy(&work)
	_, twice := map_take_driver_work(&map_)
	expect_error(t, twice, .Invalid_State, "the render session's driver work was taken already")

	if sync.guard(&shared.state_mutex) {
		shared.state.acquired_frames = 1
	}
	expect_error(
		t,
		map_detach_target(&map_, sending(struct {}, support.sender_clone(tx))),
		.Invalid_State,
		"release every acquired frame before the session detaches",
	)
	if sync.guard(&shared.state_mutex) {
		shared.state.acquired_frames = 0
	}

	// An abandon settles the attach and the resize, which the session never
	// ran, once.
	kept, abandon_err := map_abandon_target(&map_)
	testing.expect(t, kept == 0 && abandon_err == nil)
	attach_sent, attach_reported := support.receiver_recv(rx)
	testing.expect(t, attach_reported)
	testing.expect_value(t, attach_sent.err, mln_style.Error_Kind.Target_Lost)
	resize_sent, resize_reported := support.receiver_recv(resized)
	testing.expect(t, resize_reported)
	testing.expect_value(t, resize_sent.err, mln_style.Error_Kind.Target_Lost)
	_, ended := map_take_driver_work(&map_)
	expect_error(t, ended, .Invalid_State, "the render session ended")
	outcome, service_err := driver_work_service(&work)
	testing.expect(t, service_err == nil)
	testing.expect_value(t, outcome, Service_Outcome.Ended)
	testing.expect(t, work.finished && driver_wake.dropped)

	support.sender_destroy(&tx)
	_, reported, _ = support.receiver_try_recv(rx)
	testing.expect(t, !reported, "a completion reported twice")

	released_tx, released := support.channel_make(Sent)
	defer support.receiver_destroy(&released)
	testing.expect(t, map_release(&map_, sending(struct {}, released_tx)) == nil)
	_ = succeeded(t, released)
	_, released_err := map_render_capabilities(&map_)
	expect_error(t, released_err, .Invalid_State, "the map was released")
	_, _, released_err = map_render_snapshot(&map_)
	expect_error(t, released_err, .Invalid_State, "the map was released")
}
