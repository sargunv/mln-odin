package mln_engine

import "base:intrinsics"
import "core:container/handle_map"
import "core:container/priority_queue"
import "core:container/queue"
import "core:sync"
import "core:time"

import mln_style "mln:style"
import "mln:support"

// The work of a thread that owns some state: a `Queue` of tasks that take the
// state by pointer, posted from any thread and run by the owning thread in its
// turns.
//
// A task can be posted to run as soon as the owner runs the queue, or once a
// deadline passes, and a timed task can be cancelled until it runs. A
// dedicated thread uses `queue_run_until_closed`, which parks until a task
// arrives or the next deadline passes. A host that has its own loop, such as
// the browser's pump, runs it with `queue_run_for` instead, and learns of new
// work through the queue's waker.
//
// A task that runs with the queue's state is a `support.Task(^S)`. Every task
// that a queue takes and doesn't run is discarded, outside the queue's lock.

// What a queue calls, on the posting thread, when work arrives.
@(private)
Queue_Waker :: support.Arc_Closure(proc(env: rawptr))

// The part of a `queue_post_deferred` that can run user code. Finish it after
// releasing the locks that order the post.
Post_Effect :: union #no_nil {
	Effect_Empty,
	Effect_Wake,
	Effect_Destroy,
}

@(private = "file")
Effect_Empty :: struct {}

@(private = "file")
Effect_Wake :: struct {
	pending:    support.Weak(Pending_Wake), // Weak.
	generation: u64,
}

// What the finish drops. Owned.
@(private = "file")
Effect_Destroy :: distinct support.Erased

// Erases the queue's state type without keeping the queue or its waker alive.
// Crosses threads.
@(private = "file")
Pending_Wake :: struct {
	owner: ^support.Arc, // the header of the queue's `Inner`
	// `inner_wake_if_pending` of that `Inner`.
	wake:  proc(self: ^Pending_Wake, generation: u64),
}

// Drops what an effect that nothing finished holds, without waking.
post_effect_destroy :: proc(self: ^Post_Effect) {
	effect := self^
	self^ = {}
	switch &held in effect {
	case Effect_Empty:
	case Effect_Wake:
		support.weak_release(&held.pending)
	case Effect_Destroy:
		support.erased_destroy((^support.Erased)(&held))
	}
}

// Holds `value` for destruction after the caller unlocks. Takes ownership of
// `value`, which `destroy_value` drops (nil when `T` owns nothing), in memory
// from `allocator`.
@(require_results)
post_effect_destroy_later :: proc(
	value: $T,
	destroy_value: proc(value: ^T),
	allocator := context.allocator,
) -> Post_Effect {
	return Effect_Destroy(support.erased_make(value, destroy_value, allocator))
}

// Wakes the original registration if work still waits, or drops the rejected
// task on this thread. Takes ownership of `self`.
post_effect_finish :: proc(self: Post_Effect) {
	effect := self
	switch &held in effect {
	case Effect_Empty:
	case Effect_Wake:
		if pending := support.weak_upgrade(held.pending); pending != nil {
			pending->wake(held.generation)
			support.arc_release(pending.owner)
		}
		support.weak_release(&held.pending)
	case Effect_Destroy:
		support.erased_destroy((^support.Erased)(&held))
	}
}

// How many cancelled deadlines the heap keeps, beyond one per waiting timed
// task, before it drops them all.
@(private)
CANCELLED_SLACK :: 64

// A queue of tasks that take `^S`, which the thread that runs the queue owns.
// Cheap to clone: clones are handles to the same queue. Crosses threads.
//
// Tasks run in the order they were posted, and a timed task once its deadline
// passed, before the tasks of the same turn. A closed queue rejects new tasks
// so they can't keep it alive through their own handles.
Queue :: struct($S: typeid) {
	inner: ^Inner(S), // Strong.
}

// A handle to a `Queue` that doesn't keep it alive: what it posts once the
// queue is gone drops. Crosses threads.
Weak_Queue :: struct($S: typeid) {
	inner: support.Weak(Inner(S)), // Weak.
}

// Names a timed task of a `Queue`, for `queue_cancel`. Each one that a queue
// hands out names a task of its own, if any: a timed task that a closed queue
// got, or whose deadline never comes, is the zero value, which names nothing.
Timed_Task :: struct {
	idx, gen: u32,
}

@(private = "file")
Inner :: struct($S: typeid) {
	using arc:    support.Arc,
	pending_wake: Pending_Wake,
	mutex:        sync.Mutex,
	state:        State(S), // guarded by mutex
	// Signalled when a task arrives or the queue is woken, or a timed task is
	// cancelled, but only while a thread is `parked`: `sync.cond_signal` calls
	// the system even when no thread waits.
	signal:       sync.Cond,
	// The threads that wait on `signal`.
	parked:       int, // guarded by mutex
}

@(private = "file")
State :: struct($S: typeid) {
	tasks:            queue.Queue(Entry(S)), // Owned.
	waker:            ^Queue_Waker, // Strong; nil for none.
	waker_generation: u64,
	// The timed tasks that wait. Owned.
	timed:            handle_map.Dynamic_Handle_Map(State_Timed(S), Timed_Task),
	// The deadlines of the timed tasks, earliest first, and of those due at
	// once, the first posted first. A cancelled task's deadline stays until it
	// reaches the top, or until the deadlines number more than twice the
	// waiting tasks plus `CANCELLED_SLACK`.
	deadlines:        priority_queue.Priority_Queue(State_Deadline),
	// Counts the timed tasks, for the order of those due at once.
	posted:           u64,
	// A task arrived or the queue was woken since the owner last parked.
	signalled:        bool,
	// A stop task ran since the last `queue_run` began.
	stopped:          bool,
	closed:           bool,
}

// A timed task that waits.
@(private = "file")
State_Timed :: struct($S: typeid) {
	handle: Timed_Task,
	task:   support.Task(^S), // Owned.
}

// The deadline of a timed task.
@(private = "file")
State_Deadline :: struct {
	time:   time.Tick,
	posted: u64, // its place among the timed tasks posted
	task:   Timed_Task,
}

// Whether `a` is due before `b`, which the heap then keeps nearer its top.
@(private = "file")
state_deadline_less :: proc(a, b: State_Deadline) -> bool {
	return tick_before(a.time, b.time) || a.time == b.time && a.posted < b.posted
}

@(private = "file")
Entry :: union($S: typeid) #no_nil {
	support.Task(^S), // Owned.
	Entry_Stop,
}

@(private = "file")
Entry_Stop :: struct {}

@(private = "file")
entry_destroy :: proc(self: ^Entry($S)) {
	switch &held in self {
	case support.Task(^S):
		support.task_discard(&held)
	case Entry_Stop:
	}
}

// The state of an open queue without tasks or a waker. Returns memory from
// `allocator`; free with `state_destroy`.
@(private = "file")
state_make :: proc($S: typeid, allocator := context.allocator) -> State(S) {
	state: State(S)
	handle_map.dynamic_init(&state.timed, allocator)
	_ = queue.init(&state.tasks, 0, allocator)
	_ = priority_queue.init(
		&state.deadlines,
		state_deadline_less,
		priority_queue.default_swap_proc(State_Deadline),
		0,
		allocator,
	)
	return state
}

// Discards the tasks that wait and releases the waker.
@(private = "file")
state_destroy :: proc(self: ^State($S)) {
	for entry in queue.pop_front_safe(&self.tasks) {
		entry := entry
		entry_destroy(&entry)
	}
	queue.destroy(&self.tasks)
	support.arc_release(self.waker)
	timed := handle_map.dynamic_iterator_make(&self.timed)
	for waiting, _ in handle_map.dynamic_iterate(&timed) {
		support.task_discard(&waiting.task)
	}
	handle_map.dynamic_destroy(&self.timed)
	delete(self.deadlines.queue)
	self^ = {}
}

// The deadline and name of the earliest timed task that waits, after dropping
// the cancelled deadlines before it.
@(private = "file")
state_next_timed :: proc(self: ^State($S)) -> (deadline: time.Tick, task: Timed_Task, ok: bool) {
	for next in priority_queue.peek_safe(self.deadlines) {
		if handle_map.dynamic_is_valid(&self.timed, next.task) {
			return next.time, next.task, true
		}
		_ = priority_queue.pop(&self.deadlines)
	}
	return
}

// Takes the earliest timed task whose deadline is `now` or before. The caller
// owns it.
@(private = "file")
state_take_due :: proc(self: ^State($S), now: time.Tick) -> (task: support.Task(^S), ok: bool) {
	deadline, next := state_next_timed(self) or_return
	if tick_before(now, deadline) {
		return
	}
	_ = priority_queue.pop(&self.deadlines)
	return state_take_timed(self, next)
}

// Takes the timed task that `name` names, if it waits. The caller owns it. Its
// deadline stays.
@(private = "file")
state_take_timed :: proc(self: ^State($S), name: Timed_Task) -> (task: support.Task(^S), ok: bool) {
	waiting := handle_map.dynamic_get(&self.timed, name) or_return
	task = waiting.task
	_, _ = handle_map.dynamic_remove(&self.timed, name)
	return task, true
}

@(private = "file")
inner_destroy :: proc(self: ^Inner($S)) {
	state_destroy(&self.state)
}

// Another handle to the same queue; destroy it with `queue_destroy`.
@(require_results)
queue_clone :: proc(self: ^Queue($S)) -> Queue(S) {
	return {support.arc_clone(self.inner)}
}

// The last handle discards the tasks that wait. A waiting task that holds a
// handle to its own queue keeps it alive until `queue_close`.
queue_destroy :: proc(self: ^Queue($S)) {
	support.arc_release(self.inner)
	self^ = {}
}

weak_queue_destroy :: proc(self: ^Weak_Queue($S)) {
	support.weak_release(&self.inner)
}

// An open queue without tasks or a waker, whose state is an `S`. Returns
// memory from `allocator`, which the queue also allocates from later; free
// with `queue_destroy`.
@(require_results)
queue_make :: proc($S: typeid, allocator := context.allocator) -> Queue(S) {
	inner := support.arc_create(Inner(S){state = state_make(S, allocator)}, inner_destroy, allocator)
	inner.pending_wake = {
		owner = &inner.arc,
		wake = proc(self: ^Pending_Wake, generation: u64) {
			inner_wake_if_pending(container_of(self, Inner(S), "pending_wake"), generation)
		},
	}
	return {inner}
}

// Runs `task` on the queue's thread, after the tasks posted before it. Takes
// ownership of `task`.
queue_post :: proc(self: ^Queue($S), task: support.Task(^S)) {
	inner_post(self.inner, task)
}

// Enqueues and signals the queue immediately, deferring the waker or the drop
// of a rejected task until `post_effect_finish`. The owner may run the task
// before then. Takes ownership of `task`.
@(require_results)
queue_post_deferred :: proc(self: ^Queue($S), task: support.Task(^S)) -> Post_Effect {
	effect, err := queue_try_post(self, task)
	if rejected, ok := err.?; ok {
		return post_effect_destroy_later(
			rejected,
			proc(task: ^support.Task(^S)) {support.task_discard(task)},
			self.inner.allocator,
		)
	}
	return effect
}

// Like `queue_post_deferred`, but returns the task to the caller, as `err`, if
// the queue is closed. Finish a successful post after releasing any locks that
// order it. Takes ownership of `task`; the caller owns a rejected one.
@(require_results)
queue_try_post :: proc(
	self: ^Queue($S),
	task: support.Task(^S),
) -> (
	effect: Post_Effect,
	err: Maybe(support.Task(^S)),
) {
	generation, has_waker, rejected := inner_push(self.inner, task)
	if rejected != nil || !has_waker {
		return {}, rejected
	}
	pending := support.arc_downgrade(&self.inner.pending_wake)
	return Effect_Wake{pending, generation}, nil
}

// Runs `task` on the queue's thread in its first turn once `deadline` passed,
// before the turn's other tasks, unless it's cancelled (`queue_cancel`) first.
// Takes ownership of `task`.
queue_post_at :: proc(self: ^Queue($S), deadline: time.Tick, task: support.Task(^S)) -> Timed_Task {
	task := task
	inner := self.inner
	sync.mutex_lock(&inner.mutex)
	if inner.state.closed {
		sync.mutex_unlock(&inner.mutex)
		support.task_discard(&task)
		return {}
	}
	name := handle_map.dynamic_add(&inner.state.timed, State_Timed(S){task = task})
	_ = priority_queue.push(&inner.state.deadlines, State_Deadline{deadline, inner.state.posted, name})
	inner.state.posted += 1
	sync.mutex_unlock(&inner.mutex)
	queue_wake(self)
	return name
}

// `queue_post_at` `delay` from now. A delay past what a `time.Tick` can hold
// never comes. Takes ownership of `task`.
queue_post_after :: proc(self: ^Queue($S), delay: time.Duration, task: support.Task(^S)) -> Timed_Task {
	nanoseconds, overflows := intrinsics.overflow_add(mln_style.clock_now(nil)._nsec, i64(delay))
	if !overflows {
		return queue_post_at(self, time.Tick{_nsec = nanoseconds}, task)
	}
	task := task
	support.task_discard(&task)
	return {}
}

// Drops the timed task that `task` names, on this thread, unless it has begun
// to run or dropped already: it never runs, and from now on
// `queue_next_deadline` and the queue's parking no longer wait for it. A host
// that armed a timeout for its deadline before still sees that timeout end.
queue_cancel :: proc(self: ^Queue($S), task: Timed_Task) {
	inner := self.inner
	sync.mutex_lock(&inner.mutex)
	state := &inner.state
	cancelled, was_waiting := state_take_timed(state, task)
	if len(state.deadlines.queue) > 2 * int(handle_map.dynamic_len(state.timed)) + CANCELLED_SLACK {
		deadlines := state.deadlines.queue
		kept := 0
		for deadline in deadlines {
			if handle_map.dynamic_is_valid(&state.timed, deadline.task) {
				deadlines[kept] = deadline
				kept += 1
			}
		}
		resize(&deadlines, kept)
		priority_queue.init_from_dynamic_array(
			&state.deadlines,
			deadlines,
			state_deadline_less,
			priority_queue.default_swap_proc(State_Deadline),
		)
	}
	parked := inner.parked
	sync.mutex_unlock(&inner.mutex)
	if was_waiting && parked > 0 {
		// A thread that parks until the task's deadline waits for the next one
		// instead.
		sync.cond_broadcast(&inner.signal)
	}
	// Outside the lock: a task's drop may post to the queue.
	support.task_discard(&cancelled)
}

// Calls `waker` (nil for none), from the posting thread, whenever a task
// arrives or the queue is woken, so that a host that runs the queue with
// `queue_run_once` or `queue_run_for` knows to run it. A deferred post skips
// the wake if the queue has drained or the registration has changed. A timed
// task calls it when it's posted, not when its deadline passes. Takes
// ownership of `waker`, one strong reference.
queue_set_waker :: proc(self: ^Queue($S), waker: ^Queue_Waker) {
	sync.mutex_lock(&self.inner.mutex)
	self.inner.state.waker_generation += 1
	previous := self.inner.state.waker
	self.inner.state.waker = waker
	sync.mutex_unlock(&self.inner.mutex)
	support.arc_release(previous)
}

// Wakes the queue's thread, as a task would.
queue_wake :: proc(self: ^Queue($S)) {
	sync.mutex_lock(&self.inner.mutex)
	self.inner.state.signalled = true
	waker := support.arc_clone(self.inner.state.waker)
	parked := self.inner.parked
	sync.mutex_unlock(&self.inner.mutex)
	if parked > 0 {
		sync.cond_broadcast(&self.inner.signal)
	}
	if waker != nil {
		waker.closure.call(waker.closure.env)
		support.arc_release(waker)
	}
}

// Runs the timed tasks whose deadline passed, then the tasks waiting now and
// those they post, with `state`, until none waits. Returns whether any task
// ran.
queue_run_once :: proc(self: ^Queue($S), state: ^S) -> bool {
	return queue_run_once_at(self, state, mln_style.clock_now(nil))
}

// Runs at most one ready task in the order of `queue_run_once`. The owner
// schedules another turn if work remains.
queue_run_one :: proc(self: ^Queue($S), state: ^S) -> bool {
	turn := Turn {
		now = mln_style.clock_now(nil),
	}
	return turn_run_next(&turn, self, state)
}

// Runs tasks in the same order as `queue_run_once`, checking the budget after
// each task so that even a zero budget makes progress. Wakes the host again if
// the budget expires with work ready to run. Returns whether any task ran.
queue_run_for :: proc(self: ^Queue($S), state: ^S, budget: time.Duration) -> bool {
	return queue_run_for_by(self, state, budget, nil)
}

// `queue_run_for`, reading the time from `clock`.
@(private)
queue_run_for_by :: proc(self: ^Queue($S), state: ^S, budget: time.Duration, clock: mln_style.Clock) -> (ran: bool) {
	turn := Turn {
		now = mln_style.clock_now(clock),
	}
	for turn_run_next(&turn, self, state) {
		ran = true
		now := mln_style.clock_now(clock)
		if max(time.tick_diff(turn.now, now), 0) >= budget {
			if queue_has_pending_at(self, now) {
				queue_wake(self)
			}
			break
		}
	}
	return ran
}

// `queue_run_once`, with the timed tasks whose deadline is `now` or before
// taken as passed, whatever the time is: for a caller that keeps time by a
// clock of its own, such as the benchmarks' simulated network, whose
// deadlines it gives by that clock too.
@(private)
queue_run_once_at :: proc(self: ^Queue($S), state: ^S, now: time.Tick) -> (ran: bool) {
	turn := Turn {
		now = now,
	}
	for turn_run_next(&turn, self, state) {
		ran = true
	}
	return ran
}

// One turn of a queue: the timed tasks due by `now`, then the tasks that wait
// and those they post.
@(private = "file")
Turn :: struct {
	now:        time.Tick,
	timed_done: bool, // every timed task due has run
}

// Runs the turn's next task with `state`; false when none is left, or the
// queue is closed.
@(private = "file")
turn_run_next :: proc(self: ^Turn, tasks: ^Queue($S), state: ^S) -> bool {
	inner := tasks.inner
	if !self.timed_done {
		sync.mutex_lock(&inner.mutex)
		if inner.state.closed {
			sync.mutex_unlock(&inner.mutex)
			return false
		}
		task, due := state_take_due(&inner.state, self.now)
		sync.mutex_unlock(&inner.mutex)
		if due {
			support.task_run(&task, state)
			return true
		}
		self.timed_done = true
	}
	sync.mutex_lock(&inner.mutex)
	if inner.state.closed {
		sync.mutex_unlock(&inner.mutex)
		return false
	}
	entry, ok := queue.pop_front_safe(&inner.state.tasks)
	sync.mutex_unlock(&inner.mutex)
	if !ok {
		return false
	}
	switch &held in entry {
	case support.Task(^S):
		support.task_run(&held, state)
	case Entry_Stop:
		sync.mutex_lock(&inner.mutex)
		inner.state.stopped = true
		sync.mutex_unlock(&inner.mutex)
	}
	return true
}

// Whether a task waits for `queue_run_once`, or a timed task's deadline
// passed.
@(require_results)
queue_has_pending :: proc(self: ^Queue($S)) -> bool {
	return queue_has_pending_at(self, nil)
}

// `queue_has_pending` at the time `now`; nil is the time of the call, read only
// when a timed task waits and no other does.
@(private = "file")
queue_has_pending_at :: proc(self: ^Queue($S), now: Maybe(time.Tick)) -> bool {
	sync.guard(&self.inner.mutex)
	if queue.len(self.inner.state.tasks) > 0 {
		return true
	}
	deadline, _, ok := state_next_timed(&self.inner.state)
	return ok && !tick_before(now.? or_else mln_style.clock_now(nil), deadline)
}

// The deadline of the earliest timed task that waits, which a cancelled one no
// longer does.
@(require_results)
queue_next_deadline :: proc(self: ^Queue($S)) -> (deadline: time.Tick, ok: bool) {
	sync.guard(&self.inner.mutex)
	deadline, _, ok = state_next_timed(&self.inner.state)
	return deadline, ok
}

// Sleeps until a task arrives or the queue is woken, or the next timed task is
// due. It returns at once when that happened since it last returned, as while
// the queue was running.
queue_park :: proc(self: ^Queue($S)) {
	queue_park_until(self, nil)
}

// `queue_park`, but returns at `deadline` at the latest.
queue_park_until :: proc(self: ^Queue($S), deadline: Maybe(time.Tick)) {
	inner := self.inner
	sync.guard(&inner.mutex)
	inner.parked += 1
	defer inner.parked -= 1
	for !inner.state.signalled {
		// Again after each wait: a cancel may have taken the earliest.
		until, bounded := deadline.?
		if next, _, ok := state_next_timed(&inner.state); ok && (!bounded || tick_before(next, until)) {
			until, bounded = next, true
		}
		if bounded {
			now := mln_style.clock_now(nil)
			if !tick_before(now, until) {
				return
			}
			_ = sync.cond_wait_with_timeout(&inner.signal, &inner.mutex, time.tick_diff(now, until))
		} else {
			sync.cond_wait(&inner.signal, &inner.mutex)
		}
	}
	inner.state.signalled = false
}

// Runs the queue with `state` on this thread until a stop task runs, parking
// while it has nothing to do: what a thread of its own does.
queue_run :: proc(self: ^Queue($S), state: ^S) {
	queue_run_with(self, state, proc(state: ^S) {})
}

// Runs a dedicated worker with `state` until `queue_stop`, then closes the
// queue. The caller destroys the state after that, so that the queue rejects
// posts from handles that the state owns. The thread is the queue's own: its
// temp memory is reset after each turn, so neither the state nor the caller
// keeps any there.
queue_run_until_closed :: proc(self: ^Queue($S), state: ^S) {
	queue_run_with(self, state, proc(state: ^S) {free_all(context.temp_allocator)})
	queue_close(self)
}

// `queue_run`, and `each_turn` after each turn, before the queue parks, for an
// owner with work of its own on this thread, which wakes the queue when it has
// some. An owner whose thread runs nothing else resets its temp memory in
// `each_turn`, as this leaves it to the thread's owner.
queue_run_with :: proc(self: ^Queue($S), state: ^S, each_turn: proc(state: ^S)) {
	sync.mutex_lock(&self.inner.mutex)
	self.inner.state.stopped = false
	sync.mutex_unlock(&self.inner.mutex)
	for {
		queue_run_once(self, state)
		each_turn(state)
		if queue_is_stopped(self) {
			return
		}
		queue_park(self)
	}
}

// Ends the `queue_run` in progress, or the next one, at the end of the turn
// that runs this stop task: once the tasks posted before it ran, and those
// that wait in the same turn after it.
queue_stop :: proc(self: ^Queue($S)) {
	inner_post(self.inner, Entry_Stop{})
}

// Whether a stop task ran since the last `queue_run` began, for a host that
// runs the queue with `queue_run_once`.
@(require_results)
queue_is_stopped :: proc(self: ^Queue($S)) -> bool {
	sync.guard(&self.inner.mutex)
	return self.inner.state.stopped
}

// Whether the queue rejects new tasks.
@(require_results)
queue_is_closed :: proc(self: ^Queue($S)) -> bool {
	sync.guard(&self.inner.mutex)
	return self.inner.state.closed
}

// Drops waiting tasks and rejects future posts, for an owner that runs the
// queue no more.
queue_close :: proc(self: ^Queue($S)) {
	inner := self.inner
	sync.mutex_lock(&inner.mutex)
	inner.state.closed = true
	priority_queue.clear(&inner.state.deadlines)
	waiting: State(S)
	waiting.tasks, inner.state.tasks = inner.state.tasks, {}
	waiting.timed, inner.state.timed = inner.state.timed, {}
	sync.mutex_unlock(&inner.mutex)
	// Outside the lock: a task's drop may post to the queue.
	state_destroy(&waiting)
}

// A handle that doesn't keep the queue alive; destroy it with
// `weak_queue_destroy`.
@(require_results)
queue_downgrade :: proc(self: ^Queue($S)) -> Weak_Queue(S) {
	return {support.arc_downgrade(self.inner)}
}

// The queue, unless it's gone; destroy it with `queue_destroy`.
@(require_results)
weak_queue_upgrade :: proc(self: ^Weak_Queue($S)) -> (queue_: Queue(S), ok: bool) {
	inner := support.weak_upgrade(self.inner)
	return {inner}, inner != nil
}

// Takes ownership of `entry`.
@(private = "file")
inner_post :: proc(self: ^Inner($S), entry: Entry(S)) {
	generation, has_waker, rejected := inner_push(self, entry)
	if task, ok := rejected.?; ok {
		support.task_discard(&task)
	} else if has_waker {
		inner_wake_if_pending(self, generation)
	}
}

// Signals the owner and returns the registration to wake, if any. Takes
// ownership of `entry`; the caller owns the task that a closed queue rejects.
@(private = "file")
inner_push :: proc(
	self: ^Inner($S),
	entry: Entry(S),
) -> (
	generation: u64,
	has_waker: bool,
	err: Maybe(support.Task(^S)),
) {
	sync.mutex_lock(&self.mutex)
	if self.state.closed {
		sync.mutex_unlock(&self.mutex)
		switch held in entry {
		case support.Task(^S):
			err = held
		case Entry_Stop:
		}
		return 0, false, err
	}
	_, _ = queue.push_back(&self.state.tasks, entry)
	self.state.signalled = true
	generation, has_waker = self.state.waker_generation, self.state.waker != nil
	parked := self.parked
	sync.mutex_unlock(&self.mutex)
	if parked > 0 {
		sync.cond_signal(&self.signal)
	}
	return generation, has_waker, nil
}

@(private = "file")
inner_wake_if_pending :: proc(self: ^Inner($S), generation: u64) {
	sync.mutex_lock(&self.mutex)
	if self.state.waker_generation != generation || queue.len(self.state.tasks) == 0 {
		sync.mutex_unlock(&self.mutex)
		return
	}
	waker := support.arc_clone(self.state.waker)
	sync.mutex_unlock(&self.mutex)
	if waker != nil {
		waker.closure.call(waker.closure.env)
		support.arc_release(waker)
	}
}
