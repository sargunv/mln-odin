#+test
#+private file
package mln_engine

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:thread"

import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

when ODIN_OS == .Darwin {
	foreign import pthread "system:System"
} else {
	foreign import pthread "system:c"
}

@(default_calling_convention = "c")
foreign pthread {
	pthread_getname_np :: proc(thread: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno ---
}

// What a test's tasks borrow lives on its stack: the pool, whose destroy joins
// its workers, is destroyed first.

// A gate that closed tasks wait at.
Gate :: struct {
	mutex:  sync.Mutex,
	open:   bool, // guarded by mutex
	opened: sync.Cond,
}

gate_open :: proc(gate: ^Gate) {
	sync.mutex_lock(&gate.mutex)
	gate.open = true
	sync.mutex_unlock(&gate.mutex)
	sync.cond_broadcast(&gate.opened)
}

gate_wait :: proc(gate: ^Gate) {
	sync.guard(&gate.mutex)
	for !gate.open {
		sync.cond_wait(&gate.opened, &gate.mutex)
	}
}

// What the tasks push, in the order they ran.
Order :: struct {
	mutex:  sync.Mutex,
	values: [dynamic]int, // guarded by mutex. Owned.
}

order_push :: proc(self: ^Order, value: int) {
	sync.guard(&self.mutex)
	append(&self.values, value)
}

expect_order :: proc(t: ^testing.T, order: ^Order, expected: []int, loc := #caller_location) {
	sync.guard(&order.mutex)
	testing.expectf(t, slice.equal(order.values[:], expected), "%v is not %v", order.values, expected, loc = loc)
}

// `order.lock().push(value)` as a task.
pushing :: proc(order: ^Order, value: int) -> support.Job {
	Push :: struct {
		order: ^Order,
		value: int,
	}
	return support.job_make(Push{order, value}, proc(push: ^Push) {
		order_push(push.order, push.value)
	})
}

// `count.fetch_add(1)` as a task.
counting :: proc(count: ^int) -> support.Job {
	return support.job_make(count, proc(count: ^^int) {
		sync.atomic_add_explicit(count^, 1, .Seq_Cst)
	})
}

// `sender.send(())` as a task, which owns `sender`.
sending :: proc(sender: support.Sender(struct {})) -> support.Job {
	return support.job_make(sender, proc(sender: ^support.Sender(struct {})) {
		send(sender^)
	}, proc(sender: ^support.Sender(struct {})) {
		support.sender_destroy(sender)
	})
}

// `sender.send(()).unwrap()`.
send :: proc(sender: support.Sender(struct {})) {
	assert(support.sender_send(sender))
}

load :: proc(count: ^int) -> int {
	return sync.atomic_load_explicit(count, .Seq_Cst)
}

expect_recv :: proc(t: ^testing.T, receiver: support.Receiver(struct {}), loc := #caller_location) {
	_, ok := support.receiver_recv(receiver)
	testing.expect(t, ok, "every sender is gone", loc = loc)
}

// A `stop` for `pool_run_until` that returns `stops`.
stop_when :: proc(stops: ^bool) -> bool {
	return stops^
}

started_workers :: proc(pool: ^Pool) -> int {
	shared := pool.workers.shared
	sync.guard(&shared.threads_mutex)
	return len(shared.threads.ids)
}

joinable_workers :: proc(pool: ^Pool) -> int {
	shared := pool.workers.shared
	sync.guard(&shared.threads_mutex)
	return len(shared.threads.joined)
}

@(test)
exec__pool__tests__a_group_waits_for_its_tasks_on_the_workers :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		gate:    ^Gate,
		running: support.Sender(struct {}), // Owned.
		ended:   ^int,
	}
	gate: Gate
	ended := 0
	pool := pool_make(4)
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	running, run := support.channel_make(struct {})
	defer support.receiver_destroy(&run)
	defer support.sender_destroy(&running)
	for _ in 0 ..< 8 {
		captured := Captured{&gate, support.sender_clone(running), &ended}
		task_group_spawn(&group, support.job_make(captured, proc(captured: ^Captured) {
				send(captured.running)
				gate_wait(captured.gate)
				sync.atomic_add_explicit(captured.ended, 1, .Seq_Cst)
			}, proc(captured: ^Captured) {
				support.sender_destroy(&captured.running)
			}))
	}
	// Every worker runs a task, and four more wait in the queue, for the
	// workers or for the waiting thread.
	for _ in 0 ..< 4 {
		expect_recv(t, run)
	}
	// The gate opens while the wait waits, or before it begins: either way,
	// the wait returns after every task ends.
	opener := thread.create_and_start_with_poly_data(&gate, gate_open, init_context = context)
	testing.expect(t, task_group_wait(&group))
	testing.expect_value(t, load(&ended), 8)
	thread.join(opener)
	thread.destroy(opener)
}

@(test)
exec__pool__tests__workers_start_as_tasks_arrive_up_to_the_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		gate:    ^Gate,
		running: support.Sender(struct {}), // Owned.
	}
	gate: Gate
	pool := pool_make(3)
	defer pool_destroy(&pool)
	testing.expect_value(t, started_workers(&pool), 0)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	running, run := support.channel_make(struct {})
	defer support.receiver_destroy(&run)
	defer support.sender_destroy(&running)
	for _ in 0 ..< 5 {
		captured := Captured{&gate, support.sender_clone(running)}
		task_group_spawn(&group, support.job_make(captured, proc(captured: ^Captured) {
				send(captured.running)
				gate_wait(captured.gate)
			}, proc(captured: ^Captured) {
				support.sender_destroy(&captured.running)
			}))
	}
	for _ in 0 ..< 3 {
		expect_recv(t, run)
	}
	testing.expect_value(t, started_workers(&pool), 3)
	gate_open(&gate)
	testing.expect(t, task_group_wait(&group))
	testing.expect_value(t, started_workers(&pool), 3)
}

@(test)
exec__pool__tests__a_group_waits_for_the_tasks_its_tasks_spawn :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		inner:   Task_Group, // Owned.
		counter: ^int,
	}
	count := 0
	pool := pool_make(2)
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	captured := Captured{task_group_clone(&group), &count}
	task_group_spawn(&group, support.job_make(captured, proc(captured: ^Captured) {
			task_group_spawn(&captured.inner, counting(captured.counter))
		}, proc(captured: ^Captured) {
			task_group_destroy(&captured.inner)
		}))
	testing.expect(t, task_group_wait(&group))
	testing.expect_value(t, load(&count), 1)
}

// The captures of a task that says it started, then blocks until its sender
// drops.
Blocking :: struct {
	started: support.Sender(struct {}), // Owned.
	block:   support.Receiver(struct {}), // Owned.
	ended:   ^int, // nil for none.
}

blocking :: proc(captured: Blocking) -> support.Job {
	return support.job_make(captured, proc(captured: ^Blocking) {
		send(captured.started)
		_, _ = support.receiver_recv(captured.block)
		if captured.ended != nil {
			sync.atomic_add_explicit(captured.ended, 1, .Seq_Cst)
		}
	}, proc(captured: ^Blocking) {
		support.sender_destroy(&captured.started)
		support.receiver_destroy(&captured.block)
	})
}

@(test)
exec__pool__tests__a_wait_runs_queued_tasks_on_the_waiting_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Not atomic: the wait orders its accesses.
	ran_on: Maybe(int)
	pool := pool_make(1)
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	blocked, block := support.channel_make(struct {})
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	// Holds the one worker.
	pool_spawn(&pool, blocking({started = started, block = block}))
	expect_recv(t, start)
	task_group_spawn(&group, support.job_make(&ran_on, proc(on: ^^Maybe(int)) {
			on^^ = sync.current_thread_id()
		}))
	testing.expect(t, task_group_wait(&group))
	testing.expect_value(t, ran_on, sync.current_thread_id())
	support.sender_destroy(&blocked)
}

@(test)
exec__pool__tests__workers_visit_the_lanes_in_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := Order {
		values = make([dynamic]int),
	}
	defer delete(order.values)
	pool := pool_local()
	defer pool_destroy(&pool)
	busy, other := task_group_make(&pool), task_group_make(&pool)
	defer task_group_destroy(&busy)
	defer task_group_destroy(&other)
	for value in 0 ..< 3 {
		task_group_spawn(&busy, pushing(&order, value))
	}
	task_group_spawn(&other, pushing(&order, 10))
	pool_run_all(&pool)
	expect_order(t, &order, {0, 10, 1, 2})
}

@(test)
exec__pool__tests__a_local_pool_runs_when_its_host_runs_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := pool_local()
	defer pool_destroy(&pool)
	wakes := 0
	pool_set_waker(&pool, support.arc_closure_create(&wakes, proc(env: rawptr) {
			sync.atomic_add_explicit((^^int)(env)^, 1, .Seq_Cst)
		}))
	count := 0
	for _ in 0 ..< 3 {
		pool_spawn(&pool, counting(&count))
	}
	testing.expect_value(t, load(&wakes), 1)
	testing.expect_value(t, load(&count), 0)
	// A run that stops after each task runs one.
	stops := true
	testing.expect(t, pool_run_until(&pool, stop_when, &stops))
	testing.expect_value(t, load(&count), 1)
	stops = false
	testing.expect(t, !pool_run_until(&pool, stop_when, &stops))
	testing.expect_value(t, load(&count), 3)
	pool_spawn(&pool, support.job_from_proc(proc() {}))
	testing.expect_value(t, load(&wakes), 2)
}

// The captures of a task of the group `inner`.
Nested :: struct {
	inner: Task_Group, // Owned.
	order: ^Order,
}

nested_destroy :: proc(self: ^Nested) {
	task_group_destroy(&self.inner)
}

@(test)
exec__pool__tests__a_wait_on_a_local_pool_runs_the_group_and_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := Order {
		values = make([dynamic]int),
	}
	defer delete(order.values)
	pool := pool_local()
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	captured := Nested{task_group_clone(&group), &order}
	task_group_spawn(
		&group,
		support.job_make(
			captured,
			proc(captured: ^Nested) {
				order_push(captured.order, 1)
				// From a task of its own: it can't wait for itself.
				assert(task_group_wait(&captured.inner))
				order_push(captured.order, 3)
			},
			nested_destroy,
		),
	)
	task_group_spawn(&group, pushing(&order, 2))
	pool_spawn(&pool, pushing(&order, 4))
	testing.expect(t, task_group_wait(&group))
	expect_order(t, &order, {1, 2, 3})
	pool_run_all(&pool)
	expect_order(t, &order, {1, 2, 3, 4})
}

// A task that panics with `text`, `|| panic!(text)`.
panicking :: proc(text: string) -> support.Job {
	return support.job_make(text, proc(text: ^string) {
		panic(text^)
	})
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
exec__pool__tests__a_task_that_panics_still_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		pool := pool_make(1)
		defer pool_destroy(&pool)
		group := task_group_make(&pool)
		defer task_group_destroy(&group)
		task_group_spawn(&group, panicking("a task panicked"))
		done, finished := support.channel_make(struct {})
		defer support.receiver_destroy(&finished)
		task_group_spawn(&group, sending(done))
		expect_recv(t, finished)
		testing.expect(t, task_group_wait(&group))
		return
	}
	expect_child_panics(t, #procedure, "a task panicked")
}

@(test)
exec__pool__tests__a_task_that_panics_tells_the_panic_handler :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		pool := pool_make(1)
		defer pool_destroy(&pool)
		report, reported := support.channel_make(string, proc(message: ^string) {delete(message^)})
		defer support.receiver_destroy(&reported)
		pool_set_panic_handler(&pool, support.arc_closure_create(report, proc(env: rawptr, message: string) {
					assert(support.sender_send((^support.Sender(string))(env)^, strings.clone(message)))
				}, support.sender_destroy))
		pool_spawn(&pool, panicking("a task panicked"))
		message, _ := support.receiver_recv(reported)
		defer delete(message)
		testing.expect_value(t, message, "a task panicked")
		return
	}
	expect_child_panics(t, #procedure, "a task panicked")
}

@(test)
exec__pool__tests__a_wait_that_runs_a_task_that_panics_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	if testkit.in_child_run() {
		pool := pool_local()
		defer pool_destroy(&pool)
		group := task_group_make(&pool)
		defer task_group_destroy(&group)
		ran := 0
		task_group_spawn(&group, panicking("a task panicked"))
		task_group_spawn(&group, counting(&ran))
		task_group_spawn(&group, panicking("another task panicked"))
		testing.expect(t, task_group_wait(&group))
		testing.expect_value(t, load(&ran), 1)
		stops := false
		testing.expect(t, !pool_run_until(&pool, stop_when, &stops))
		return
	}
	expect_child_panics(t, #procedure, "a task panicked")
}

// The last owner of a pool may be one of its own tasks.
@(test)
exec__pool__tests__a_pool_dropped_by_its_own_task_stops :: proc(t: ^testing.T) {
	testkit.begin(t)
	Owner :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		pool:      Pool, // guarded by mutex. Owned.
	}
	Captured :: struct {
		owner: ^Owner, // Strong.
		done:  support.Sender(struct {}), // Owned.
	}
	// The pool's last thread may outlive the test, whose allocator it must not
	// use.
	context.allocator = support.process_allocator()
	pool := support.arc_create(Owner{pool = pool_make(2)}, proc(self: ^Owner) {
		pool_destroy(&self.pool)
	})
	done, dropped := support.channel_make(struct {})
	defer support.receiver_destroy(&dropped)
	owner := support.arc_clone(pool)
	sync.mutex_lock(&pool.mutex)
	spawner := pool_clone(&pool.pool)
	sync.mutex_unlock(&pool.mutex)
	support.arc_release(pool)
	pool_spawn(&spawner, support.job_make(Captured{owner, done}, proc(captured: ^Captured) {
			sync.mutex_lock(&captured.owner.mutex)
			taken := captured.owner.pool
			captured.owner.pool = {}
			sync.mutex_unlock(&captured.owner.mutex)
			pool_destroy(&taken)
			send(captured.done)
		}, proc(captured: ^Captured) {
			support.arc_release(captured.owner)
			support.sender_destroy(&captured.done)
		}))
	pool_destroy(&spawner)
	expect_recv(t, dropped)
}

@(test)
exec__pool__tests__a_serial_group_runs_its_tasks_one_at_a_time_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		active, overlapped: ^int,
		order:              ^Order,
		value:              int,
	}
	active, overlapped := 0, 0
	order := Order {
		values = make([dynamic]int),
	}
	defer delete(order.values)
	pool := pool_make(4)
	defer pool_destroy(&pool)
	group := task_group_serial(&pool)
	defer task_group_destroy(&group)
	gate, open := support.channel_make(struct {})
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	task_group_spawn(&group, blocking({started = started, block = open}))
	expect_recv(t, start)
	for value in 0 ..< 40 {
		captured := Captured{&active, &overlapped, &order, value}
		task_group_spawn(
			&group,
			support.job_make(
				captured,
				proc(captured: ^Captured) {
					if sync.atomic_add_explicit(captured.active, 1, .Seq_Cst) > 0 {
						sync.atomic_add_explicit(captured.overlapped, 1, .Seq_Cst)
					}
					order_push(captured.order, captured.value)
					sync.atomic_sub_explicit(captured.active, 1, .Seq_Cst)
					// A task that ran meanwhile has counted itself in `overlapped`.
				},
			),
		)
	}
	// While a task runs, the lane, which can't start another, is out of the
	// ring, and the queued tasks start no workers.
	shared := pool.workers.shared
	sync.mutex_lock(&shared.ring_mutex)
	lanes := shared.ring.lanes.len
	sync.mutex_unlock(&shared.ring_mutex)
	testing.expect_value(t, lanes, 0)
	testing.expect_value(t, started_workers(&pool), 1)
	support.sender_destroy(&gate)
	done, finished := support.channel_make(struct {})
	defer support.receiver_destroy(&finished)
	task_group_spawn(&group, sending(done))
	expect_recv(t, finished)
	expected: [40]int
	for &value, i in expected {
		value = i
	}
	expect_order(t, &order, expected[:])
	testing.expect_value(t, load(&overlapped), 0)
}

@(test)
exec__pool__tests__a_serial_task_spawns_into_its_group_behind_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := Order {
		values = make([dynamic]int),
	}
	defer delete(order.values)
	pool := pool_make(4)
	defer pool_destroy(&pool)
	group := task_group_serial(&pool)
	defer task_group_destroy(&group)
	captured := Nested{task_group_clone(&group), &order}
	task_group_spawn(&group, support.job_make(captured, proc(captured: ^Nested) {
				task_group_spawn(&captured.inner, pushing(captured.order, 2))
				order_push(captured.order, 1)
			}, nested_destroy))
	testing.expect(t, task_group_wait(&group))
	expect_order(t, &order, {1, 2})
}

@(test)
exec__pool__tests__a_wait_on_a_serial_group_runs_nothing_while_one_of_its_tasks_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		ended: ^int,
		saw:   ^Order,
	}
	ended := 0
	saw := Order {
		values = make([dynamic]int),
	}
	defer delete(saw.values)
	pool := pool_make(1)
	defer pool_destroy(&pool)
	group := task_group_serial(&pool)
	defer task_group_destroy(&group)
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	release, released := support.channel_make(struct {})
	task_group_spawn(&group, blocking({started = started, block = released, ended = &ended}))
	expect_recv(t, start)
	for _ in 0 ..< 3 {
		task_group_spawn(&group, support.job_make(Captured{&ended, &saw}, proc(captured: ^Captured) {
				before := load(captured.ended)
				order_push(captured.saw, before)
				sync.atomic_add_explicit(captured.ended, 1, .Seq_Cst)
			}))
	}
	// The first task ends while the wait waits, or before it begins.
	releaser := thread.create_and_start_with_poly_data(&release, proc(release: ^support.Sender(struct {})) {
			support.sender_destroy(release)
		}, init_context = context)
	testing.expect(t, task_group_wait(&group))
	expect_order(t, &saw, {1, 2, 3})
	thread.join(releaser)
	thread.destroy(releaser)
}

@(test)
exec__pool__tests__a_serial_group_on_a_local_pool_runs_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := Order {
		values = make([dynamic]int),
	}
	defer delete(order.values)
	pool := pool_local()
	defer pool_destroy(&pool)
	group := task_group_serial(&pool)
	defer task_group_destroy(&group)
	captured := Nested{task_group_clone(&group), &order}
	task_group_spawn(
		&group,
		support.job_make(
			captured,
			proc(captured: ^Nested) {
				order_push(captured.order, 1)
				// Its group's next task can't start while this one runs.
				assert(task_group_wait(&captured.inner))
				task_group_spawn(&captured.inner, pushing(captured.order, 5))
				order_push(captured.order, 2)
			},
			nested_destroy,
		),
	)
	// Pushes nothing; the tasks behind it still run.
	task_group_spawn(&group, support.job_from_proc(proc() {}))
	for value in ([]int{3, 4}) {
		task_group_spawn(&group, pushing(&order, value))
	}
	stops := true
	testing.expect(t, pool_run_until(&pool, stop_when, &stops))
	expect_order(t, &order, {1, 2})
	testing.expect(t, task_group_wait(&group))
	expect_order(t, &order, {1, 2, 3, 4, 5})
	stops = false
	testing.expect(t, !pool_run_until(&pool, stop_when, &stops))
}

@(test)
exec__pool__tests__a_pool_shut_down_while_a_clone_lives_stops_its_workers :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The forgotten clone keeps the pool's memory.
	context.allocator = support.process_allocator()
	pool := pool_make(2)
	defer pool_destroy(&pool)
	ran, first := support.channel_make(struct {})
	defer support.receiver_destroy(&first)
	pool_spawn(&pool, sending(ran))
	expect_recv(t, first)
	testing.expect_value(t, joinable_workers(&pool), 1)
	// As a renderer forgotten with its graphics holds its pool.
	_ = pool_clone(&pool)
	pool_shut_down(&pool)
	testing.expect_value(t, joinable_workers(&pool), 0)
	later, dropped := support.channel_make(struct {})
	defer support.receiver_destroy(&dropped)
	pool_spawn(&pool, sending(later))
	// The task drops at once, unrun.
	_, received := support.receiver_recv(dropped)
	testing.expect(t, !received, "a task ran after the shutdown")
}

// `move || pool.shut_down()` (or `shut_down_and_wait`) on a library thread
// named `name`, which it waits for. The thread owns the handle it shuts down
// with.
shut_down_on_a_library_thread :: proc(t: ^testing.T, name: string, pool: Pool, shut_down: proc(self: ^Pool)) {
	Captured :: struct {
		pool:      Pool, // Owned.
		shut_down: proc(self: ^Pool),
	}
	shut, err := spawn(name, support.job_make(Captured{pool, shut_down}, proc(captured: ^Captured) {
			captured.shut_down(&captured.pool)
		}, proc(captured: ^Captured) {
			pool_destroy(&captured.pool)
		}))
	testing.expect_value(t, err, platform.NO_ERROR)
	_ = join_handle_join(shut)
}

@(test)
exec__pool__tests__a_shut_down_drops_the_tasks_behind_a_running_serial_task :: proc(t: ^testing.T) {
	testkit.begin(t)
	ran := 0
	pool := pool_make(1)
	defer pool_destroy(&pool)
	group := task_group_serial(&pool)
	defer task_group_destroy(&group)
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	release, blocked := support.channel_make(struct {})
	task_group_spawn(&group, blocking({started = started, block = blocked}))
	expect_recv(t, start)
	task_group_spawn(&group, counting(&ran))
	// From a library thread, as a runtime's: it doesn't wait for the running
	// task.
	shut_down_on_a_library_thread(t, "shut down", pool_clone(&pool), pool_shut_down)
	support.sender_destroy(&release)
	testing.expect(t, task_group_wait(&group))
	testing.expect_value(t, load(&ran), 0)
}

// `move || { let _keep = unblock; }` as a task.
keeping :: proc(unblock: support.Sender(struct {})) -> support.Job {
	return support.job_make(
		unblock,
		proc(_: ^support.Sender(struct {})) {},
		proc(unblock: ^support.Sender(struct {})) {
			support.sender_destroy(unblock)
		},
	)
}

@(test)
exec__pool__tests__shut_down_and_wait_joins_workers_from_another_library_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	finished := 0
	pool := pool_make(1)
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	unblock, blocked := support.channel_make(struct {})
	pool_spawn(&pool, blocking({started = started, block = blocked, ended = &finished}))
	expect_recv(t, start)
	// Queued task holds the only sender that unblocks the running worker:
	// dropping queued tasks before joining unblocks the worker cleanly.
	pool_spawn(&pool, keeping(unblock))
	// A prior non-waiting shut_down on a library thread must not discard the
	// join handles before shut_down_and_wait runs.
	shut_down_on_a_library_thread(t, "non-waiting", pool_clone(&pool), pool_shut_down)
	shut_down_on_a_library_thread(t, "runtime", pool, pool_shut_down_and_wait)
	testing.expect(t, load(&finished) == 1, "shut_down_and_wait joined the running worker")
}

@(test)
exec__pool__tests__shut_down_and_wait_drops_tasks_queued_behind_an_active_serial_task :: proc(t: ^testing.T) {
	testkit.begin(t)
	finished := 0
	pool := pool_make(1)
	group := task_group_serial(&pool)
	defer task_group_destroy(&group)
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	unblock, blocked := support.channel_make(struct {})
	task_group_spawn(&group, blocking({started = started, block = blocked, ended = &finished}))
	expect_recv(t, start)
	// Queued behind the active serial task (so the lane is outside the ring):
	// shutdown must still drain this task before joining the worker.
	task_group_spawn(&group, keeping(unblock))
	shut_down_on_a_library_thread(t, "runtime", pool, pool_shut_down_and_wait)
	testing.expect(t, load(&finished) == 1, "shut_down_and_wait unblocked and joined the serial worker")
}

// The wait returns false at once.
@(test)
exec__pool__tests__a_wait_from_a_worker_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		inner:  Task_Group, // Owned.
		result: support.Sender(bool), // Owned.
	}
	pool := pool_make(1)
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	// The task's clone of the group must not be the pool's last handle.
	defer pool_shut_down_and_wait(&pool)
	result, outcome := support.channel_make(bool)
	defer support.receiver_destroy(&outcome)
	captured := Captured{task_group_clone(&group), result}
	pool_spawn(&pool, support.job_make(captured, proc(captured: ^Captured) {
			waited := task_group_wait(&captured.inner)
			assert(support.sender_send(captured.result, !waited))
		}, proc(captured: ^Captured) {
			task_group_destroy(&captured.inner)
			support.sender_destroy(&captured.result)
		}))
	refused, ok := support.receiver_recv(outcome)
	testing.expect(t, ok && refused)
}

@(test)
port__exec__pool__drops_the_tasks_it_never_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A task that counts its drop in `drops`.
	Counted :: struct {
		drops: ^int,
	}
	counted :: proc(drops: ^int) -> support.Job {
		return support.job_make(Counted{drops}, proc(_: ^Counted) {}, proc(captured: ^Counted) {
			sync.atomic_add_explicit(captured.drops, 1, .Seq_Cst)
		})
	}
	drops := 0
	pool := pool_local()
	group, serial := task_group_make(&pool), task_group_serial(&pool)
	pool_spawn(&pool, counted(&drops))
	task_group_spawn(&group, counted(&drops))
	task_group_spawn(&serial, counted(&drops))
	task_group_spawn(&serial, counted(&drops))
	// A group's drop leaves its tasks queued; the pool's last handle drops
	// them.
	task_group_destroy(&group)
	pool_destroy(&pool)
	testing.expect_value(t, load(&drops), 0)
	pool = pool_clone(&serial.pool)
	task_group_destroy(&serial)
	testing.expect_value(t, load(&drops), 0)
	pool_shut_down(&pool)
	testing.expect_value(t, load(&drops), 4)
	// A stopped pool drops a task at once.
	pool_spawn(&pool, counted(&drops))
	testing.expect_value(t, load(&drops), 5)
	pool_destroy(&pool)
}

@(test)
port__exec__pool__replacing_or_dropping_a_pool_drops_its_wakers :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Counts the drop of a waker or a handler.
	count_destroy :: proc(drops: ^^int) {
		drops^^ += 1
	}
	waker :: proc(drops: ^int) -> ^Pool_Waker {
		return support.arc_closure_create(drops, proc(env: rawptr) {}, count_destroy)
	}
	drops := 0
	pool := pool_local()
	pool_set_waker(&pool, waker(&drops))
	pool_set_waker(&pool, waker(&drops))
	testing.expect_value(t, drops, 1)
	pool_set_panic_handler(
		&pool,
		support.arc_closure_create(&drops, proc(env: rawptr, message: string) {}, count_destroy),
	)
	pool_destroy(&pool)
	testing.expect_value(t, drops, 3)
}

@(test)
port__exec__pool__debug_text_is_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := pool_make(3)
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	pool_debug_format(&b, &pool)
	testing.expect_value(t, strings.to_string(b), "Pool { threads: 3, .. }")
	strings.builder_reset(&b)
	task_group_debug_format(&b, &group)
	testing.expect_value(t, strings.to_string(b), "TaskGroup { pool: Pool { threads: 3, .. }, .. }")
}

// How many of the pool's workers wait for a task.
idle_workers :: proc(pool: ^Pool) -> int {
	shared := pool.workers.shared
	sync.guard(&shared.ring_mutex)
	return shared.ring.idle
}

// Returns once `count` workers of `pool` wait for a task: no event tells that a
// worker waits, so this asks until they do.
wait_for_idle_workers :: proc(pool: ^Pool, count: int) {
	for idle_workers(pool) < count {
		thread.yield()
	}
}

// A run that its `stop` ends says that no task remains once it ran the last.
@(test)
port__exec__pool__a_stopped_run_tells_whether_tasks_remain :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 0
	pool := pool_local()
	defer pool_destroy(&pool)
	pool_spawn(&pool, counting(&count))
	pool_spawn(&pool, counting(&count))
	stops := true
	testing.expect(t, pool_run_until(&pool, stop_when, &stops))
	testing.expect(t, !pool_run_until(&pool, stop_when, &stops))
	testing.expect_value(t, load(&count), 2)
}

// The waker runs when a lane comes to an empty ring only: for the first of two
// groups with work, and for a serial group whose task ended with more behind
// it.
@(test)
port__exec__pool__the_waker_runs_when_the_ring_was_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	wakes, count := 0, 0
	pool := pool_local()
	defer pool_destroy(&pool)
	pool_set_waker(&pool, support.arc_closure_create(&wakes, proc(env: rawptr) {
			sync.atomic_add_explicit((^^int)(env)^, 1, .Seq_Cst)
		}))
	first, second := task_group_make(&pool), task_group_make(&pool)
	defer task_group_destroy(&first)
	defer task_group_destroy(&second)
	task_group_spawn(&first, counting(&count))
	task_group_spawn(&second, counting(&count))
	testing.expect_value(t, load(&wakes), 1)
	pool_run_all(&pool)
	testing.expect_value(t, load(&wakes), 1)

	serial := task_group_serial(&pool)
	defer task_group_destroy(&serial)
	task_group_spawn(&serial, counting(&count))
	task_group_spawn(&serial, counting(&count))
	testing.expect_value(t, load(&wakes), 2)
	stops := true
	testing.expect(t, pool_run_until(&pool, stop_when, &stops))
	testing.expect_value(t, load(&wakes), 3)
	pool_run_all(&pool)
	testing.expect_value(t, load(&wakes), 3)
	testing.expect_value(t, load(&count), 4)
	// No serial lane is left among those that run a task.
	testing.expect_value(t, len(pool.workers.shared.ring.active_serial), 0)
}

// A lane whose tasks a wait took leaves the ring when the pool comes to it, and
// joins it again with its next task.
@(test)
port__exec__pool__a_lane_that_a_wait_emptied_joins_the_ring_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	count := 0
	pool := pool_local()
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	task_group_spawn(&group, counting(&count))
	testing.expect(t, task_group_wait(&group))
	testing.expect_value(t, load(&count), 1)
	pool_run_all(&pool)
	task_group_spawn(&group, counting(&count))
	pool_run_all(&pool)
	testing.expect_value(t, load(&count), 2)
}

// A task that finds a worker idle wakes it, and starts no other.
@(test)
port__exec__pool__an_idle_worker_takes_the_next_task :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := pool_make(3)
	defer pool_destroy(&pool)
	for _ in 0 ..< 3 {
		ran, run := support.channel_make(struct {})
		pool_spawn(&pool, sending(ran))
		expect_recv(t, run)
		support.receiver_destroy(&run)
		wait_for_idle_workers(&pool, 1)
	}
	testing.expect_value(t, started_workers(&pool), 1)
}

// A worker that leaves tasks in a lane wakes another idle worker for them.
@(test)
port__exec__pool__a_lane_with_more_tasks_wakes_another_worker :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A task that says it runs, waits for the other of its pair to, and says
	// that they met.
	Meeting :: struct {
		here:  support.Sender(struct {}), // Owned.
		there: support.Receiver(struct {}), // Owned.
		met:   support.Sender(struct {}), // Owned.
	}
	meeting :: proc(captured: Meeting) -> support.Job {
		return support.job_make(captured, proc(captured: ^Meeting) {
			send(captured.here)
			_, ok := support.receiver_recv(captured.there)
			assert(ok)
			send(captured.met)
		}, proc(captured: ^Meeting) {
			support.sender_destroy(&captured.here)
			support.receiver_destroy(&captured.there)
			support.sender_destroy(&captured.met)
		})
	}
	pool := pool_make(2)
	defer pool_destroy(&pool)
	met, meetings := support.channel_make(struct {})
	defer support.receiver_destroy(&meetings)
	defer support.sender_destroy(&met)
	// The first pair starts both workers, the others find them idle.
	for _ in 0 ..< 50 {
		first, from_first := support.channel_make(struct {})
		second, from_second := support.channel_make(struct {})
		pool_spawn(&pool, meeting({first, from_second, support.sender_clone(met)}))
		pool_spawn(&pool, meeting({second, from_first, support.sender_clone(met)}))
		expect_recv(t, meetings)
		expect_recv(t, meetings)
		wait_for_idle_workers(&pool, 2)
	}
	testing.expect_value(t, started_workers(&pool), 2)
}

// Every thread that waits for a group returns once its last task ends.
@(test)
port__exec__pool__every_wait_for_a_group_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	WAITS :: 4
	Waiter :: struct {
		group:   Task_Group, // Owned.
		waiting: support.Sender(struct {}), // Owned.
		ended:   ^int,
		seen:    int,
	}
	ended := 0
	pool := pool_make(1)
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	release, released := support.channel_make(struct {})
	task_group_spawn(&group, blocking({started = started, block = released, ended = &ended}))
	expect_recv(t, start)
	waiting, wait := support.channel_make(struct {})
	defer support.receiver_destroy(&wait)
	waiters: [WAITS]Waiter
	threads: [WAITS]^thread.Thread
	for &waiter, i in waiters {
		waiter = {task_group_clone(&group), support.sender_clone(waiting), &ended, 0}
		threads[i] = thread.create_and_start_with_poly_data(&waiter, proc(waiter: ^Waiter) {
				send(waiter.waiting)
				assert(task_group_wait(&waiter.group))
				waiter.seen = load(waiter.ended)
				task_group_destroy(&waiter.group)
				support.sender_destroy(&waiter.waiting)
			}, init_context = context)
	}
	support.sender_destroy(&waiting)
	for _ in 0 ..< WAITS {
		expect_recv(t, wait)
	}
	support.sender_destroy(&release)
	for thread_, i in threads {
		thread.join(thread_)
		thread.destroy(thread_)
		testing.expect_value(t, waiters[i].seen, 1)
	}
}

// A task of a pool without threads may shut the pool down and wait for its own
// group, which drops the tasks behind it.
@(test)
port__exec__pool__a_wait_on_a_stopped_local_pool_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	order := Order {
		values = make([dynamic]int),
	}
	defer delete(order.values)
	pool := pool_local()
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	captured := Nested{task_group_clone(&group), &order}
	task_group_spawn(&group, support.job_make(captured, proc(captured: ^Nested) {
				pool_shut_down(&captured.inner.pool)
				assert(task_group_wait(&captured.inner))
				order_push(captured.order, 1)
			}, nested_destroy))
	task_group_spawn(&group, pushing(&order, 2))
	pool_run_all(&pool)
	expect_order(t, &order, {1})
}

// On a stopped pool, a wait still waits for the task that runs.
@(test)
port__exec__pool__a_wait_on_a_stopped_pool_waits_for_the_running_task :: proc(t: ^testing.T) {
	testkit.begin(t)
	ended := 0
	pool := pool_make(1)
	defer pool_destroy(&pool)
	group := task_group_make(&pool)
	defer task_group_destroy(&group)
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	release, released := support.channel_make(struct {})
	task_group_spawn(&group, blocking({started = started, block = released, ended = &ended}))
	expect_recv(t, start)
	shut_down_on_a_library_thread(t, "shut down", pool_clone(&pool), pool_shut_down)
	releaser := thread.create_and_start_with_poly_data(&release, proc(release: ^support.Sender(struct {})) {
			support.sender_destroy(release)
		}, init_context = context)
	testing.expect(t, task_group_wait(&group))
	testing.expect_value(t, load(&ended), 1)
	thread.join(releaser)
	thread.destroy(releaser)
}

// A shutdown that doesn't wait leaves the workers for one that does, which
// joins them on a library thread too, but never on a worker of the pool.
@(test)
port__exec__pool__a_shut_down_joins_the_workers_only_where_it_waits :: proc(t: ^testing.T) {
	testkit.begin(t)
	Captured :: struct {
		pool: Pool, // Owned.
		done: support.Sender(struct {}), // Owned.
	}
	pool := pool_make(1)
	defer pool_destroy(&pool)
	done, finished := support.channel_make(struct {})
	defer support.receiver_destroy(&finished)
	pool_spawn(&pool, support.job_make(Captured{pool_clone(&pool), done}, proc(captured: ^Captured) {
			pool_shut_down_and_wait(&captured.pool)
			send(captured.done)
		}, proc(captured: ^Captured) {
			pool_destroy(&captured.pool)
			support.sender_destroy(&captured.done)
		}))
	expect_recv(t, finished)
	testing.expect_value(t, joinable_workers(&pool), 1)
	shut_down_on_a_library_thread(t, "no wait", pool_clone(&pool), pool_shut_down)
	testing.expect_value(t, joinable_workers(&pool), 1)
	shut_down_on_a_library_thread(t, "wait", pool_clone(&pool), pool_shut_down_and_wait)
	testing.expect_value(t, joinable_workers(&pool), 0)
}

// A shutdown waits for the one that joins the workers already.
@(test)
port__exec__pool__a_shut_down_waits_for_another_that_joins :: proc(t: ^testing.T) {
	testkit.begin(t)
	ended := 0
	pool := pool_make(1)
	defer pool_destroy(&pool)
	started, start := support.channel_make(struct {})
	defer support.receiver_destroy(&start)
	release, released := support.channel_make(struct {})
	pool_spawn(&pool, blocking({started = started, block = released, ended = &ended}))
	expect_recv(t, start)
	joining := thread.create_and_start_with_poly_data(&pool, pool_shut_down, init_context = context)
	// No event tells that the other shutdown joins, so this asks until it does.
	for {
		shared := pool.workers.shared
		sync.mutex_lock(&shared.threads_mutex)
		joins := shared.threads.joining
		sync.mutex_unlock(&shared.threads_mutex)
		if joins > 0 {
			break
		}
		thread.yield()
	}
	releaser := thread.create_and_start_with_poly_data(&release, proc(release: ^support.Sender(struct {})) {
			support.sender_destroy(release)
		}, init_context = context)
	pool_shut_down(&pool)
	testing.expect_value(t, load(&ended), 1)
	for thread_ in ([2]^thread.Thread{joining, releaser}) {
		thread.join(thread_)
		thread.destroy(thread_)
	}
}

// The workers are named after the pool and numbered from 1, and a worker's temp
// memory is reset after each task.
@(test)
port__exec__pool__a_worker_has_its_name_and_clean_temp_memory :: proc(t: ^testing.T) {
	testkit.begin(t)
	Seen :: struct {
		name: [64]u8,
		used: uint,
	}
	seen, sees := support.channel_make(Seen)
	defer support.receiver_destroy(&sees)
	defer support.sender_destroy(&seen)
	pool := pool_with_priority(1, "Test worker", .Normal)
	defer pool_destroy(&pool)
	for _ in 0 ..< 2 {
		pool_spawn(&pool, support.job_make(support.sender_clone(seen), proc(seen: ^support.Sender(Seen)) {
				saw := Seen {
					used = runtime.global_default_temp_allocator_data.arena.total_used,
				}
				_ = make([]u8, 100, context.temp_allocator)
				pthread_getname_np(posix.pthread_self(), &saw.name[0], len(saw.name))
				_ = support.sender_send(seen^, saw)
			}, proc(seen: ^support.Sender(Seen)) {
				support.sender_destroy(seen)
			}))
	}
	for _ in 0 ..< 2 {
		saw, ok := support.receiver_recv(sees)
		testing.expect(t, ok)
		testing.expect_value(t, string(cstring(&saw.name[0])), "Test worker 1")
		testing.expect_value(t, saw.used, 0)
	}
}

// Writes `TaskGroup { pool: Pool { threads: 4, .. }, .. }`.
task_group_debug_format :: proc(b: ^strings.Builder, self: ^Task_Group) {
	strings.write_string(b, "TaskGroup { pool: ")
	pool_debug_format(b, &self.pool)
	strings.write_string(b, ", .. }")
}

// Writes `Pool { threads: 4, .. }`.
pool_debug_format :: proc(b: ^strings.Builder, self: ^Pool) {
	fmt.sbprintf(b, "Pool {{ threads: %d, .. }}", pool_threads(self))
}
