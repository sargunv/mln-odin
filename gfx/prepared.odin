package mln_gfx

import "core:sync"
import "mln:support"

// The result of work that a backend hands its caller to run on another
// thread ahead of the call that needs it (`gpu_prepare_shader`), such as
// a shader's compile: `Prepared` is the backend's half, which the call
// takes the result from, and `Compile_Job` the caller's, which runs the
// work.
//
// The call never waits for a job that hasn't started: it claims the work,
// which the job then skips, and does it on its own thread. It waits only
// for a job that is running, which ends. A job that the caller discards
// unrun leaves the work to the call. A panic of the work ends the process.

// Where a `Prepared`'s work stands.
@(private = "file")
State :: union($T: typeid) #no_nil {
	// Its job hasn't started.
	State_Queued,
	State_Running,
	// Its job is done, and this is the result.
	T,
	// Its result was taken, or its work claimed before its job started: the
	// job does nothing, and a take finds no result.
	State_Gone,
}

@(private = "file")
State_Queued :: struct {}

@(private = "file")
State_Running :: struct {}

@(private = "file")
State_Gone :: struct {}

// The slot that a `Prepared` and its job share. Crosses threads.
@(private = "file")
Slot :: struct($T: typeid) {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	state:     State(T), // guarded by mutex
	done:      sync.Cond,
	// Destroys a result that no take hands out; nil when `T` owns nothing.
	destroy_t: proc(value: ^T),
}

// The result of work that a `Compile_Job` does on another thread, which
// `prepared_take` waits for while the job runs. Destroying it skips the
// job if it hasn't started.
Prepared :: struct($T: typeid) {
	slot: ^Slot(T), // Strong; nil once taken.
}

// The result of `work`, and the job that does it. Takes ownership of
// `work`, which writes its result through the pointer it is given.
// `destroy_t` (nil when `T` owns nothing) destroys a result that no take
// hands out. Returns memory from `allocator`; free the result with
// `prepared_take` or `prepared_destroy`, and run or discard the job.
prepared_make :: proc(
	work: support.Task(^$T),
	destroy_t: proc(value: ^T),
	allocator := context.allocator,
) -> (
	prepared: Prepared(T),
	job: Compile_Job,
) {
	slot_destroy :: proc(slot: ^Slot(T)) {
		if value, done := &slot.state.(T); done && slot.destroy_t != nil {
			slot.destroy_t(value)
		}
	}
	Job :: struct {
		slot: ^Slot(T), // Strong.
		work: support.Task(^T), // Owned.
	}
	run_job :: proc(job: ^Job) {
		sync.mutex_lock(&job.slot.mutex)
		if _, queued := job.slot.state.(State_Queued); !queued {
			sync.mutex_unlock(&job.slot.mutex)
			return
		}
		job.slot.state = State_Running{}
		sync.mutex_unlock(&job.slot.mutex)
		next: T
		support.task_run(&job.work, &next)
		sync.mutex_lock(&job.slot.mutex)
		job.slot.state = next
		sync.mutex_unlock(&job.slot.mutex)
		sync.cond_broadcast(&job.slot.done)
	}
	release_job :: proc(job: ^Job) {
		support.task_discard(&job.work)
		support.arc_release(job.slot)
	}

	slot := support.arc_create(Slot(T){state = State_Queued{}, destroy_t = destroy_t}, slot_destroy, allocator)
	job_slot := support.arc_clone(slot)
	job = support.job_make(Job{slot = job_slot, work = work}, run_job, release_job, allocator)
	return Prepared(T){slot = slot}, job
}

// The result of the work: once the job is done, waiting for it while
// it runs. false where the job hasn't started, which it then skips: the
// caller does the work itself. Takes ownership of `self`; the caller owns
// the result.
prepared_take :: proc(self: Prepared($T)) -> (value: T, ok: bool) {
	slot := self.slot
	if slot == nil {
		return
	}
	sync.mutex_lock(&slot.mutex)
	for {
		if _, running := slot.state.(State_Running); !running {
			break
		}
		sync.cond_wait(&slot.done, &slot.mutex)
	}
	previous := slot.state
	slot.state = State_Gone{}
	sync.mutex_unlock(&slot.mutex)
	support.arc_release(slot)
	if result, done := previous.(T); done {
		return result, true
	}
	return
}

// Skips the job if it hasn't started, and lets go of the result.
prepared_destroy :: proc(self: ^Prepared($T)) {
	if self.slot == nil {
		return
	}
	slot := self.slot
	self.slot = nil
	sync.mutex_lock(&slot.mutex)
	if _, queued := slot.state.(State_Queued); queued {
		slot.state = State_Gone{}
	}
	sync.mutex_unlock(&slot.mutex)
	support.arc_release(slot)
}
