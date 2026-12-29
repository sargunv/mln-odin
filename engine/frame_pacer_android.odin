#+build linux:android
package mln_engine

import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/android"
import "core:sys/linux"
import "core:time"

import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// The pacer's source on Android: an `AChoreographer` on a looper thread of the
// library's own.
//
// `AChoreographer` works only on a thread with an `ALooper`, and Android
// keeps each thread's `AChoreographer` in a thread-local pointer that nothing
// frees, so a thread per pacer would leak one, with its `ALooper` and their file
// descriptors, as it ended. Instead every pacer shares one thread, which starts on
// first use and is independent of any caller's thread and looper. While no pacer
// is alive, it is parked on a condition and not in `ALooper_pollOnce`, so that it
// polls nothing if the process exits.
//
// A request registers where its pacer hears of refreshes and signals an eventfd that
// the thread's looper watches, and the watch's callback posts the frame callback.
//
// `AChoreographer` can stop while the phone's display is off, even while a surface
// on another display, such as a car's, still shows the map. So each request also arms
// a timerfd that the looper watches, which sends the frame when the vsync is late.
// Once the timer sent a frame, it sends one every `TIMER_FRAME_INTERVAL` that a
// frame is requested, until a vsync comes first again. The pacer's throttle keeps the
// timer's frames within its limit, as it does the vsyncs, so the source follows no
// limit of its own.
//
// The thread and its state live in the process allocator.

// Longer than a vsync period at the lowest refresh rate that a phone display runs at
// while it is on.
@(private = "file")
VSYNC_TIMEOUT :: 50 * time.Millisecond
@(private = "file")
TIMER_FRAME_INTERVAL :: 16 * time.Millisecond

when ODIN_TEST {
	// Whether the choreographer reports no vsyncs, as a test makes it.
	@(private)
	choreographer_stopped: bool // atomic

	// How many frames the choreographer sent.
	@(private)
	choreographer_vsync_frames: int // atomic
}

// Where a pacer that waits for the next refresh hears of it.
@(private = "file")
Choreographer_Waiting :: struct {
	id:     u64, // The source's.
	vsyncs: Vsyncs, // Strong.
}

// The looper thread that all pacers of the process share. Crosses threads.
@(private = "file")
Choreographer_Thread :: struct {
	event_fd: linux.Fd, // Owned.
	// The thread, as `sync.current_thread_id` gives it. Written before it is shared.
	id:       int,
	mutex:    sync.Mutex,
	// Wakes the thread when `active` leaves 0.
	wake:     sync.Cond,
	// Notifies a thread that drops the last pacer once the looper thread has left
	// `ALooper_pollOnce`, or another pacer became active.
	idle:     sync.Cond,
	// guarded by mutex:
	// How many `Choreographer_Source`s use the thread.
	active:   int,
	// Counts the times that `active` dropped to 0, so that a callback posted before that
	// doesn't answer the requests after it.
	epoch:    u64,
	// Whether the looper thread is in its `ALooper_pollOnce` loop, and not parked.
	polling:  bool,
	// Whether the looper thread ended after an `ALOOPER_POLL_ERROR`.
	failed:   bool,
	last_id:  u64,
	// The pacers that wait for the next refresh, by ascending id.
	waiting:  [dynamic]Choreographer_Waiting, // Owned.
}

@(private = "file")
choreographer_thread: struct {
	mutex:  sync.Mutex,
	thread: ^Choreographer_Thread, // guarded by mutex; nil until it started. Never freed.
}

// The shared looper thread, which starts on first use.
@(private = "file")
choreographer_thread_get :: proc() -> (shared: ^Choreographer_Thread, err: mln_style.Error) {
	sync.guard(&choreographer_thread.mutex)
	if choreographer_thread.thread != nil {
		return choreographer_thread.thread, nil
	}
	event_fd, event_err := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
	if event_err != .NONE {
		return nil, mln_style.error_failed("the frame pacer could not create an eventfd")
	}
	allocator := support.process_allocator()
	thread_ := new(Choreographer_Thread, allocator)
	thread_.event_fd = event_fd
	thread_.waiting = make([dynamic]Choreographer_Waiting, allocator)
	defer if err != nil {
		linux.close(thread_.event_fd)
		delete(thread_.waiting)
		free(thread_, allocator)
	}

	Start :: struct {
		thread: ^Choreographer_Thread, // Borrowed: valid until `ready` has got an error.
		ready:  support.Sender(mln_style.Error), // Owned.
	}
	ready, readied := support.channel_make(mln_style.Error, allocator = allocator)
	defer support.receiver_destroy(&readied)
	work := support.job_make(Start{thread_, ready}, proc(start: ^Start) {
			looper_run(start.thread, &start.ready)
		}, proc(start: ^Start) {support.sender_destroy(&start.ready)}, allocator)
	handle, spawn_err := builder_spawn(builder("MLN frame pacer"), work, allocator)
	if spawn_err != platform.NO_ERROR {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "the frame pacer could not start its thread: ")
		support.write_rust_os_error(&message, i32(spawn_err))
		return nil, mln_style.error_failed(strings.to_string(message))
	}
	err, _ = support.receiver_recv(readied)
	if err != nil {
		join_handle_join(handle)
		return nil, err
	}
	join_handle_destroy(&handle) // The thread runs alone.
	choreographer_thread.thread = thread_
	return thread_, nil
}

// Signals the looper's eventfd. A write that fails because the counter is full
// still leaves the looper a signal to read.
@(private = "file")
choreographer_thread_wake :: proc(self: ^Choreographer_Thread) {
	one := u64(1)
	for {
		if _, err := linux.write(self.event_fd, slice.bytes_from_ptr(&one, size_of(one))); err != .EINTR {
			return
		}
	}
}

// What only the looper thread uses.
@(private = "file")
Looper :: struct {
	thread:          ^Choreographer_Thread, // Borrowed: valid while the looper thread runs.
	looper:          ^android.ALooper, // Borrowed: valid while its thread runs.
	choreographer:   ^android.AChoreographer, // Borrowed: valid while its thread runs.
	timer_fd:        linux.Fd, // Owned.
	// Whether a pacer waits for a frame that neither a vsync nor the timer has sent.
	requested:       bool,
	// Whether a frame callback is posted that the choreographer has not called.
	frame_posted:    bool,
	// The thread's `epoch` when that callback was posted.
	posted_epoch:    u64,
	// Whether the timer sent the last frame.
	vsync_stopped:   bool,
	last_frame_time: Maybe(time.Duration),
}

// Arms the timer to expire once after `delay`, or disarms it for a zero `delay`.
@(private = "file")
looper_arm_timer :: proc(self: ^Looper, delay: time.Duration) {
	spec := linux.ITimer_Spec {
		value = {time_sec = uint(delay / time.Second), time_nsec = uint(delay % time.Second)},
	}
	linux.timerfd_settime(self.timer_fd, {}, &spec, nil)
}

// Reads the counter of an eventfd or a timerfd, and whether there was one to read.
@(private = "file")
read_counter :: proc(fd: linux.Fd) -> bool {
	count: u64
	read, err := linux.read(fd, slice.bytes_from_ptr(&count, size_of(count)))
	return err == .NONE && read == size_of(count)
}

// The clock of a frame callback's time.
@(private = "file")
monotonic_now :: proc() -> time.Duration {
	now, _ := linux.clock_gettime(.MONOTONIC)
	return time.Duration(now.time_sec) * time.Second + time.Duration(now.time_nsec)
}

// Sends a frame at `time_` to every pacer that waits. With an `expected_epoch`, that of a
// vsync, it sends none when the thread's epoch is another, and returns false.
@(private = "file")
looper_send_frame :: proc(self: ^Looper, time_: time.Duration, expected_epoch: Maybe(u64)) -> (sent: bool) {
	waiting: [dynamic]Choreographer_Waiting
	expected, is_vsync := expected_epoch.?
	{
		sync.guard(&self.thread.mutex)
		if is_vsync && self.thread.epoch != expected {
			return false
		}
		waiting = self.thread.waiting
		self.thread.waiting = make([dynamic]Choreographer_Waiting, waiting.allocator)
	}
	defer delete(waiting)
	self.requested = false
	self.vsync_stopped = !is_vsync
	looper_arm_timer(self, 0)
	if len(waiting) == 0 {
		return true
	}
	// A vsync's time can come before the time of a timer frame sent just before it.
	frame_time := time_
	if last, ok := self.last_frame_time.?; ok {
		frame_time = max(frame_time, last + 1)
	}
	self.last_frame_time = frame_time
	when ODIN_TEST {
		if is_vsync {
			sync.atomic_add_explicit(&choreographer_vsync_frames, 1, .Seq_Cst)
		}
	}
	for &waiter in waiting {
		vsyncs_vsync(&waiter.vsyncs, frame_time)
		vsyncs_destroy(&waiter.vsyncs)
	}
	return true
}

// Whether a frame callback would be called: false only where a test stopped the
// choreographer.
@(private = "file")
choreographer_runs :: proc() -> bool {
	when ODIN_TEST {
		return !sync.atomic_load_explicit(&choreographer_stopped, .Seq_Cst)
	} else {
		return true
	}
}

@(private = "file")
looper_post_frame :: proc(self: ^Looper, epoch: u64) {
	self.frame_posted = true
	self.posted_epoch = epoch
	android.AChoreographer_postFrameCallback64(self.choreographer, on_frame, self)
}

// Asks for a frame.
@(private = "file")
looper_request_frame :: proc(self: ^Looper, epoch: u64) {
	if self.requested {
		return
	}
	self.requested = true
	// A frame callback that is still posted serves this request or, if it is of an
	// earlier epoch, posts another once it is called.
	if !self.frame_posted && choreographer_runs() {
		looper_post_frame(self, epoch)
	}
	looper_arm_timer(self, TIMER_FRAME_INTERVAL if self.vsync_stopped else VSYNC_TIMEOUT)
}

// The choreographer's callback, at the vsync after the one that posted it.
@(private = "file")
on_frame :: proc "c" (frame_time_nanos: i64, data: rawptr) {
	context = support.thread_context(support.process_allocator())
	defer free_all(context.temp_allocator)
	self := (^Looper)(data)
	self.frame_posted = false
	if !self.requested {
		// A frame callback that was posted before the timer took over shows that
		// vsyncs arrive again.
		self.vsync_stopped = false
		return
	}
	if looper_send_frame(self, time.Duration(max(frame_time_nanos, 0)), self.posted_epoch) {
		return
	}
	// The callback is of an earlier epoch. If a pacer waits in the new one, post another,
	// and keep `requested` and the timer.
	self.vsync_stopped = false
	sync.mutex_lock(&self.thread.mutex)
	epoch, has_waiting := self.thread.epoch, len(self.thread.waiting) > 0
	sync.mutex_unlock(&self.thread.mutex)
	if has_waiting && choreographer_runs() {
		looper_post_frame(self, epoch)
	} else {
		self.requested = false
		looper_arm_timer(self, 0)
	}
}

// The looper's callback for the eventfd. Its result, 1, keeps the watch.
@(private = "file")
on_signal :: proc "c" (fd: i32, _: android.ALooperEvents, data: rawptr) -> i32 {
	context = support.thread_context(support.process_allocator())
	self := (^Looper)(data)
	read_counter(linux.Fd(fd))
	sync.mutex_lock(&self.thread.mutex)
	epoch, has_waiting := self.thread.epoch, len(self.thread.waiting) > 0
	sync.mutex_unlock(&self.thread.mutex)
	if has_waiting {
		looper_request_frame(self, epoch)
	}
	return 1
}

// The looper's callback for the timerfd. Its result, 1, keeps the watch.
@(private = "file")
on_timer :: proc "c" (fd: i32, _: android.ALooperEvents, data: rawptr) -> i32 {
	context = support.thread_context(support.process_allocator())
	defer free_all(context.temp_allocator)
	self := (^Looper)(data)
	// A timer that a frame disarmed after it expired has nothing to read.
	if read_counter(linux.Fd(fd)) && self.requested {
		looper_send_frame(self, monotonic_now(), nil)
	}
	return 1
}

// The looper thread's body: sends nil on `ready` once the looper can take requests, or
// the error that ends the thread.
@(private = "file")
looper_run :: proc(thread_: ^Choreographer_Thread, ready: ^support.Sender(mln_style.Error)) {
	thread_.id = sync.current_thread_id()
	// A vsync that waits behind other work delays the frames it demands.
	platform.thread_set_priority(true)

	self := Looper {
		thread   = thread_,
		looper   = android.ALooper_prepare({}),
		timer_fd = -1,
	}
	if self.looper == nil {
		support.sender_send(ready^, mln_style.error_failed("the frame pacer could not prepare an ALooper"))
		return
	}
	// The timer and both watches come before the choreographer, which nothing frees, so
	// that a failure here leaks none.
	timer_err: linux.Errno
	self.timer_fd, timer_err = linux.timerfd_create(.MONOTONIC, {.CLOEXEC, .NONBLOCK})
	if timer_err != .NONE {
		support.sender_send(ready^, mln_style.error_failed("the frame pacer could not create a timerfd"))
		return
	}
	defer {
		android.ALooper_removeFd(self.looper, i32(thread_.event_fd))
		android.ALooper_removeFd(self.looper, i32(self.timer_fd))
		linux.close(self.timer_fd)
	}
	watch :: proc(self: ^Looper, fd: linux.Fd, callback: android.ALooper_callbackFunc) -> bool {
		return(
			android.ALooper_addFd(self.looper, i32(fd), android.ALOOPER_POLL_CALLBACK, {.INPUT}, callback, self) ==
			1 \
		)
	}
	if !watch(&self, thread_.event_fd, on_signal) {
		support.sender_send(ready^, mln_style.error_failed("the frame pacer could not watch its eventfd"))
		return
	}
	if !watch(&self, self.timer_fd, on_timer) {
		support.sender_send(ready^, mln_style.error_failed("the frame pacer could not watch its timerfd"))
		return
	}
	self.choreographer = android.AChoreographer_getInstance()
	if self.choreographer == nil {
		support.sender_send(ready^, mln_style.error_failed("the frame pacer could not get an AChoreographer"))
		return
	}
	support.sender_send(ready^, nil)

	for {
		{
			sync.guard(&thread_.mutex)
			thread_.polling = false
			sync.cond_broadcast(&thread_.idle)
			for thread_.active == 0 {
				sync.cond_wait(&thread_.wake, &thread_.mutex)
			}
			thread_.polling = true
		}

		poll_failed := false
		for !poll_failed {
			sync.mutex_lock(&thread_.mutex)
			active := thread_.active > 0
			sync.mutex_unlock(&thread_.mutex)
			if !active {
				break
			}
			poll_failed = android.ALooper_pollOnce(-1, nil, nil, nil) == android.ALOOPER_POLL_ERROR
		}

		self.requested = false
		looper_arm_timer(&self, 0)

		if poll_failed {
			sync.guard(&thread_.mutex)
			thread_.failed = true
			thread_.polling = false
			sync.cond_broadcast(&thread_.idle)
			return
		}
	}
}

// A pacer's handle to the shared looper thread.
@(private = "file")
Choreographer_Source :: struct {
	vsync_source: Vsync_Source,
	thread:       ^Choreographer_Thread, // Borrowed: valid while the process runs.
	id:           u64,
	vsyncs:       Vsyncs, // Strong.
}

@(private = "file", rodata)
choreographer_source_vtable := Vsync_Source_VTable {
	schedule = choreographer_source_schedule,
	destroy  = choreographer_source_destroy,
}

// The source that reports the display's refreshes to `vsyncs`, which it takes ownership
// of on every path. Returns memory from `support.process_allocator()`; free with the
// vtable's `destroy`.
@(private)
platform_vsync_source_create :: proc(
	vsyncs: Vsyncs,
	_: Maybe(Limit),
) -> (
	source: ^Vsync_Source,
	err: mln_style.Error,
) {
	vsyncs := vsyncs
	defer vsyncs_destroy(&vsyncs)
	thread_ := choreographer_thread_get() or_return
	sync.mutex_lock(&thread_.mutex)
	failed := thread_.failed
	if !failed {
		thread_.active += 1
		thread_.last_id += 1
		sync.cond_broadcast(&thread_.wake)
		sync.cond_broadcast(&thread_.idle)
	}
	id := thread_.last_id
	sync.mutex_unlock(&thread_.mutex)
	if failed {
		return nil, mln_style.error_failed("the frame pacer's looper stopped with an error")
	}
	self := new(Choreographer_Source, support.process_allocator())
	self^ = {
		vsync_source = {vtable = &choreographer_source_vtable},
		thread = thread_,
		id = id,
		vsyncs = vsyncs_clone(&vsyncs),
	}
	return &self.vsync_source, nil
}

@(private = "file")
choreographer_source_schedule :: proc(source: ^Vsync_Source) {
	self := container_of(source, Choreographer_Source, "vsync_source")
	{
		sync.guard(&self.thread.mutex)
		waiting := &self.thread.waiting
		at := len(waiting)
		for at > 0 && waiting[at - 1].id > self.id {
			at -= 1
		}
		if at == 0 || waiting[at - 1].id != self.id {
			inject_at(waiting, at, Choreographer_Waiting{self.id, vsyncs_clone(&self.vsyncs)})
		}
	}
	choreographer_thread_wake(self.thread)
}

// Frees the source. With the last one the thread stops polling, and this waits until it is
// parked, unless it runs on that thread, as when a pacer is released by its own waiter.
@(private = "file")
choreographer_source_destroy :: proc(source: ^Vsync_Source) {
	self := container_of(source, Choreographer_Source, "vsync_source")
	defer free(self, support.process_allocator())
	defer vsyncs_destroy(&self.vsyncs)
	thread_ := self.thread
	forgotten: Vsyncs
	defer vsyncs_destroy(&forgotten)
	sync.guard(&thread_.mutex)
	for &waiting, i in thread_.waiting {
		if waiting.id == self.id {
			forgotten = waiting.vsyncs
			ordered_remove(&thread_.waiting, i)
			break
		}
	}
	thread_.active -= 1
	if thread_.active > 0 {
		return
	}
	thread_.epoch += 1
	choreographer_thread_wake(thread_)
	if sync.current_thread_id() == thread_.id {
		return
	}
	for thread_.polling && thread_.active == 0 {
		sync.cond_wait(&thread_.idle, &thread_.mutex)
	}
}
