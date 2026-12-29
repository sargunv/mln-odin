package mln_engine

import "core:container/queue"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"

import "mln:support"
import "mln:sys/platform"

// Where background work runs: a `Pool` of worker threads, and the
// `Task_Group`s of its tasks that an owner waits for.
//
// A pool's tasks queue in lanes: the pool's own, and one per group. Its
// workers take one task from each lane with work in turn, so a lane with many
// tasks queued doesn't hold back the tasks of the others. A serial group's
// lane (`task_group_serial`) runs one task at a time, in order.
//
// A pool without threads (`pool_local`) is for a host with one thread, the
// browser: its tasks run when that thread calls `pool_run_until`.
//
// Where a job hands its result is a `support.Task(R)`: run at most once, from
// any thread, while the job runs or later. Discarding it unrun drops the
// result.

// What a pool calls when work arrives while it had none.
@(private)
Pool_Waker :: support.Arc_Closure(proc(env: rawptr))

// What a pool calls with the message of a task's panic, which the handler
// borrows.
@(private)
Panic_Handler :: support.Arc_Closure(proc(env: rawptr, message: string))

// Runs background work on worker threads, or, without threads, on the thread
// that runs it. Cheap to clone: clones share the pool. A worker starts when a
// task arrives while every running worker is busy, up to the pool's thread
// count, so a pool that runs nothing starts no threads. Its threads end once
// the last clone and the last `Task_Group` of it drop, or once it's shut down
// (`pool_shut_down`), dropping the tasks still queued. Crosses threads.
Pool :: struct {
	workers: ^Workers, // Strong.
}

// A lane of tasks of one pool, which an owner waits for with
// `task_group_wait`. Cheap to clone: clones share the lane. Dropping it leaves
// its queued tasks to run. Crosses threads.
//
// A serial group (`task_group_serial`) runs at most one of its tasks at a
// time, in the order they were spawned.
Task_Group :: struct {
	pool: Pool, // Owned.
	lane: ^Pool_Lane, // Strong.
}

// The pool's threads, which stop when this drops.
@(private = "file")
Workers :: struct {
	using arc: support.Arc,
	shared:    ^Pool_Shared, // Strong.
}

@(private = "file")
Pool_Shared :: struct {
	using arc:           support.Arc,
	ring_mutex:          sync.Mutex,
	ring:                Ring, // guarded by ring_mutex. Owned.
	// Signalled when a lane joins the ring, or the pool stops.
	work:                sync.Cond,
	// The pool's own lane, for `pool_spawn`.
	lane:                ^Pool_Lane, // Strong.
	waker_mutex:         sync.Mutex,
	waker:               ^Pool_Waker, // guarded by waker_mutex. Strong; nil for none.
	panic_handler_mutex: sync.Mutex,
	panic_handler:       ^Panic_Handler, // guarded by panic_handler_mutex. Strong; nil for none.
	// The most worker threads the pool starts: none for a local pool.
	max_threads:         int,
	// Prefix for worker thread names (e.g. `"Worker"` -> `"Worker 1"`).
	worker_name:         string, // Borrowed: static.
	// OS scheduling priority for workers started by this pool.
	priority:            Thread_Priority,
	// The workers started so far.
	threads_mutex:       sync.Mutex,
	threads:             Threads, // guarded by threads_mutex. Owned.
	// Signalled when an in-progress join of the pool's workers finishes.
	threads_done:        sync.Cond,
	// Whether the pool stopped. Set under the ring's lock, which the workers
	// wait on, and read without it by threads that hold a lane's lock.
	stopped:             bool, // atomic
}

@(private = "file")
Threads :: struct {
	joined:  [dynamic]Joined, // Owned.
	ids:     [dynamic]int, // `platform.thread_current_id()` of each worker. Owned.
	joining: int,
}

// The lanes that may start a task, each once, in the order the workers visit
// them. A lane may also be here for a while after it can no longer start one
// (a waiting thread took its task); the workers drop it then.
@(private = "file")
Ring :: struct {
	lanes:         queue.Queue(^Pool_Lane), // Owned; each Strong.
	// Serial lanes currently executing a task on a worker (and therefore out
	// of `lanes`), so `pool_shared_stop` can drain tasks queued behind them
	// before joining workers.
	active_serial: [dynamic]^Pool_Lane, // Owned; each Strong.
	// The workers started, or starting.
	started:       int,
	// The workers waiting for a task.
	idle:          int,
}

@(private = "file")
Pool_Lane :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	state:     Lane_State, // guarded by mutex. Owned.
	// Signalled when one of the lane's tasks ends.
	ended:     sync.Cond,
}

@(private = "file")
Lane_State :: struct {
	tasks:   queue.Queue(support.Job), // Owned.
	running: int,
	// Whether the lane runs one task at a time. Fixed when it's made.
	serial:  bool,
	// Whether the lane is in the ring, or the thread that set this is about to
	// put it there.
	//
	// The lane's invariant: whenever its lock is released, a lane that
	// `lane_state_may_start` a task has this set. Whatever makes a lane able
	// to start a task (a push, or a serial lane's task ending) sets it and
	// puts the lane in the ring if it wasn't; only a thread that finds the
	// lane unable to start one clears it, as it takes the lane from the ring.
	in_ring: bool,
}

// A pool of up to `threads` worker threads, which start as tasks arrive.
// Returns memory from `allocator`, which the workers' contexts also allocate
// from: it must outlive them. Free with `pool_destroy`.
@(require_results)
pool_make :: proc(threads: int, allocator := context.allocator) -> Pool {
	return pool_with_priority(threads, "Worker", .Normal, allocator)
}

// A pool of up to `threads` worker threads named `<name> <n>` at `priority`,
// which start as tasks arrive. `name` must be static. Allocates as `pool_make`
// does.
@(private)
@(require_results)
pool_with_priority :: proc(
	threads: int,
	name: string,
	priority: Thread_Priority,
	allocator := context.allocator,
) -> Pool {
	shared := support.arc_create(pool_shared_make(threads, name, priority, allocator), pool_shared_destroy, allocator)
	return {support.arc_create(Workers{shared = shared}, workers_destroy, allocator)}
}

// A pool without threads, whose tasks run when `pool_run_until` runs them, on
// one thread. Allocates as `pool_make` does.
@(require_results)
pool_local :: proc(allocator := context.allocator) -> Pool {
	return pool_with_priority(0, "Worker", .Normal, allocator)
}

// Another handle to the same pool; destroy it with `pool_destroy`.
@(require_results)
pool_clone :: proc(self: ^Pool) -> Pool {
	return {support.arc_clone(self.workers)}
}

// The last handle stops the pool, as `pool_shut_down` does.
pool_destroy :: proc(self: ^Pool) {
	support.arc_release(self.workers)
	self^ = {}
}

// The most worker threads the pool runs: none for a `pool_local` pool.
@(private)
@(require_results)
pool_threads :: proc(self: ^Pool) -> int {
	return self.workers.shared.max_threads
}

// Runs `task` on the pool, in its own lane. Takes ownership of `task`.
pool_spawn :: proc(self: ^Pool, task: support.Job) {
	pool_shared_push(self.workers.shared, self.workers.shared.lane, task)
}

// Stops the pool now, whatever clones and groups of it are left, as when the
// last of them drops: its workers end once their current tasks return, the
// tasks waiting for a worker drop, and tasks spawned later drop at once. For
// an owner whose work may still be held where it can't drop, such as a
// renderer forgotten with its graphics.
pool_shut_down :: proc(self: ^Pool) {
	pool_shared_stop(self.workers.shared, false)
}

// Stops the pool as `pool_shut_down` does, and waits for its worker threads to
// end even when called from another library thread (such as a runtime's),
// unless called from one of the pool's own workers.
pool_shut_down_and_wait :: proc(self: ^Pool) {
	pool_shared_stop(self.workers.shared, true)
}

// Calls `waker` (nil for none), from the spawning thread, whenever a task
// arrives while none were queued, so that the host of a local pool knows to
// run it. Takes ownership of `waker`, one strong reference.
pool_set_waker :: proc(self: ^Pool, waker: ^Pool_Waker) {
	shared := self.workers.shared
	sync.mutex_lock(&shared.waker_mutex)
	previous := shared.waker
	shared.waker = waker
	sync.mutex_unlock(&shared.waker_mutex)
	support.arc_release(previous)
}

// Keeps `handler` (nil for none) for the message of a task that panics. A panic
// ends the process, so it is never called. Takes ownership of `handler`, one
// strong reference.
pool_set_panic_handler :: proc(self: ^Pool, handler: ^Panic_Handler) {
	shared := self.workers.shared
	sync.mutex_lock(&shared.panic_handler_mutex)
	previous := shared.panic_handler
	shared.panic_handler = handler
	sync.mutex_unlock(&shared.panic_handler_mutex)
	support.arc_release(previous)
}

// Runs queued tasks on this thread, one from each lane in turn, until none are
// left or `stop` returns true (asked after each task), as a host whose time
// slice is over does. Returns whether tasks remain: they may once `stop`
// stopped the run.
pool_run_until :: proc {
	pool_run_until_plain,
	pool_run_until_data,
}

@(require_results)
pool_run_until_plain :: proc(self: ^Pool, stop: proc() -> bool) -> bool {
	for pool_run_next(self) {
		if stop() {
			return pool_has_queued(self)
		}
	}
	return false
}

// `stop` gets `data`.
@(require_results)
pool_run_until_data :: proc(self: ^Pool, stop: proc(data: $T) -> bool, data: T) -> bool {
	for pool_run_next(self) {
		if stop(data) {
			return pool_has_queued(self)
		}
	}
	return false
}

// Runs queued tasks on this thread until none are left, including those they
// spawn.
pool_run_all :: proc(self: ^Pool) {
	for pool_run_next(self) {}
}

// Runs the next queued task on this thread; false when none is left.
@(private = "file")
pool_run_next :: proc(self: ^Pool) -> bool {
	shared := self.workers.shared
	sync.mutex_lock(&shared.ring_mutex)
	lane, task, ok := pool_shared_next(shared, &shared.ring)
	sync.mutex_unlock(&shared.ring_mutex)
	if !ok {
		return false
	}
	pool_shared_run(shared, lane, task)
	support.arc_release(lane)
	return true
}

// Whether tasks wait in any lane.
@(private = "file")
pool_has_queued :: proc(self: ^Pool) -> bool {
	shared := self.workers.shared
	sync.guard(&shared.ring_mutex)
	return queue.len(shared.ring.lanes) > 0
}

// Whether this thread is one of the pool's workers.
@(require_results)
pool_is_worker :: proc(self: ^Pool) -> bool {
	shared := self.workers.shared
	sync.guard(&shared.threads_mutex)
	return slice.contains(shared.threads.ids[:], platform.thread_current_id())
}

// A new lane of `pool`. Returns memory from `allocator`; free with
// `task_group_destroy`.
@(require_results)
task_group_make :: proc(pool: ^Pool, allocator := context.allocator) -> Task_Group {
	return {pool = pool_clone(pool), lane = pool_lane_create(false, allocator)}
}

// A new lane of `pool` that runs at most one of its tasks at a time, in the
// order they were spawned, on whichever thread takes each. A task that one of
// its tasks spawns into the group runs after that task. Returns memory from
// `allocator`; free with `task_group_destroy`.
@(require_results)
task_group_serial :: proc(pool: ^Pool, allocator := context.allocator) -> Task_Group {
	return {pool = pool_clone(pool), lane = pool_lane_create(true, allocator)}
}

// Another handle to the same lane; destroy it with `task_group_destroy`.
@(require_results)
task_group_clone :: proc(self: ^Task_Group) -> Task_Group {
	return {pool = pool_clone(&self.pool), lane = support.arc_clone(self.lane)}
}

// Drops the group's handle to the pool, then its lane.
task_group_destroy :: proc(self: ^Task_Group) {
	pool_destroy(&self.pool)
	support.arc_release(self.lane)
	self^ = {}
}

// Runs `task` on the pool, in the group's lane. Takes ownership of `task`.
task_group_spawn :: proc(self: ^Task_Group, task: support.Job) {
	pool_shared_push(self.pool.workers.shared, self.lane, task)
}

// Returns once none of the group's tasks are queued or running, including
// those they spawn into the group meanwhile. It runs the queued ones on this
// thread, then waits for those that run on the pool's workers. A
// `task_group_serial` group's next task runs here only once none of its tasks
// runs elsewhere. On a `pool_local` pool it doesn't wait: a task that runs
// there runs on this thread, below this call, so a serial group's tasks queued
// behind it stay queued.
//
// Returns false at once, having waited for nothing, on one of the pool's
// workers, which a running task could be waiting for.
@(private)
task_group_wait :: proc(self: ^Task_Group) -> (ok: bool) {
	if pool_is_worker(&self.pool) {
		return false
	}
	shared := self.pool.workers.shared
	waits := pool_threads(&self.pool) > 0
	lane := self.lane
	sync.mutex_lock(&lane.mutex)
	defer sync.mutex_unlock(&lane.mutex)
	for {
		if pool_shared_is_stopped(shared) {
			// A stopped pool starts no task: those queued drop.
			dropped := lane_state_take_tasks(&lane.state)
			sync.mutex_unlock(&lane.mutex)
			tasks_destroy(&dropped)
			sync.mutex_lock(&lane.mutex)
			if lane.state.running == 0 || !waits {
				return true
			}
			sync.cond_wait(&lane.ended, &lane.mutex)
		} else if task, started := lane_state_start(&lane.state); started {
			sync.mutex_unlock(&lane.mutex)
			pool_shared_run(shared, lane, task)
			sync.mutex_lock(&lane.mutex)
		} else if lane.state.running == 0 || !waits {
			return true
		} else {
			sync.cond_wait(&lane.ended, &lane.mutex)
		}
	}
}

// The state of a pool without workers yet, which `support.arc_create` moves
// behind its `Arc`. Returns memory from `allocator`; free with
// `pool_shared_destroy`.
@(private = "file")
pool_shared_make :: proc(
	max_threads: int,
	worker_name: string,
	priority: Thread_Priority,
	allocator := context.allocator,
) -> Pool_Shared {
	shared := Pool_Shared {
		lane        = pool_lane_create(false, allocator),
		max_threads = max_threads,
		worker_name = worker_name,
		priority    = priority,
	}
	_ = queue.init(&shared.ring.lanes, 0, allocator)
	shared.ring.active_serial = make([dynamic]^Pool_Lane, allocator)
	shared.threads.joined = make([dynamic]Joined, allocator)
	shared.threads.ids = make([dynamic]int, allocator)
	return shared
}

// Takes ownership of `task`.
@(private = "file")
pool_shared_push :: proc(self: ^Pool_Shared, lane: ^Pool_Lane, task: support.Job) {
	task := task
	if pool_shared_is_stopped(self) {
		support.job_discard(&task)
		return
	}
	sync.mutex_lock(&lane.mutex)
	_, _ = queue.push_back(&lane.state.tasks, task)
	joins := lane_state_join(&lane.state)
	// A serial lane's task that doesn't join the ring waits for the lane's
	// other tasks, not for a worker.
	startable := joins || !lane.state.serial
	sync.mutex_unlock(&lane.mutex)
	was_idle, start: bool
	dropped: queue.Queue(support.Job)
	sync.mutex_lock(&self.ring_mutex)
	if pool_shared_is_stopped(self) {
		// Stop ran concurrently: drop queued tasks outside the locks so
		// captures can't outlive the drain.
		sync.mutex_lock(&lane.mutex)
		dropped = lane_state_take_tasks(&lane.state)
		sync.mutex_unlock(&lane.mutex)
	} else {
		was_idle = joins && pool_shared_enter(self, &self.ring, lane)
		// Every worker is busy: another starts, if the pool may run one.
		start = startable && self.ring.idle == 0 && self.ring.started < self.max_threads
		self.ring.started += int(start)
	}
	sync.mutex_unlock(&self.ring_mutex)
	tasks_destroy(&dropped)
	if start {
		pool_shared_start_worker(self)
	}
	if was_idle {
		pool_shared_wake(self)
	}
}

// Puts `lane`, which `lane_state_join` marked, at the back of the ring, and
// returns whether the ring was empty. Its caller holds the ring's lock.
@(private = "file")
pool_shared_enter :: proc(self: ^Pool_Shared, ring: ^Ring, lane: ^Pool_Lane) -> bool {
	was_empty := queue.len(ring.lanes) == 0
	_, _ = queue.push_back(&ring.lanes, support.arc_clone(lane))
	if ring.idle > 0 {
		sync.cond_signal(&self.work)
	}
	return was_empty
}

// Calls the waker, if the pool has one.
@(private = "file")
pool_shared_wake :: proc(self: ^Pool_Shared) {
	sync.mutex_lock(&self.waker_mutex)
	waker := support.arc_clone(self.waker)
	sync.mutex_unlock(&self.waker_mutex)
	if waker != nil {
		waker.closure.call(waker.closure.env)
		support.arc_release(waker)
	}
}

// Takes the next task, from the first lane in the ring that may start one,
// which goes to the back if it may start another. The lanes before it, which
// may not, leave the ring. Its lane counts it running. The caller, which holds
// the ring's lock, owns the task and the lane's reference.
@(private = "file")
pool_shared_next :: proc(self: ^Pool_Shared, ring: ^Ring) -> (lane: ^Pool_Lane, task: support.Job, ok: bool) {
	if pool_shared_is_stopped(self) {
		return
	}
	for next in queue.pop_front_safe(&ring.lanes) {
		sync.mutex_lock(&next.mutex)
		first, started := lane_state_start(&next.state)
		if !started {
			next.state.in_ring = false
			sync.mutex_unlock(&next.mutex)
			support.arc_release(next)
			continue
		}
		if lane_state_may_start(&next.state) {
			_, _ = queue.push_back(&ring.lanes, support.arc_clone(next))
			// Another worker takes the lane's next task.
			if ring.idle > 0 {
				sync.cond_signal(&self.work)
			}
		} else {
			next.state.in_ring = false
			if next.state.serial && !slice.contains(ring.active_serial[:], next) {
				append(&ring.active_serial, support.arc_clone(next))
			}
		}
		sync.mutex_unlock(&next.mutex)
		return next, first, true
	}
	return
}

// Runs `task`, which `lane` counts running, and counts it ended once it and
// its captures are gone. A serial lane with tasks queued goes back in the ring then.
// No worker starts for it: the thread that ran the task goes on to take tasks,
// a worker's or `pool_run_until`'s from the ring, a `task_group_wait`'s from
// the lane. Takes ownership of `task`.
@(private = "file")
pool_shared_run :: proc(self: ^Pool_Shared, lane: ^Pool_Lane, task: support.Job) {
	task := task
	support.job_run(&task)
	pool_shared_ended(self, lane)
}

// Counts a task that `lane` counted running ended, once it and its captures are
// gone, and puts the lane back in the ring if it may start another.
@(private = "file")
pool_shared_ended :: proc(self: ^Pool_Shared, lane: ^Pool_Lane) {
	sync.mutex_lock(&lane.mutex)
	lane.state.running -= 1
	// On a stopped pool, the tasks a serial lane held back behind this one drop
	// rather than start.
	dropped: queue.Queue(support.Job)
	if pool_shared_is_stopped(self) {
		dropped = lane_state_take_tasks(&lane.state)
	}
	joins := lane_state_join(&lane.state)
	was_serial := lane.state.serial
	sync.mutex_unlock(&lane.mutex)
	sync.cond_broadcast(&lane.ended)
	tasks_destroy(&dropped)
	if !joins && !was_serial {
		return
	}
	// The ring's lock is released before the waker, which may spawn. If stop
	// ran concurrently, drop the lane's tasks outside the locks so captures
	// can't outlive the drain.
	was_empty := false
	sync.mutex_lock(&self.ring_mutex)
	inactive: ^Pool_Lane
	if was_serial && pool_lane_running(lane) == 0 {
		if index, found := slice.linear_search(self.ring.active_serial[:], lane); found {
			inactive = lane
			ordered_remove(&self.ring.active_serial, index)
		}
	}
	if !joins {
		// Nothing to start.
	} else if pool_shared_is_stopped(self) {
		dropped = pool_lane_take_tasks(lane)
	} else {
		was_empty = pool_shared_enter(self, &self.ring, lane)
	}
	sync.mutex_unlock(&self.ring_mutex)
	support.arc_release(inactive)
	tasks_destroy(&dropped)
	if was_empty {
		pool_shared_wake(self)
	}
}

// Whether the pool stopped.
@(private = "file")
pool_shared_is_stopped :: proc(self: ^Pool_Shared) -> bool {
	return sync.atomic_load_explicit(&self.stopped, .Seq_Cst)
}

// Stops the workers once their tasks return, and waits for them unless this
// runs on a library thread (`Joined`) without `join_from_library_thread`, or
// on one of the pool's own workers. The tasks waiting in the ring drop before
// joining, and those spawned later drop at once.
@(private = "file")
pool_shared_stop :: proc(self: ^Pool_Shared, join_from_library_thread: bool) {
	sync.mutex_lock(&self.ring_mutex)
	sync.atomic_store_explicit(&self.stopped, true, .Seq_Cst)
	taken := Ring {
		lanes         = self.ring.lanes,
		active_serial = self.ring.active_serial,
	}
	_ = queue.init(&self.ring.lanes, 0, self.allocator)
	self.ring.active_serial = make([dynamic]^Pool_Lane, self.allocator)
	sync.mutex_unlock(&self.ring_mutex)
	defer ring_destroy(&taken)
	sync.cond_broadcast(&self.work)
	// Drop queued tasks before joining workers so a running worker waiting on a
	// channel whose sender is captured by a queued task can unblock.
	tasks := make([dynamic]queue.Queue(support.Job), self.allocator)
	for i in 0 ..< queue.len(taken.lanes) {
		append(&tasks, pool_lane_take_tasks(queue.get(&taken.lanes, i)))
	}
	for lane in taken.active_serial {
		append(&tasks, pool_lane_take_tasks(lane))
	}
	support.destroy_list(&tasks, tasks_destroy)
	current := platform.thread_current_id()
	sync.mutex_lock(&self.threads_mutex)
	will_join := !slice.contains(self.threads.ids[:], current) && (join_from_library_thread || !is_library_thread())
	if !will_join {
		sync.mutex_unlock(&self.threads_mutex)
		return
	}
	for self.threads.joining > 0 {
		sync.cond_wait(&self.threads_done, &self.threads_mutex)
	}
	joined := take_all(&self.threads.joined)
	defer delete(joined)
	if len(joined) == 0 {
		sync.mutex_unlock(&self.threads_mutex)
		return
	}
	self.threads.joining += 1
	sync.mutex_unlock(&self.threads_mutex)
	for &thread_ in joined {
		if handle, ok := joined_take(&thread_); ok {
			_ = join_handle_join(handle)
		}
	}
	sync.mutex_lock(&self.threads_mutex)
	self.threads.joining -= 1
	sync.cond_broadcast(&self.threads_done)
	sync.mutex_unlock(&self.threads_mutex)
}

// Starts the worker that `pool_shared_push` counted started.
@(private = "file")
pool_shared_start_worker :: proc(self: ^Pool_Shared) {
	sync.guard(&self.threads_mutex)
	if pool_shared_is_stopped(self) {
		return
	}
	shared := support.arc_clone(self)
	thread_, err := spawn_with_priority(
		fmt.tprintf("%s %d", self.worker_name, len(self.threads.ids) + 1),
		self.priority,
		support.job_make(shared, proc(shared: ^^Pool_Shared) {
				pool_shared_work(shared^)
			}, proc(shared: ^^Pool_Shared) {
				support.arc_release(shared^)
			}, self.allocator),
		self.allocator,
	)
	if err == platform.NO_ERROR {
		append(&self.threads.ids, join_handle_thread_id(&thread_))
		append(&self.threads.joined, joined_make(thread_))
	} else {
		// The running workers take the tasks; without any, they wait for a later
		// task to start one.
		sync.mutex_lock(&self.ring_mutex)
		self.ring.started -= 1
		sync.mutex_unlock(&self.ring_mutex)
		error := strings.builder_make(context.temp_allocator)
		support.write_rust_os_error(&error, i32(err))
		support.log_event(.Error, LOG_TARGET_GENERAL, "Can't start a pool worker", {"error", strings.to_string(error)})
	}
}

// A worker's loop, until the pool stops.
@(private = "file")
pool_shared_work :: proc(self: ^Pool_Shared) {
	for {
		lane: ^Pool_Lane
		task: support.Job
		sync.mutex_lock(&self.ring_mutex)
		for {
			if pool_shared_is_stopped(self) {
				sync.mutex_unlock(&self.ring_mutex)
				return
			}
			ok: bool
			lane, task, ok = pool_shared_next(self, &self.ring)
			if ok {
				break
			}
			self.ring.idle += 1
			sync.cond_wait(&self.work, &self.ring_mutex)
			self.ring.idle -= 1
		}
		sync.mutex_unlock(&self.ring_mutex)
		pool_shared_run(self, lane, task)
		support.arc_release(lane)
		free_all(context.temp_allocator)
	}
}

// The last reference may be a worker's: that thread is then left to end alone.
@(private = "file")
pool_shared_destroy :: proc(self: ^Pool_Shared) {
	ring_destroy(&self.ring)
	support.arc_release(self.lane)
	support.arc_release(self.waker)
	support.arc_release(self.panic_handler)
	threads_destroy(&self.threads)
}

@(private = "file")
threads_destroy :: proc(self: ^Threads) {
	support.destroy_list(&self.joined, joined_destroy)
	delete(self.ids)
	self^ = {}
}

@(private = "file")
ring_destroy :: proc(self: ^Ring) {
	for lane in queue.pop_front_safe(&self.lanes) {
		support.arc_release(lane)
	}
	queue.destroy(&self.lanes)
	for lane in self.active_serial {
		support.arc_release(lane)
	}
	delete(self.active_serial)
	self^ = {}
}

// A lane without tasks, serial or not. Returns a strong reference in memory
// from `allocator`.
@(private = "file")
pool_lane_create :: proc(serial: bool, allocator := context.allocator) -> ^Pool_Lane {
	lane := support.arc_create(Pool_Lane{state = {serial = serial}}, pool_lane_destroy, allocator)
	_ = queue.init(&lane.state.tasks, 0, allocator)
	return lane
}

// How many of the lane's tasks run, read under its lock.
@(private = "file")
pool_lane_running :: proc(self: ^Pool_Lane) -> int {
	sync.guard(&self.mutex)
	return self.state.running
}

// Takes the queued tasks, which the caller owns, under the lane's lock.
@(private = "file")
pool_lane_take_tasks :: proc(self: ^Pool_Lane) -> queue.Queue(support.Job) {
	sync.guard(&self.mutex)
	return lane_state_take_tasks(&self.state)
}

@(private = "file")
pool_lane_destroy :: proc(self: ^Pool_Lane) {
	tasks_destroy(&self.state.tasks)
}

// Takes the queued tasks, which the caller owns; the lane goes on with none.
@(private = "file")
lane_state_take_tasks :: proc(self: ^Lane_State) -> queue.Queue(support.Job) {
	tasks := self.tasks
	_ = queue.init(&self.tasks, 0, tasks.data.allocator)
	return tasks
}

// Discards the tasks, which must happen outside the pool's locks.
@(private = "file")
tasks_destroy :: proc(self: ^queue.Queue(support.Job)) {
	for task in queue.pop_front_safe(self) {
		task := task
		support.job_discard(&task)
	}
	queue.destroy(self)
	self^ = {}
}

// Whether the lane has a task queued that it may start now: any, or for a
// serial lane, one while none of its tasks runs.
@(private = "file")
lane_state_may_start :: proc(self: ^Lane_State) -> bool {
	return queue.len(self.tasks) > 0 && (!self.serial || self.running == 0)
}

// Takes the next task, which the lane counts running, if it may start one. The
// caller owns it.
@(private = "file")
lane_state_start :: proc(self: ^Lane_State) -> (task: support.Job, ok: bool) {
	if !lane_state_may_start(self) {
		return
	}
	self.running += 1
	return queue.pop_front_safe(&self.tasks)
}

// Marks the lane in the ring if it may start a task and isn't marked. Returns
// whether it did: the caller then puts it there with `pool_shared_enter`.
@(private = "file")
lane_state_join :: proc(self: ^Lane_State) -> bool {
	joins := !self.in_ring && lane_state_may_start(self)
	self.in_ring |= joins
	return joins
}

// Stops the pool, then releases its state.
@(private = "file")
workers_destroy :: proc(self: ^Workers) {
	pool_shared_stop(self.shared, false)
	support.arc_release(self.shared)
}
