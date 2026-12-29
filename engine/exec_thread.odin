package mln_engine

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"
import "core:sys/posix"

import "mln:support"

// The threads mln-rs starts, and the waits for them to end.
//
// A runtime or a render session owns library threads, which `spawn` starts,
// and a `Joined` waits for one to end when it is destroyed on a host's
// thread. On a library thread it doesn't wait, since the thread it would wait
// for could be waiting for this one: it leaves it to end alone.

when ODIN_OS == .Darwin {
	foreign import libsystem "system:System"

	@(default_calling_convention = "c")
	foreign libsystem {
		// Names the calling thread, with at most 63 bytes.
		@(private = "file")
		pthread_setname_np :: proc(name: cstring) -> posix.Errno ---
		// Sets the calling thread's quality-of-service class; 0 on success.
		@(private = "file")
		pthread_set_qos_class_self_np :: proc(qos_class: c.uint, relative_priority: c.int) -> c.int ---
		// Writes the system-wide id of `thread_`, which must not be joined yet:
		// what `sync.current_thread_id()` returns on it.
		@(private = "file")
		pthread_threadid_np :: proc(thread_: posix.pthread_t, id: ^u64) -> posix.Errno ---
	}
} else {
	// On other systems a thread has no name, keeps its default priority, and
	// has the id 0.
	@(private = "file")
	pthread_setname_np :: proc "c" (name: cstring) -> posix.Errno {return .NONE}
	@(private = "file")
	pthread_set_qos_class_self_np :: proc "c" (qos_class: c.uint, relative_priority: c.int) -> c.int {return 0}
	@(private = "file")
	pthread_threadid_np :: proc "c" (thread_: posix.pthread_t, id: ^u64) -> posix.Errno {return .NONE}
}

// libc's `qos_class_t` values (<sys/qos.h>).
@(private = "file")
QOS_CLASS_USER_INTERACTIVE :: c.uint(0x21)
@(private = "file")
QOS_CLASS_DEFAULT :: c.uint(0x15)

// The stack size of every thread mln-rs starts. Parsing and evaluating style
// JSON, filters and expressions recurses once per nesting level, so a thread
// gets this much whatever the platform's default would give it.
@(private)
STACK_SIZE :: 2 * 1024 * 1024

// A thread to start, with its name and stack size.
Builder :: struct {
	name:       string, // Borrowed: valid until `builder_spawn` returns.
	stack_size: int,
}

// What a thread and its `Join_Handle` share. The last of the two to let go
// frees it.
@(private = "file")
Thread_Packet :: struct($T: typeid) {
	using arc: support.Arc,
	name:      string, // Owned.
	work:      support.Task(^T), // Owned: until the thread runs it.
	value:     T, // Written by the thread as `work` returns, read after the join.
}

// A thread that `builder_spawn`, `spawn` or `spawn_with_priority` started, and
// the result of its work. The zero value names no thread. Crosses threads.
Join_Handle :: struct($T: typeid) {
	thread: posix.pthread_t,
	packet: ^Thread_Packet(T), // Strong; nil once joined or destroyed.
}

// Starts the thread that `self` describes, which runs `work`: a `support.Job`,
// or a `support.Task(^T)` that writes the thread's result through the pointer
// it is given. Takes ownership of `work`, which is discarded if the thread
// can't start. The thread's context allocates from `allocator`, which must
// outlive the thread.
//
// Fails, with what `pthread_create` returned, when the operating system can't
// start the thread; `.NONE` is success. `support.write_rust_os_error` writes
// the error's text.
builder_spawn :: proc {
	builder_spawn_job,
	builder_spawn_task,
}

builder_spawn_job :: proc(
	self: Builder,
	work: support.Job,
	allocator := context.allocator,
) -> (
	thread_: Join_Handle(struct {}),
	err: posix.Errno,
) {
	return builder_spawn_task(self, support.task_make(work, proc(work: ^support.Job, _: ^struct{}) {
				support.job_run(work)
			}, support.job_discard, allocator), allocator)
}

builder_spawn_task :: proc(
	self: Builder,
	work: support.Task(^$T),
	allocator := context.allocator,
) -> (
	thread_: Join_Handle(T),
	err: posix.Errno,
) {
	entry :: proc "c" (arg: rawptr) -> rawptr {
		packet := (^Thread_Packet(T))(arg)
		context = support.thread_context(packet.allocator)
		defer {
			support.run_thread_destructors()
			// The temp arenas that core:os keeps for each thread that calls it.
			runtime.run_thread_local_cleaners()
			runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
		}
		support.autorelease_scope()
		set_current_name(packet.name)
		support.task_run(&packet.work, &packet.value)
		support.arc_release(packet)
		return nil
	}
	packet_destroy :: proc(packet: ^Thread_Packet(T)) {
		delete(packet.name, packet.allocator)
		support.task_discard(&packet.work)
	}

	packet := support.arc_create(
		Thread_Packet(T){name = strings.clone(self.name, allocator), work = work},
		packet_destroy,
		allocator,
	)
	attr: posix.pthread_attr_t
	err = posix.pthread_attr_init(&attr)
	if err == .NONE {
		err = posix.pthread_attr_setstacksize(&attr, c.size_t(self.stack_size))
		if err == .NONE {
			// The thread's own reference, which it releases as it ends.
			support.arc_retain(packet)
			err = posix.pthread_create(&thread_.thread, &attr, entry, packet)
			if err != .NONE {
				support.arc_release(packet)
			}
		}
		posix.pthread_attr_destroy(&attr)
	}
	if err != .NONE {
		support.arc_release(packet)
		return {}, err
	}
	thread_.packet = packet
	return thread_, .NONE
}

// Gives the current thread its name, at most the 63 bytes that macOS keeps.
@(private = "file")
set_current_name :: proc(name: string) {
	buf: [64]u8
	copy(buf[:len(buf) - 1], name)
	_ = pthread_setname_np(cstring(&buf[0]))
}

// Waits for the thread to end and returns the result of its work, which the
// caller owns. Takes ownership of `self`.
join_handle_join :: proc(self: Join_Handle($T)) -> (value: T) {
	if self.packet == nil {
		return
	}
	joined := posix.pthread_join(self.thread, nil)
	assert(joined == .NONE, "failed to join thread") // A thread joined itself.
	value = self.packet.value
	support.arc_release(self.packet)
	return value
}

// The thread's id, as `sync.current_thread_id()` returns it on that thread; 0
// for a handle that names no thread.
join_handle_thread_id :: proc(self: ^Join_Handle($T)) -> int {
	if self.packet == nil {
		return 0
	}
	id: u64
	_ = pthread_threadid_np(self.thread, &id)
	return int(id)
}

// Detaches the thread, which ends alone. A result that owns memory belongs to a
// `join_handle_join`: nothing else frees it.
join_handle_destroy :: proc(self: ^Join_Handle($T)) {
	handle := self^
	self^ = {}
	if handle.packet != nil {
		posix.pthread_detach(handle.thread)
		support.arc_release(handle.packet)
	}
}

// A builder for a thread named `name` with a `STACK_SIZE` stack. It isn't a
// library thread: a `Joined` that is destroyed on it waits, so a thread that a
// runtime's or a session's work may wait for starts with `spawn`. The builder
// borrows `name`.
builder :: proc(name: string) -> Builder {
	return {name = name, stack_size = STACK_SIZE}
}

// How soon the operating system runs a thread that is ready to run.
//
// Every library thread sets its own. It has no effect outside Apple's
// platforms.
Thread_Priority :: enum {
	// An app's default: the default quality-of-service class.
	Normal,
	// The priority of the threads that make a display's frames, ahead of normal
	// threads and on the fast cores of a processor that has slow ones: the
	// user-interactive quality-of-service class.
	Display,
}

// Sets the calling thread's quality-of-service class by its priority. Other
// systems keep their default.
@(private)
set_current_priority :: proc(priority: Thread_Priority) {
	class := QOS_CLASS_USER_INTERACTIVE if priority == .Display else QOS_CLASS_DEFAULT
	_ = pthread_set_qos_class_self_np(class, 0)
}

// Starts a library thread named `name`, with a `STACK_SIZE` stack and
// `.Normal` priority, that runs `work`. Takes ownership of `work`, and
// allocates as `builder_spawn` does.
//
// Fails when the operating system can't start the thread; `.NONE` is success.
spawn :: proc {
	spawn_job,
	spawn_task,
}

spawn_job :: proc(
	name: string,
	work: support.Job,
	allocator := context.allocator,
) -> (
	thread_: Join_Handle(struct {}),
	err: posix.Errno,
) {
	return spawn_with_priority_job(name, .Normal, work, allocator)
}

spawn_task :: proc(
	name: string,
	work: support.Task(^$T),
	allocator := context.allocator,
) -> (
	thread_: Join_Handle(T),
	err: posix.Errno,
) {
	return spawn_with_priority_task(name, .Normal, work, allocator)
}

// Starts a library thread named `name`, with a `STACK_SIZE` stack and
// `priority`, that runs `work`. Takes ownership of `work`, and allocates as
// `builder_spawn` does.
//
// Fails when the operating system can't start the thread; `.NONE` is success.
// A priority that the operating system denies leaves the thread the one it
// started with.
spawn_with_priority :: proc {
	spawn_with_priority_job,
	spawn_with_priority_task,
}

spawn_with_priority_job :: proc(
	name: string,
	priority: Thread_Priority,
	work: support.Job,
	allocator := context.allocator,
) -> (
	thread_: Join_Handle(struct {}),
	err: posix.Errno,
) {
	Captured :: struct {
		priority: Thread_Priority,
		work:     support.Job, // Owned.
	}
	return builder_spawn_task(
		builder(name),
		support.task_make(Captured{priority, work}, proc(captured: ^Captured, _: ^struct{}) {
				set_current_priority(captured.priority)
				on_library_thread = true
				support.job_run(&captured.work)
			}, proc(captured: ^Captured) {
				support.job_discard(&captured.work)
			}, allocator),
		allocator,
	)
}

spawn_with_priority_task :: proc(
	name: string,
	priority: Thread_Priority,
	work: support.Task(^$T),
	allocator := context.allocator,
) -> (
	thread_: Join_Handle(T),
	err: posix.Errno,
) {
	Captured :: struct {
		priority: Thread_Priority,
		work:     support.Task(^T), // Owned.
	}
	return builder_spawn_task(
		builder(name),
		support.task_make(Captured{priority, work}, proc(captured: ^Captured, value: ^T) {
				set_current_priority(captured.priority)
				on_library_thread = true
				support.task_run(&captured.work, value)
			}, proc(captured: ^Captured) {
				support.task_discard(&captured.work)
			}, allocator),
		allocator,
	)
}

// Whether `spawn` started this thread.
@(private = "file", thread_local)
on_library_thread: bool

// Whether the current thread was started by `spawn`.
@(require_results)
is_library_thread :: proc "contextless" () -> bool { 	// lint: static-getter (only `spawn` writes the variable)
	return on_library_thread
}

// A library thread that ends by itself once its owner lets go of it, which
// this waits for when it is destroyed on a host's thread, unless it was
// detached with `joined_detach`. On a library thread, `joined_destroy` leaves
// the thread to end alone. Crosses threads.
Joined :: struct {
	mutex:  sync.Mutex,
	thread: Maybe(Join_Handle(struct {})), // guarded by mutex. Owned.
}

// Waits for `thread_` when the result is destroyed on a host's thread. Takes
// ownership of `thread_`.
@(require_results)
joined_make :: proc(thread_: Join_Handle(struct {})) -> Joined {
	return {thread = thread_}
}

// Leaves the thread to end alone: `joined_destroy` no longer waits for it.
joined_detach :: proc(self: ^Joined) {
	if thread_, ok := joined_take(self); ok {
		join_handle_destroy(&thread_)
	}
}

// Takes the thread handle out so another owner can join it instead of
// `joined_destroy`. The caller owns the result.
@(require_results)
joined_take :: proc(self: ^Joined) -> (handle: Join_Handle(struct {}), ok: bool) {
	sync.guard(&self.mutex)
	thread_ := self.thread
	self.thread = nil
	return thread_.?
}

// Waits for the thread to end, unless this runs on a library thread, which
// leaves it to end alone.
joined_destroy :: proc(self: ^Joined) {
	thread_, ok := self.thread.?
	self.thread = nil
	if !ok {
		return
	}
	if !on_library_thread {
		_ = join_handle_join(thread_)
	} else {
		join_handle_destroy(&thread_)
	}
}
