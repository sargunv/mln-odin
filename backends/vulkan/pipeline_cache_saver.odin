package mln_backends_vulkan

import "base:runtime"
import "core:sync"
import "core:time"
import "mln:support"

// A thread that runs each device's save of its pipeline cache once its renderers
// have made no new pipeline for a while, whether or not they draw again: a map that
// has settled draws nothing more. The render thread only schedules the save, and the
// thread reads the cache and writes it.
//
// Each job has an ID: scheduling a job of an ID replaces the pending one and
// postpones it, and cancelling it waits for it if it is running, so that its device
// can destroy what the job reads.

@(private = "file")
Saver_Entry :: struct {
	id:      u64,
	job:     support.Job, // Owned; zero without a `due`.
	// When the job runs next, if it is to.
	due:     Maybe(time.Tick),
	running: bool,
}

// The saver and its thread, which ends once `saver_destroy` closes it. Crosses
// threads.
@(private)
Saver :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// Signalled when an entry is scheduled, finishes running, or the saver closes.
	changed:   sync.Cond,
	entries:   [dynamic]Saver_Entry, // guarded by mutex
	closed:    bool, // guarded by mutex
}

// A saver with a thread of its own, or not `ok` where the thread can't start.
// Returns memory from `allocator`, which must outlive the thread; end it with
// `saver_destroy`.
@(private)
@(require_results)
saver_create :: proc(allocator := context.allocator) -> (saver: ^Saver, ok: bool) {
	saver = support.arc_create(Saver{entries = make([dynamic]Saver_Entry, allocator)}, proc(self: ^Saver) {
			for &entry in self.entries {
				support.job_discard(&entry.job)
			}
			delete(self.entries)
		}, allocator)
	// The thread's own reference.
	support.arc_retain(saver)
	if problem, failed := saver_thread_start(saver).?; failed {
		support.log_event(.Warn, LOG_TARGET_RENDER, "no thread to save pipeline caches on", {"error", problem})
		support.arc_release(saver)
		support.arc_release(saver)
		return nil, false
	}
	return saver, true
}

// Has the thread end after the job that it is running, if any. No pending job runs.
@(private)
saver_destroy :: proc(self: ^Saver) {
	sync.mutex_lock(&self.mutex)
	self.closed = true
	sync.cond_broadcast(&self.changed)
	sync.mutex_unlock(&self.mutex)
	support.arc_release(self)
}

// Runs `job` once `delay` passes without another schedule of `id`, in place of the
// job of `id` that is pending, if one is. Takes ownership of `job`.
@(private)
saver_schedule :: proc(self: ^Saver, id: u64, delay: time.Duration, job: support.Job) {
	due := time.tick_add(time.tick_now(), delay) // lint: clock (a delay of the process's, not of a map's clock)
	sync.mutex_lock(&self.mutex)
	replaced: support.Job
	if index, found := saver_find(self, id); found {
		entry := &self.entries[index]
		replaced = entry.job
		entry.job, entry.due = job, due
	} else {
		append(&self.entries, Saver_Entry{id = id, job = job, due = due})
	}
	sync.cond_broadcast(&self.changed)
	sync.mutex_unlock(&self.mutex)
	support.job_discard(&replaced)
}

// Drops the job of `id`, after it finishes if it is running. Returns whether a job
// was pending, which then never runs.
@(private)
saver_cancel :: proc(self: ^Saver, id: u64) -> (pending: bool) {
	dropped: support.Job
	sync.mutex_lock(&self.mutex)
	for {
		index := saver_find(self, id) or_break
		entry := &self.entries[index]
		if entry.running {
			sync.cond_wait(&self.changed, &self.mutex)
			continue
		}
		pending = entry.due != nil
		dropped = entry.job
		unordered_remove(&self.entries, index)
		break
	}
	sync.mutex_unlock(&self.mutex)
	support.job_discard(&dropped)
	return
}

@(private = "file")
saver_find :: proc(self: ^Saver, id: u64) -> (index: int, ok: bool) {
	for entry, i in self.entries {
		if entry.id == id {
			return i, true
		}
	}
	return 0, false
}

// What the saver's thread does until the saver closes: runs each job that is due,
// and otherwise waits for the next to be.
@(private)
saver_run :: proc(self: ^Saver) {
	sync.mutex_lock(&self.mutex)
	for !self.closed {
		now := time.tick_now() // lint: clock (a delay of the process's, not of a map's clock)
		// The earliest job.
		next: Maybe(time.Duration)
		next_index: int
		for entry, i in self.entries {
			due := entry.due.? or_continue
			delay := time.tick_diff(now, due)
			if earliest, has := next.?; !has || delay < earliest {
				next, next_index = delay, i
			}
		}
		delay, has_next := next.?
		if !has_next {
			sync.cond_wait(&self.changed, &self.mutex)
			continue
		}
		if delay > 0 {
			sync.cond_wait_with_timeout(&self.changed, &self.mutex, delay)
			continue
		}
		entry := &self.entries[next_index]
		id, job := entry.id, entry.job
		entry.job, entry.due, entry.running = {}, nil, true
		sync.mutex_unlock(&self.mutex)
		support.job_run(&job)
		runtime.free_all(context.temp_allocator)
		sync.mutex_lock(&self.mutex)
		if index, found := saver_find(self, id); found {
			self.entries[index].running = false
			// Done, unless it was scheduled again while it ran.
			if self.entries[index].due == nil {
				unordered_remove(&self.entries, index)
			}
		}
		sync.cond_broadcast(&self.changed)
	}
	sync.mutex_unlock(&self.mutex)
}
