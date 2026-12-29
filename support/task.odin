package mln_support

// Used only in generic bodies, which a library check without tests does not
// type-check; `@(require)` keeps it from reading as unused there.
@(require) import "base:runtime"

// Work that runs once with an argument, and the values it captured. Either
// `task_run` or `task_discard` ends it; both leave it zero, and do nothing to
// the zero value, which is no task. May be made on one thread and run or
// discarded on another.
Task :: struct($A: typeid) {
	run:     proc(data: rawptr, arg: A),
	discard: proc(data: rawptr),
	data:    rawptr, // Owned: the boxed captures; `task_from_proc`'s proc.
}

// Work that runs once and takes no argument: a `Task` without one, run by
// `job_run` or discarded by `job_discard`.
Job :: struct {
	run:     proc(data: rawptr),
	discard: proc(data: rawptr),
	data:    rawptr, // Owned: the boxed captures; `job_from_proc`'s proc.
}

// A task that calls `run` with a copy of `captured`, boxed in memory from
// `allocator`. Takes ownership of `captured`: `destroy` frees what it still
// owns after `run`, or instead of it when the task is discarded, so a `run`
// that moves a capture elsewhere zeroes it.
task_make :: proc {
	task_make_destroy,
	task_make_plain,
}

@(require_results)
task_make_destroy :: proc(
	captured: $D,
	run: proc(captured: ^D, arg: $A),
	destroy: proc(captured: ^D),
	allocator := context.allocator,
) -> Task(A) {
	Boxed :: struct {
		captured:  D,
		run:       proc(captured: ^D, arg: A),
		destroy:   proc(captured: ^D), // nil when `captured` owns nothing
		allocator: runtime.Allocator,
	}
	boxed := new(Boxed, allocator)
	boxed^ = {captured, run, destroy, allocator}
	return {run = proc(data: rawptr, arg: A) {
			boxed := (^Boxed)(data)
			boxed.run(&boxed.captured, arg)
			if boxed.destroy != nil {
				boxed.destroy(&boxed.captured)
			}
			free(boxed, boxed.allocator)
		}, discard = proc(data: rawptr) {
			boxed := (^Boxed)(data)
			if boxed.destroy != nil {
				boxed.destroy(&boxed.captured)
			}
			free(boxed, boxed.allocator)
		}, data = boxed}
}

// `captured` owns nothing.
@(require_results)
task_make_plain :: proc(captured: $D, run: proc(captured: ^D, arg: $A), allocator := context.allocator) -> Task(A) {
	return task_make_destroy(captured, run, nil, allocator)
}

// A task that calls `run`, which captures nothing; it allocates nothing.
@(require_results)
task_from_proc :: proc(run: proc(arg: $A)) -> Task(A) {
	return {run = proc(data: rawptr, arg: A) {(proc(arg: A))(data)(arg)}, data = rawptr(run)}
}

// Runs the task and frees its captures. `t` is zero before the body runs, so
// the body may put a new task there.
task_run :: proc(t: ^Task($A), arg: A) {
	task := t^
	t^ = {}
	if task.run != nil {
		task.run(task.data, arg)
	}
}

// Frees the captures of a task without running it.
task_discard :: proc(t: ^Task($A)) {
	task := t^
	t^ = {}
	if task.discard != nil {
		task.discard(task.data)
	}
}

// `task_make` for a job.
job_make :: proc {
	job_make_destroy,
	job_make_plain,
}

@(require_results)
job_make_destroy :: proc(
	captured: $D,
	run: proc(captured: ^D),
	destroy: proc(captured: ^D),
	allocator := context.allocator,
) -> Job {
	Boxed :: struct {
		captured:  D,
		run:       proc(captured: ^D),
		destroy:   proc(captured: ^D), // nil when `captured` owns nothing
		allocator: runtime.Allocator,
	}
	boxed := new(Boxed, allocator)
	boxed^ = {captured, run, destroy, allocator}
	return {run = proc(data: rawptr) {
			boxed := (^Boxed)(data)
			boxed.run(&boxed.captured)
			if boxed.destroy != nil {
				boxed.destroy(&boxed.captured)
			}
			free(boxed, boxed.allocator)
		}, discard = proc(data: rawptr) {
			boxed := (^Boxed)(data)
			if boxed.destroy != nil {
				boxed.destroy(&boxed.captured)
			}
			free(boxed, boxed.allocator)
		}, data = boxed}
}

// `captured` owns nothing.
@(require_results)
job_make_plain :: proc(captured: $D, run: proc(captured: ^D), allocator := context.allocator) -> Job {
	return job_make_destroy(captured, run, nil, allocator)
}

// A job that calls `run`, which captures nothing; it allocates nothing.
@(require_results)
job_from_proc :: proc(run: proc()) -> Job {
	return {run = proc(data: rawptr) {(proc())(data)()}, data = rawptr(run)}
}

// Runs the job and frees its captures. `j` is zero before the body runs, so
// the body may put a new job there.
job_run :: proc(j: ^Job) {
	job := j^
	j^ = {}
	if job.run != nil {
		job.run(job.data)
	}
}

// Frees the captures of a job without running it.
job_discard :: proc(j: ^Job) {
	job := j^
	j^ = {}
	if job.discard != nil {
		job.discard(job.data)
	}
}
