package mln_ffi_c

import "base:runtime"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import "mln:support"
import "mln:sys/platform"

// The library's thread for parsing and evaluating on behalf of a caller that
// waits for the result, such as a standalone style expression.
//
// JSON and the expressions built from it recurse as deep as the input
// nests, and a host's thread may have little stack: musl's default is 128
// KiB. The work runs here instead, on a stack of a known size, one job at a
// time and in the order the callers send them.

@(private = "file")
Job :: support.Job

// True while running on `mln-parse`, so nested calls (such as a custom
// expression plugin callback invoking standalone expression evaluation)
// execute inline instead of deadlocking on the single-threaded queue.
@(private = "file", thread_local)
on_parse_thread: bool

// The thread's queue, once it has started.
@(private = "file")
parse_jobs: struct {
	mutex:  sync.Mutex,
	sender: Maybe(support.Sender(Job)), // guarded by mutex. Owned.
}

// The thread's queue: a sender of the caller's own, freed with
// `support.sender_destroy`. Starts the thread, which lives as long as the
// process and allocates from the process allocator, on the first call.
@(private = "file")
jobs :: proc() -> (sender: support.Sender(Job), err: Error) {
	state := &parse_jobs
	sync.guard(&state.mutex)
	if started, ok := state.sender.?; ok {
		return support.sender_clone(started), nil
	}
	allocator := support.process_allocator()
	receiver: support.Receiver(Job)
	sender, receiver = support.channel_make(Job, proc(job: ^Job) {support.job_discard(job)}, allocator)
	thread, spawn_err := mln_engine.spawn(
		"mln-parse",
		support.job_make(receiver, proc(receiver: ^support.Receiver(Job)) {
				on_parse_thread = true
				for {
					job := support.receiver_recv(receiver^) or_break
					support.job_run(&job)
					free_all(context.temp_allocator)
				}
			}, proc(receiver: ^support.Receiver(Job)) {
				support.receiver_destroy(receiver)
			}, allocator),
		allocator,
	)
	if spawn_err != platform.NO_ERROR {
		support.sender_destroy(&sender)
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "the parse thread didn't start: ")
		support.write_rust_os_error(&b, i32(spawn_err))
		return {}, error_failed(strings.to_string(b))
	}
	mln_engine.join_handle_destroy(&thread)
	state.sender = support.sender_clone(sender)
	return sender, nil
}

// Runs `work` on the parse thread and waits for its result, or on this thread
// when it is the parse thread. Takes ownership of `work` on every path; it
// writes its result through the pointer it is given.
//
// `work` runs with the caller's `context.allocator` and
// `context.temp_allocator`, which nothing else uses while the caller waits. So
// what it returns, an error in temp memory included, is the caller's as if the
// caller had run it.
@(private)
run :: proc(work: support.Task(^$R)) -> (value: R, err: Error) {
	// A job's reply, on the caller's stack.
	Reply :: struct {
		value: R,
		sent:  bool, // False when the job was discarded before it ran.
		done:  sync.One_Shot_Event,
	}
	Captures :: struct {
		work:           support.Task(^R), // Owned.
		// Borrowed: valid until its `done` is signalled, which zeroes this.
		reply:          ^Reply,
		allocator:      runtime.Allocator,
		temp_allocator: runtime.Allocator,
	}
	run_work :: proc(work: ^support.Task(^R), value: ^R, allocator, temp_allocator: runtime.Allocator) {
		context.allocator = allocator
		context.temp_allocator = temp_allocator
		support.task_run(work, value)
	}
	ended :: proc() -> Error {
		return error_failed("the parse thread ended")
	}

	work := work
	if on_parse_thread {
		support.task_run(&work, &value)
		return value, nil
	}
	reply: Reply
	job := support.job_make(
		Captures{work, &reply, context.allocator, context.temp_allocator},
		proc(captures: ^Captures) {
			reply := captures.reply
			captures.reply = nil
			run_work(&captures.work, &reply.value, captures.allocator, captures.temp_allocator)
			reply.sent = true
			// The caller waits for the reply, so it is there to receive it.
			sync.one_shot_event_signal(&reply.done)
		},
		// A job that is discarded before it ran ends the caller's wait.
		proc(captures: ^Captures) {
			support.task_discard(&captures.work)
			if reply := captures.reply; reply != nil {
				captures.reply = nil
				sync.one_shot_event_signal(&reply.done)
			}
		},
		support.process_allocator(),
	)
	sender, jobs_err := jobs()
	if jobs_err != nil {
		support.job_discard(&job)
		return {}, jobs_err
	}
	sent := support.sender_send(sender, job)
	support.sender_destroy(&sender)
	if !sent {
		return {}, ended()
	}
	sync.one_shot_event_wait(&reply.done)
	if !reply.sent {
		return {}, ended()
	}
	return reply.value, nil
}
