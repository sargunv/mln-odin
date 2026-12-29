#+test
#+private file
package mln_ffi_runtime

import "core:log"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A session of no map or target. Release it with `support.arc_release`.
session_without_target :: proc(allocator := context.allocator) -> ^Session_Shared {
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

// The worker that `worker_build` makes of an `Init` that holds only `failure`.
// Free it with `worker_destroy`.
failed_worker :: proc(shared: ^Session_Shared, failure: mln_style.Error) -> Worker {
	allocator := shared.arc.allocator
	init := Init {
		failure   = mln_style.error_clone(failure, allocator),
		allocator = allocator,
	}
	shared.state.init = support.erased_make(init, init_destroy, allocator)
	worker, ok := worker_build(shared)
	assert(ok)
	return worker
}

// What a completion reported.
Outcome :: struct {
	count: int,
	kind:  Maybe(mln_style.Error_Kind),
}

// A completion that reports to `outcome`.
reporting :: proc(outcome: ^Outcome) -> Resolver(struct {}) {
	reply := reply_callback(support.task_make(outcome, proc(captured: ^^Outcome, result: Reply_Result(struct {})) {
			outcome := captured^
			outcome.count += 1
			outcome.kind = nil
			if result.err != nil {
				outcome.kind = result.err.kind
			}
		}))
	return reply_into_resolver(reply, nil)
}

// A demand that the session counts, as `session_shared_demand_locked` makes it.
counted_demand :: proc(shared: ^Session_Shared, mode: mln_engine.Demand_Mode, token: u64) -> Prepared_Demand {
	shared.state.pending_demands += 1
	return Prepared_Demand{mode = mode, origin = token, guard = Demand_Guard(support.arc_clone(shared))}
}

// Expects `shared`'s results to be of these host demands, in this order.
expect_results :: proc(
	t: ^testing.T,
	shared: ^Session_Shared,
	tokens: []u64,
	dispositions: []mln_engine.Frame_Disposition,
	loc := #caller_location,
) {
	results := shared.state.results[:]
	if !testing.expect_value(t, len(results), len(tokens), loc = loc) {
		return
	}
	for result, i in results {
		testing.expect_value(t, result.origin, mln_engine.Demand_Origin(tokens[i]), loc = loc)
		testing.expect_value(t, result.disposition, dispositions[i], loc = loc)
	}
}

@(test)
port__render__worker__a_failed_build_ends_the_attach :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := session_without_target()
	defer support.arc_release(shared)
	attached: Outcome
	shared.state.lifecycle = .Attaching
	shared.state.attach = reporting(&attached)
	worker := failed_worker(shared, mln_style.error_unsupported("no device"))
	defer worker_destroy(&worker)
	testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Failed)
	testing.expect(t, mln_style.error_equal(shared.state.failure, mln_style.error_unsupported("no device")))
	testing.expect_value(t, attached.count, 0)
	outbox_send(&worker.outbox)
	testing.expect_value(t, attached, Outcome{1, .Unsupported})
	_, again := worker_build(shared)
	testing.expect(t, !again, "a session builds its renderer once")
}

@(test)
port__render__worker__a_finish_settles_what_waits_when_it_goes_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	for sent in ([2]bool{true, false}) {
		shared := session_without_target()
		defer support.arc_release(shared)
		worker := failed_worker(shared, mln_style.error_failed("no device"))
		defer worker_destroy(&worker)
		attach, detach, release: Outcome
		shared.state.lifecycle = .Detaching
		shared.state.attach = reporting(&attach)
		append(&shared.state.detach_waiters, reporting(&detach))
		append(&shared.state.release_waiters, reporting(&release))
		turn := outbox_make()
		defer outbox_destroy(&turn)
		worker_finish(&worker, &turn)
		testing.expect(t, worker_is_done(&worker))
		testing.expect_value(t, attach.count + detach.count + release.count, 0)
		testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Detaching)
		if sent {
			outbox_send(&turn)
			testing.expect_value(t, attach, Outcome{1, .Target_Lost})
			testing.expect_value(t, detach, Outcome{1, nil})
			testing.expect_value(t, release, Outcome{1, nil})
			testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Detached)
		} else {
			outbox_destroy(&turn)
			testing.expect_value(t, attach, Outcome{1, .Cancelled})
			testing.expect_value(t, detach, Outcome{1, .Cancelled})
			testing.expect_value(t, release, Outcome{1, .Cancelled})
		}
	}
}

@(test)
port__render__worker__a_dropped_worker_drops_its_demands_and_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := session_without_target()
	defer support.arc_release(shared)
	worker := failed_worker(shared, mln_style.error_failed("no device"))
	turn := outbox_make()
	defer outbox_destroy(&turn)
	worker_demand(&worker, counted_demand(shared, .If_Changed, 1), &turn)
	worker_demand(&worker, counted_demand(shared, .Force, 2), &turn)
	Work :: struct {
		ran, dropped: int,
	}
	work: Work
	worker_after_earlier_work(
		&worker,
		0,
		support.task_make(
			&work,
			proc(work: ^^Work, _: Worker_After_Earlier_Work_Task) {work^.ran += 1},
			proc(work: ^^Work) {work^.dropped += 1},
		),
		&turn,
	)
	testing.expect_value(t, shared.state.pending_demands, 2)
	testing.expect_value(t, len(shared.state.results), 0)
	worker_destroy(&worker)
	worker_destroy(&worker)
	testing.expect_value(t, shared.state.pending_demands, 0)
	testing.expect_value(t, work, Work{ran = 0, dropped = 1})
	testing.expect_value(t, support.arc_strong_count(shared), 1)
}

// Without a map, demands wait: a later one of the same mode takes an earlier
// one's place, the refusal to bind ends the rest, and the work behind them runs
// once they ended. The host is woken once until it drains.
@(test)
port__render__worker__demands_end_in_the_order_they_came :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := session_without_target()
	defer support.arc_release(shared)
	woken := 0
	shared.state.frame_wake = support.arc_closure_create(&woken, proc(env: rawptr) {(^^int)(env)^^ += 1})
	worker := failed_worker(shared, mln_style.error_failed("no device"))
	defer worker_destroy(&worker)
	shared.state.lifecycle = .Attaching
	turn := outbox_make()
	defer outbox_destroy(&turn)
	worker_demand(&worker, counted_demand(shared, .If_Changed, 1), &turn)
	worker_demand(&worker, counted_demand(shared, .Force, 2), &turn)
	worker_demand(&worker, counted_demand(shared, .Force, 3), &turn)
	worker_demand(&worker, counted_demand(shared, .If_Changed, 4), &turn)
	expect_results(t, shared, {1}, {.Superseded})
	testing.expect_value(t, shared.state.pending_demands, 3)
	Work :: struct {
		shared:  ^Session_Shared,
		results: int,
		serial:  u64,
	}
	work := Work {
		shared = shared,
	}
	worker_after_earlier_work(
		&worker,
		0,
		support.task_make(&work, proc(work: ^^Work, run: Worker_After_Earlier_Work_Task) {
				work^.results = len(work^.shared.state.results)
				work^.serial = run.last_demand
			}),
		&turn,
	)
	worker_demand(&worker, counted_demand(shared, .Force, 5), &turn)
	testing.expect_value(t, work.serial, 0)

	worker_bind_failed(&worker, mln_style.error_failed("refused"), &turn)
	testing.expect_value(t, shared.state.lifecycle, Render_Session_State.Failed)
	for session_queue_has_pending(&shared.queue) {
		session_queue_run_one(&shared.queue, &worker)
	}
	expect_results(t, shared, {1, 2, 3, 4, 5}, {.Superseded, .Failed, .Failed, .Failed, .Failed})
	testing.expect_value(t, work.results, 5)
	testing.expect_value(t, work.serial, 4)
	testing.expect_value(t, shared.state.pending_demands, 0)
	testing.expect_value(t, woken, 0)
	outbox_send(&turn)
	outbox_send(&worker.outbox)
	testing.expect_value(t, woken, 1)
}

// A core worker leaves off after work that a demand waits behind, so that the
// demand and the work after it come in a turn of their own; a caller's service
// goes on.
@(test)
port__render__worker__work_ahead_of_a_demand_ends_a_core_workers_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	for driver in ([2]Driver{.Core_Worker, .Caller_Thread}) {
		shared := session_without_target()
		defer support.arc_release(shared)
		shared.driver = driver
		worker := failed_worker(shared, mln_style.error_failed("no device"))
		defer worker_destroy(&worker)
		turn := outbox_make()
		defer outbox_destroy(&turn)
		ran := 0
		for _ in 0 ..< 2 {
			work := support.task_make(&ran, proc(ran: ^^int, _: Worker_After_Earlier_Work_Task) {ran^^ += 1})
			worker_after_earlier_work(&worker, 0, work, &turn)
		}
		worker_demand(&worker, counted_demand(shared, .Force, 1), &turn)
		testing.expect_value(t, ran, 0)
		// The map refused the session, so its work doesn't wait to be bound.
		worker.unbound = true
		worker_run_queued(&worker, &turn)
		testing.expect_value(t, ran, 1 if driver == .Core_Worker else 2)
		worker.yielding = false
		worker_run_queued(&worker, &turn)
		testing.expect_value(t, ran, 2)
		testing.expect_value(t, shared.state.pending_demands, 1)
	}
}

// Runs `send` on `map_` and expects that its command succeeds.
expect_done :: proc(
	t: ^testing.T,
	map_: ^Map,
	$T: typeid,
	send: proc(map_: ^Map, reply: Reply(T)) -> mln_style.Error,
	loc := #caller_location,
) -> bool {
	Sender :: support.Sender(bool)
	tx, rx := support.channel_make(bool)
	defer support.receiver_destroy(&rx)
	err := send(map_, reply_callback(support.task_make(tx, proc(tx: ^Sender, result: Reply_Result(T)) {
				assert(support.sender_send(tx^, result.err == nil))
			}, proc(tx: ^Sender) {
				support.sender_destroy(tx)
			})))
	done := false
	if err == nil {
		done, _ = support.receiver_recv(rx)
	}
	return testing.expect(t, done, loc = loc)
}

// A barrier that ends a demand asks the host for another when the session has an
// update that no frame shows: the demand held its wake back.
@(test)
port__render__worker__a_barrier_wakes_for_the_update_of_the_demand_it_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	// The runtime's thread frees its memory after the runtime is gone.
	context.allocator = support.process_allocator()

	options: mln_engine.Context_Options
	runtime_, err := runtime_make(&options)
	if !testing.expect(t, err == nil) do return
	defer runtime_destroy(&runtime_)
	map_, map_err := runtime_create_map(&runtime_, MAP_OPTIONS_DEFAULT, reply_ignore(Applied))
	if !testing.expect(t, map_err == nil) do return
	defer map_destroy(&map_)
	redraws := 0 // atomic
	DEPTH :: 2
	target := mln_engine.Map_Target_Exported {
		size = {width = 16, height = 16},
		ring = {depth = DEPTH, kinds = {.Io_Surface, .Dma_Buf, .Opaque_Fd}},
	}
	tx, rx := support.channel_make(bool)
	defer support.receiver_destroy(&rx)
	Sender :: support.Sender(bool)
	attach_err := map_attach_target(
		&map_,
		target,
		{redraw_wake = support.arc_closure_create(&redraws, proc(env: rawptr) {
					sync.atomic_add_explicit((^^int)(env)^, 1, .Seq_Cst)
				})},
		reply_callback(support.task_make(tx, proc(tx: ^Sender, result: Reply_Result(struct {})) {
				assert(result.err == nil || result.err.kind == .Unsupported)
				assert(support.sender_send(tx^, result.err == nil))
			}, proc(tx: ^Sender) {
				support.sender_destroy(tx)
			})),
	)
	attached := false
	if attach_err == nil {
		attached, _ = support.receiver_recv(rx)
	} else if !testing.expect_value(t, attach_err.kind, mln_style.Error_Kind.Unsupported) {
		return
	}
	if !attached {
		log.info("skipped: the device exports no ring")
		return
	}

	red :: proc(map_: ^Map, reply: Reply(Applied)) -> mln_style.Error {
		return map_set_style_json(
			map_,
			`{"version":8,"sources":{},"layers":[{"id":"b","type":"background","paint":{"background-color":"red"}}]}`,
			reply,
		)
	}
	if !expect_done(t, &map_, Applied, red) do return
	// The host holds every texture of the ring, so the next demand waits.
	held: [DEPTH]Acquired_Frame
	defer for &frame in held {
		acquired_frame_destroy(&frame)
	}
	for &frame, i in held {
		if !testing.expect(t, map_demand_frame(&map_, {mode = .Force, token = u64(i)}) == nil) do return
		if !expect_done(t, &map_, struct {}, map_render_barrier) do return
		acquired, some, frame_err := map_acquire_frame(&map_)
		if !testing.expect(t, frame_err == nil && some) do return
		frame = acquired
	}
	if !expect_done(t, &map_, Applied, map_request_repaint) do return
	if !expect_done(t, &map_, struct {}, map_render_barrier) do return
	before := sync.atomic_load_explicit(&redraws, .Seq_Cst)
	testing.expect(t, map_demand_frame(&map_, {mode = .If_Changed, token = 10}) == nil)
	for _ in 0 ..< 2 {
		if !expect_done(t, &map_, struct {}, map_render_barrier) do return
	}
	testing.expect_value(t, sync.atomic_load_explicit(&redraws, .Seq_Cst), before + 1)
	results, results_err := map_drain_frame_results(&map_)
	testing.expect(t, results_err == nil)
	defer {
		support.destroy_list(&results, mln_engine.frame_result_destroy)
	}
	if testing.expect_value(t, len(results), DEPTH + 1) {
		testing.expect_value(t, results[DEPTH].origin, mln_engine.Demand_Origin(u64(10)))
		testing.expect_value(t, results[DEPTH].disposition, mln_engine.Frame_Disposition.No_Update)
	}
	expect_done(t, &map_, struct {}, map_dispose)
}
