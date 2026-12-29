#+test
#+private file
package mln_engine

import "base:runtime"
import "core:container/handle_map"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// A task that does nothing, `|()| {}`.
noop :: proc() -> support.Task(^struct{}) {
	return support.task_from_proc(proc(_: ^struct{}) {})
}

// A task that pushes `value` to the state, `move |state| state.push(value)`.
push :: proc(value: $T) -> support.Task(^[dynamic]T) {
	return support.task_make(value, proc(value: ^T, state: ^[dynamic]T) {
		append(state, value^)
	})
}

expect_state :: proc(t: ^testing.T, state: [dynamic]$T, expected: []T, loc := #caller_location) {
	testing.expectf(t, slice.equal(state[:], expected), "state is %v, not %v", state, expected, loc = loc)
}

// A waker that adds one to `wakes`, which outlives the queue.
counting_waker :: proc(wakes: ^int) -> ^Queue_Waker {
	return support.arc_closure_create(wakes, proc(env: rawptr) {
		sync.atomic_add_explicit((^^int)(env)^, 1, .Seq_Cst)
	})
}

// A waker that sends to `wake`, which it owns.
sending_waker :: proc(wake: support.Sender(struct {})) -> ^Queue_Waker {
	return support.arc_closure_create(wake, proc(env: rawptr) {
			assert(support.sender_send((^support.Sender(struct {}))(env)^))
		}, support.sender_destroy)
}

@(test)
exec__queue__tests__tasks_run_in_order_with_the_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make([dynamic]u32)
	defer queue_destroy(&tasks)
	for i in u32(0) ..< 5 {
		queue_post(&tasks, push(i))
	}
	state := make([dynamic]u32)
	defer delete(state)
	testing.expect(t, queue_run_once(&tasks, &state))
	expect_state(t, state, {0, 1, 2, 3, 4})
	testing.expect(t, !queue_run_once(&tasks, &state))
}

@(test)
exec__queue__tests__a_task_posted_by_a_task_runs_in_the_same_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(u32)
	defer queue_destroy(&tasks)
	again := queue_clone(&tasks)
	queue_post(&tasks, support.task_make(again, proc(again: ^Queue(u32), count: ^u32) {
			count^ += 1
			queue_post(again, support.task_from_proc(proc(count: ^u32) {count^ += 1}))
		}, proc(again: ^Queue(u32)) {
			queue_destroy(again)
		}))
	count := u32(0)
	queue_run_once(&tasks, &count)
	testing.expect_value(t, count, 2)
}

@(test)
exec__queue__tests__a_budgeted_turn_yields_and_wakes_for_the_tasks_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	Slow_Task :: struct {
		clock: ^mln_style.Held_Clock,
		takes: time.Duration,
	}

	tasks := queue_make([dynamic]u8)
	defer queue_destroy(&tasks)
	start := mln_style.clock_now(nil)
	budget := 8 * time.Millisecond
	clock := mln_style.Held_Clock {
		now = start,
	}
	queue_post_at(&tasks, start, push(u8(1)))
	queue_post(&tasks, support.task_make(Slow_Task{&clock, budget}, proc(task: ^Slow_Task, state: ^[dynamic]u8) {
			append(state, 2)
			mln_style.held_clock_advance(task.clock, task.takes)
		}))
	queue_post(&tasks, push(u8(3)))
	queue_post_at(&tasks, time.tick_add(start, HOUR), push(u8(4)))
	wakes := 0
	queue_set_waker(&tasks, counting_waker(&wakes))

	state := make([dynamic]u8)
	defer delete(state)
	testing.expect(t, queue_run_for_by(&tasks, &state, budget, &clock))
	expect_state(t, state, {1, 2})
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)

	testing.expect(t, queue_run_for_by(&tasks, &state, 0, &clock))
	expect_state(t, state, {1, 2, 3})
	testing.expectf(
		t,
		sync.atomic_load_explicit(&wakes, .Seq_Cst) == 1,
		"a future timer does not need an immediate wake",
	)
}

// Long enough that no timed task posted for it falls due while a test runs.
HOUR :: 3600 * time.Second

@(test)
exec__queue__tests__timed_tasks_run_once_due_earliest_first_before_the_turns_tasks :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make([dynamic]string)
	defer queue_destroy(&tasks)
	queue_post_after(&tasks, 3 * HOUR, push("last"))
	queue_post_after(&tasks, 2 * HOUR, push("second"))
	queue_post_after(&tasks, HOUR, push("first"))
	queue_post(&tasks, push("task"))
	first, has_first := queue_next_deadline(&tasks)
	testing.expect(t, has_first, "the first's deadline")
	// Of the tasks due at once, the first posted runs first.
	queue_post_at(&tasks, first, push("first too"))
	state := make([dynamic]string)
	defer delete(state)
	queue_run_once(&tasks, &state)
	expect_state(t, state, {"task"})
	queue_post(&tasks, push("task"))
	// An hour after the first is due, the second is too, and the last isn't.
	queue_run_once_at(&tasks, &state, time.tick_add(first, HOUR))
	expect_state(t, state, {"task", "first", "first too", "second", "task"})
	last, has_last := queue_next_deadline(&tasks)
	testing.expect(t, has_last && time.tick_diff(time.tick_add(first, HOUR), last) > 0)
}

// Counts its drop in `dropped`, which outlives the queue.
Counted :: struct {
	dropped: ^int,
}

counted_destroy :: proc(self: ^Counted) {
	if self.dropped != nil {
		sync.atomic_add_explicit(self.dropped, 1, .Seq_Cst)
	}
	self^ = {}
}

@(test)
exec__queue__tests__a_cancelled_timed_task_drops_and_never_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := 0
	tasks := queue_make([dynamic]string)
	defer queue_destroy(&tasks)
	counted := Counted{&dropped}
	cancelled := queue_post_after(
		&tasks,
		0,
		support.task_make(counted, proc(counted: ^Counted, state: ^[dynamic]string) {
				counted_destroy(counted)
				append(state, "cancelled")
			}, counted_destroy),
	)
	kept := queue_post_after(&tasks, 0, push("kept"))
	queue_cancel(&tasks, cancelled)
	testing.expectf(t, sync.atomic_load_explicit(&dropped, .Seq_Cst) == 1, "the cancel drops the task")
	state := make([dynamic]string)
	defer delete(state)
	queue_run_once(&tasks, &state)
	expect_state(t, state, {"kept"})
	// A key whose task ran, or that was cancelled, names nothing.
	queue_cancel(&tasks, kept)
	queue_cancel(&tasks, cancelled)
	testing.expect(t, !queue_run_once(&tasks, &state))
}

@(test)
exec__queue__tests__next_deadline_and_has_pending_skip_cancelled_tasks :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	queue_post_after(&tasks, HOUR, noop())
	later, has_later := queue_next_deadline(&tasks)
	testing.expect(t, has_later)
	// A delay past what a `time.Tick` holds never comes.
	queue_post_after(&tasks, max(time.Duration), noop())
	expect_present(t, queue_next_deadline(&tasks), later)
	due := queue_post_after(&tasks, 0, noop())
	testing.expect(t, queue_has_pending(&tasks))
	queue_cancel(&tasks, due)
	expect_present(t, queue_next_deadline(&tasks), later)
	testing.expect(t, !queue_has_pending(&tasks))
	state: struct{}
	testing.expect(t, !queue_run_once(&tasks, &state))
}

// A park waits on the platform's clock until the next live timed task is due:
// on a slow machine it returns later, never sooner.
@(test)
exec__queue__tests__a_park_returns_once_the_next_live_timed_task_is_due :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	cancelled := queue_post_after(&tasks, 0, noop())
	queue_cancel(&tasks, cancelled)
	queue_post_after(&tasks, 10 * time.Millisecond, noop())
	// The posts signalled the queue, so the first park returns at once.
	queue_park(&tasks)
	queue_park(&tasks)
	testing.expect(t, queue_has_pending(&tasks))
}

@(test)
exec__queue__tests__a_park_returns_at_its_bound_before_the_next_timed_task :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	// The deadline of a task that ran: a time that has passed.
	queue_post_after(&tasks, 0, noop())
	passed, has_passed := queue_next_deadline(&tasks)
	testing.expect(t, has_passed)
	state: struct{}
	queue_run_once(&tasks, &state)
	queue_post_after(&tasks, HOUR, noop())
	queue_park(&tasks)
	queue_park_until(&tasks, passed)
	testing.expect(t, !queue_has_pending(&tasks))
}

@(test)
exec__queue__tests__cancelled_deadlines_stay_bounded_by_the_waiting_tasks :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	kept := make([dynamic]Timed_Task)
	defer delete(kept)
	for _ in 0 ..< 10 {
		append(&kept, queue_post_after(&tasks, HOUR, noop()))
	}
	for _ in 0 ..< 10_000 {
		task := queue_post_after(&tasks, HOUR, noop())
		queue_cancel(&tasks, task)
	}
	sync.guard(&tasks.inner.mutex)
	state := &tasks.inner.state
	testing.expect_value(t, int(handle_map.dynamic_len(state.timed)), len(kept))
	testing.expect(t, len(state.deadlines.queue) <= 2 * len(kept) + CANCELLED_SLACK + 1)
}

@(test)
exec__queue__tests__run_returns_after_the_turn_of_its_stop_and_runs_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(u32)
	defer queue_destroy(&tasks)
	queue_post(&tasks, support.task_from_proc(proc(count: ^u32) {count^ += 1}))
	queue_stop(&tasks)
	queue_post(&tasks, support.task_from_proc(proc(count: ^u32) {count^ += 10}))
	count := u32(0)
	queue_run(&tasks, &count)
	testing.expect_value(t, count, 11)
	testing.expect(t, queue_is_stopped(&tasks))
	queue_stop(&tasks)
	queue_post(&tasks, support.task_from_proc(proc(count: ^u32) {count^ += 100}))
	queue_run(&tasks, &count)
	testing.expect_value(t, count, 111)
}

@(test)
exec__queue__tests__run_from_another_thread_waits_for_its_tasks :: proc(t: ^testing.T) {
	testkit.begin(t)
	Runner :: struct {
		handle: Queue(u32), // Owned.
		count:  u32,
	}
	tasks := queue_make(u32)
	defer queue_destroy(&tasks)
	runner := Runner {
		handle = queue_clone(&tasks),
	}
	running := thread.create_and_start_with_poly_data(&runner, proc(runner: ^Runner) {
			queue_run(&runner.handle, &runner.count)
			queue_destroy(&runner.handle)
		}, init_context = context)
	for _ in 0 ..< 10 {
		queue_post(&tasks, support.task_from_proc(proc(count: ^u32) {count^ += 1}))
	}
	queue_post_after(&tasks, 5 * time.Millisecond, support.task_from_proc(proc(count: ^u32) {count^ += 100}))
	queue_post_after(&tasks, 10 * time.Millisecond, support.task_from_proc(proc(_: ^u32) {}))
	stop := queue_clone(&tasks)
	queue_post_after(&tasks, 10 * time.Millisecond, support.task_make(stop, proc(stop: ^Queue(u32), _: ^u32) {
			queue_stop(stop)
		}, proc(stop: ^Queue(u32)) {
			queue_destroy(stop)
		}))
	thread.join(running)
	thread.destroy(running)
	testing.expect_value(t, runner.count, 110)
}

// Tells by its references whether what holds it is gone.
Token :: struct {
	using arc: support.Arc,
}

token_release :: proc(token: ^^Token) {
	support.arc_release(token^)
	token^ = nil
}

// The state of the worker under test: its drop reports whether its queue was
// closed by then.
Worker :: struct {
	queue:  Queue(Worker), // Owned.
	closed: support.Sender(bool), // Owned.
}

worker_destroy :: proc(self: ^Worker) {
	support.sender_send(self.closed, queue_is_closed(&self.queue))
	queue_destroy(&self.queue)
	support.sender_destroy(&self.closed)
}

// The context of a thread whose panic a test looks for in its child's output:
// a library thread's, whose panic writes its message and then ends the process.
// The test runner's own only queues the message, and the runner may end the
// process, for a panic on a thread it doesn't know, before it writes it.
worker_context :: proc() -> runtime.Context {
	return support.thread_context(context.allocator)
}

a_worker_closes_its_queue_before_dropping_state :: proc(t: ^testing.T, panics: bool) {
	Run :: struct {
		own: Queue(Worker), // Owned.
		tx:  support.Sender(bool), // Owned: until the state takes it.
	}
	tasks := queue_make(Worker)
	defer queue_destroy(&tasks)
	tx, closed := support.channel_make(bool)
	defer support.receiver_destroy(&closed)
	waiting := support.arc_create(Token{})
	weak := support.arc_downgrade(waiting)
	defer support.weak_release(&weak)
	queue_post_after(&tasks, HOUR, support.task_make(waiting, proc(waiting: ^^Token, _: ^Worker) {
				token_release(waiting)
			}, token_release))
	if panics {
		queue_post(&tasks, support.task_from_proc(proc(_: ^Worker) {panic("task failed")}))
	} else {
		queue_stop(&tasks)
	}
	run := Run {
		own = queue_clone(&tasks),
		tx  = tx,
	}
	running := thread.create_and_start_with_poly_data(&run, proc(run: ^Run) {
			worker := Worker{queue_clone(&run.own), run.tx}
			queue_run_until_closed(&run.own, &worker)
			worker_destroy(&worker)
			queue_destroy(&run.own)
		}, init_context = worker_context())
	thread.join(running)
	thread.destroy(running)
	is_closed, ok, _ := support.receiver_try_recv(closed)
	testing.expect(t, ok && is_closed)
	testing.expect(t, support.weak_upgrade(weak) == nil)
	effect, rejected := queue_try_post(&tasks, support.task_from_proc(proc(_: ^Worker) {}))
	task, closed_queue := rejected.?
	testing.expect(t, closed_queue)
	support.task_discard(&task)
	post_effect_destroy(&effect)
}

// A task's panic ends the process: the test `name` reruns itself in a child
// process, which must die with `message`.
expect_child_panics :: proc(t: ^testing.T, name, message: string, loc := #caller_location) {
	run, ok := testkit.child_run(t, {name}, loc = loc)
	if !ok {
		return
	}
	testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output, loc = loc)
	testing.expectf(t, strings.contains(run.output, message), "the child printed:\n%s", run.output, loc = loc)
}

@(test)
exec__queue__tests__a_worker_closes_its_queue_before_dropping_state__case_1_stop :: proc(t: ^testing.T) {
	testkit.begin(t)
	a_worker_closes_its_queue_before_dropping_state(t, false)
}

@(test)
exec__queue__tests__a_worker_closes_its_queue_before_dropping_state__case_2_task_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		a_worker_closes_its_queue_before_dropping_state(t, true)
		return
	}
	expect_child_panics(t, #procedure, "task failed")
}

@(test)
exec__queue__tests__a_worker_closes_its_queue_if_initialization_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		tasks := queue_make(struct {})
		defer queue_destroy(&tasks)
		own := queue_clone(&tasks)
		running := thread.create_and_start_with_poly_data(&own, proc(own: ^Queue(struct {})) {
				state_make :: proc() -> struct{} {panic("initialization failed")}
				state := state_make()
				queue_run_until_closed(own, &state)
				queue_destroy(own)
			}, init_context = worker_context())
		thread.join(running)
		thread.destroy(running)
		return
	}
	expect_child_panics(t, #procedure, "initialization failed")
}

@(test)
exec__queue__tests__a_closed_queue_drops_what_waits_and_what_comes :: proc(t: ^testing.T) {
	testkit.begin(t)
	Waiting :: struct {
		waiting: Counted,
		own:     Queue(struct {}),
	}
	// A task that owns `counted`, `move |()| drop(counted)`.
	holding :: proc(counted: Counted) -> support.Task(^struct{}) {
		return support.task_make(counted, proc(counted: ^Counted, _: ^struct{}) {}, counted_destroy)
	}
	dropped := 0
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	waiting, timed := Counted{&dropped}, Counted{&dropped}
	// Each task holds a handle to its own queue.
	own := queue_clone(&tasks)
	queue_post(
		&tasks,
		support.task_make(Waiting{waiting, own}, proc(captured: ^Waiting, _: ^struct{}) {}, proc(captured: ^Waiting) {
				counted_destroy(&captured.waiting)
				queue_destroy(&captured.own)
			}),
	)
	queue_post_after(&tasks, HOUR, holding(timed))
	queue_close(&tasks)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 2)
	late, late_timed := Counted{&dropped}, Counted{&dropped}
	queue_post(&tasks, holding(late))
	queue_post_after(&tasks, 0, holding(late_timed))
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 4)
	expect_absent(t, queue_next_deadline(&tasks))
	state: struct{}
	testing.expect(t, !queue_run_once(&tasks, &state))
	weak := queue_downgrade(&tasks)
	defer weak_queue_destroy(&weak)
	queue_destroy(&tasks)
	upgraded, alive := weak_queue_upgrade(&weak)
	testing.expect(t, !alive)
	queue_destroy(&upgraded)
}

@(test)
exec__queue__tests__a_deferred_post_wakes_only_when_finished :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	wake, woken := support.channel_make(struct {})
	defer support.receiver_destroy(&woken)
	queue_set_waker(&tasks, sending_waker(wake))
	post := queue_post_deferred(&tasks, noop())
	_, received, _ := support.receiver_try_recv(woken)
	testing.expect(t, !received)
	post_effect_finish(post)
	_, received, _ = support.receiver_try_recv(woken)
	testing.expect(t, received)
}

// A task that owns `held`, `move |()| drop(held)`.
holding_token :: proc(held: ^Token) -> support.Task(^struct{}) {
	return support.task_make(held, proc(held: ^^Token, _: ^struct{}) {}, token_release)
}

@(test)
exec__queue__tests__a_rejected_task_lives_until_the_post_is_finished :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	queue_close(&tasks)
	held := support.arc_create(Token{})
	weak := support.arc_downgrade(held)
	defer support.weak_release(&weak)
	post := queue_post_deferred(&tasks, holding_token(held))
	upgraded := support.weak_upgrade(weak)
	testing.expect(t, upgraded != nil)
	support.arc_release(upgraded)
	post_effect_finish(post)
	testing.expect(t, support.weak_upgrade(weak) == nil)
}

@(test)
exec__queue__tests__a_deferred_post_does_not_keep_a_removed_waker_alive :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	wake, woken := support.channel_make(struct {})
	defer support.receiver_destroy(&woken)
	queue_set_waker(&tasks, sending_waker(wake))
	post := queue_post_deferred(&tasks, noop())
	queue_set_waker(&tasks, nil)
	_, received, disconnected := support.receiver_try_recv(woken)
	testing.expect(t, !received && disconnected)
	post_effect_finish(post)
}

@(test)
exec__queue__tests__a_deferred_post_does_not_wake_a_replacement :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	queue_set_waker(&tasks, support.arc_closure_from_proc(proc(env: rawptr) {panic("retired waker")}))
	post := queue_post_deferred(&tasks, noop())
	queue_set_waker(&tasks, support.arc_closure_from_proc(proc(env: rawptr) {panic("replacement waker")}))
	post_effect_finish(post)
}

@(test)
exec__queue__tests__a_deferred_post_needs_no_wake_after_the_queue_drains :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(u32)
	defer queue_destroy(&tasks)
	queue_set_waker(&tasks, support.arc_closure_from_proc(proc(env: rawptr) {panic("the queue already drained")}))
	post := queue_post_deferred(&tasks, support.task_from_proc(proc(count: ^u32) {count^ += 1}))
	count := u32(0)
	queue_run_once(&tasks, &count)
	testing.expect_value(t, count, 1)
	post_effect_finish(post)
}

@(test)
exec__queue__tests__the_waker_hears_of_posts_and_wakes :: proc(t: ^testing.T) {
	testkit.begin(t)
	woken := 0
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	queue_set_waker(&tasks, counting_waker(&woken))
	queue_post(&tasks, noop())
	queue_wake(&tasks)
	queue_post_after(&tasks, 60 * time.Second, noop())
	testing.expect_value(t, sync.atomic_load_explicit(&woken, .Seq_Cst), 3)
	testing.expect(t, queue_has_pending(&tasks))
	state: struct{}
	queue_run_once(&tasks, &state)
	testing.expect(t, !queue_has_pending(&tasks))
}

@(test)
port__exec__queue__drops_the_tasks_it_never_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	holding :: proc(dropped: ^int) -> support.Task(^struct{}) {
		return support.task_make(Counted{dropped}, proc(_: ^Counted, _: ^struct{}) {}, counted_destroy)
	}
	dropped := 0

	// The last handle drops what waits, and the waker.
	tasks := queue_make(struct {})
	queue_post(&tasks, holding(&dropped))
	queue_post_after(&tasks, HOUR, holding(&dropped))
	wake, woken := support.channel_make(struct {})
	defer support.receiver_destroy(&woken)
	queue_set_waker(&tasks, sending_waker(wake))
	again := queue_clone(&tasks)
	queue_destroy(&tasks)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 0)
	queue_destroy(&again)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 2)
	_, received, disconnected := support.receiver_try_recv(woken)
	testing.expect(t, !received && disconnected)

	// A deadline that never comes drops its task at once.
	tasks = queue_make(struct {})
	defer queue_destroy(&tasks)
	queue_post_after(&tasks, max(time.Duration), holding(&dropped))
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 3)

	// A rejected task drops with its post, finished or not.
	queue_close(&tasks)
	post := queue_post_deferred(&tasks, holding(&dropped))
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 3)
	post_effect_destroy(&post)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 4)
	post_effect_destroy(&post)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 4)
}

@(test)
port__exec__queue__an_effect_drops_its_value_once_when_finished_or_destroyed :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := 0
	post := post_effect_destroy_later(Counted{&dropped}, counted_destroy)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 0)
	post_effect_finish(post)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 1)
	post = post_effect_destroy_later(Counted{&dropped}, counted_destroy)
	post_effect_destroy(&post)
	testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Seq_Cst), 2)
	post_effect_finish({})

	// An unfinished post wakes nothing.
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	wakes := 0
	queue_set_waker(&tasks, counting_waker(&wakes))
	post = queue_post_deferred(&tasks, noop())
	post_effect_destroy(&post)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 0)
}

@(test)
port__exec__queue__run_one_runs_one_task :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make([dynamic]u8)
	defer queue_destroy(&tasks)
	queue_post(&tasks, push(u8(2)))
	queue_post(&tasks, push(u8(3)))
	queue_post_after(&tasks, 0, push(u8(1)))
	state := make([dynamic]u8)
	defer delete(state)
	testing.expect(t, queue_run_one(&tasks, &state))
	expect_state(t, state, {1})
	testing.expect(t, queue_run_one(&tasks, &state))
	expect_state(t, state, {1, 2})
	testing.expect(t, queue_run_one(&tasks, &state))
	expect_state(t, state, {1, 2, 3})
	testing.expect(t, !queue_run_one(&tasks, &state))
}

// A timed task due at the very time that a budgeted turn ends is ready to run:
// the turn wakes the host for it.
@(test)
port__exec__queue__a_budgeted_turn_wakes_for_a_timed_task_due_as_it_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make([dynamic]u8)
	defer queue_destroy(&tasks)
	start := mln_style.clock_now(nil)
	queue_post_at(&tasks, start, push(u8(1)))
	queue_post_at(&tasks, start, push(u8(2)))
	wakes := 0
	queue_set_waker(&tasks, counting_waker(&wakes))
	state := make([dynamic]u8)
	defer delete(state)
	held := mln_style.Held_Clock {
		now = start,
	}
	testing.expect(t, queue_run_for_by(&tasks, &state, 0, &held))
	expect_state(t, state, {1})
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
}

// A park with a bound returns once a timed task before the bound is due.
@(test)
port__exec__queue__a_park_returns_for_a_timed_task_before_its_bound :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(struct {})
	defer queue_destroy(&tasks)
	queue_post_after(&tasks, time.Millisecond, noop())
	// The post signalled the queue, so the first park returns at once.
	queue_park(&tasks)
	queue_park_until(&tasks, time.tick_add(mln_style.clock_now(nil), HOUR))
	testing.expect(t, queue_has_pending(&tasks))
}

// A run goes on until a stop task of its own, whatever ended the run before.
@(test)
port__exec__queue__a_run_waits_for_its_own_stop :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make(u32)
	defer queue_destroy(&tasks)
	queue_stop(&tasks)
	count := u32(0)
	queue_run(&tasks, &count)
	testing.expect(t, queue_is_stopped(&tasks))
	stop := queue_clone(&tasks)
	queue_post_after(&tasks, time.Millisecond, support.task_make(stop, proc(stop: ^Queue(u32), count: ^u32) {
			count^ += 1
			queue_stop(stop)
		}, proc(stop: ^Queue(u32)) {
			queue_destroy(stop)
		}))
	queue_run(&tasks, &count)
	testing.expect_value(t, count, 1)
}

// Each wake ends one park, and a turn follows it: a queue without work parks
// between them.
@(test)
port__exec__queue__each_wake_brings_one_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	WAKES :: 200
	Runner :: struct {
		handle: Queue(Runner), // Owned.
		turned: support.Sender(struct {}), // Owned.
		turns:  int,
	}
	tasks := queue_make(Runner)
	defer queue_destroy(&tasks)
	turned, turns := support.channel_make(struct {})
	defer support.receiver_destroy(&turns)
	runner := Runner {
		handle = queue_clone(&tasks),
		turned = turned,
	}
	running := thread.create_and_start_with_poly_data(&runner, proc(runner: ^Runner) {
			queue_run_with(&runner.handle, runner, proc(runner: ^Runner) {
				runner.turns += 1
				_ = support.sender_send(runner.turned)
			})
			queue_destroy(&runner.handle)
			support.sender_destroy(&runner.turned)
		}, init_context = context)
	for _ in 0 ..< WAKES {
		_, ok := support.receiver_recv(turns)
		testing.expect(t, ok)
		queue_wake(&tasks)
	}
	_, ok := support.receiver_recv(turns)
	testing.expect(t, ok)
	queue_stop(&tasks)
	thread.join(running)
	thread.destroy(running)
	// The first turn, one for each wake, and the one that runs the stop.
	testing.expect_value(t, runner.turns, WAKES + 2)
}

// A worker's temp memory is reset after each of its turns.
@(test)
port__exec__queue__a_worker_resets_its_temp_memory_each_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The queue, and the temp memory in use as each of its two turns began.
	State :: struct {
		own:  Queue(State), // Owned.
		used: ^[2]uint,
	}
	fill :: proc() -> uint {
		used := runtime.global_default_temp_allocator_data.arena.total_used
		_ = make([]u8, 100, context.temp_allocator)
		return used
	}
	used := [2]uint{1, 2}
	tasks := queue_make(State)
	defer queue_destroy(&tasks)
	queue_post(
		&tasks,
		support.task_from_proc(
			proc(state: ^State) {
				state.used[0] = fill()
				// A turn takes the timed tasks before the others, so this one runs in
				// the next.
				queue_post_after(&state.own, 0, support.task_from_proc(proc(state: ^State) {
						state.used[1] = fill()
						queue_stop(&state.own)
					}))
			},
		),
	)
	worker, err := spawn("worker", support.job_make(State{queue_clone(&tasks), &used}, proc(captured: ^State) {
			queue_run_until_closed(&captured.own, captured)
		}, proc(captured: ^State) {
			queue_destroy(&captured.own)
		}))
	testing.expect(t, err == platform.NO_ERROR)
	_ = join_handle_join(worker)
	testing.expect_value(t, used, [2]uint{0, 0})
}

// `queue_run_for` measures its budget itself: without one it still runs a task a turn, and wakes the host for the others.
@(test)
port__exec__queue__a_turn_without_a_budget_runs_one_task :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks := queue_make([dynamic]u8)
	defer queue_destroy(&tasks)
	queue_post(&tasks, push(u8(1)))
	queue_post(&tasks, push(u8(2)))
	wakes := 0
	queue_set_waker(&tasks, counting_waker(&wakes))
	state := make([dynamic]u8)
	defer delete(state)
	testing.expect(t, queue_run_for(&tasks, &state, 0))
	expect_state(t, state, {1})
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
	testing.expect(t, queue_run_for(&tasks, &state, 0))
	expect_state(t, state, {1, 2})
	testing.expect(t, !queue_run_for(&tasks, &state, 0))
}
