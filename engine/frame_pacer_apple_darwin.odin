package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:container/queue"
import "core:strings"
import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"
import AK "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

// The source on macOS: a `CADisplayLink`.
//
// Every pacer's display link runs on one thread that the library starts for
// them, on a run loop that runs for the rest of the process, so a pacer
// needs no run loop of the host's. A display link and its run loop aren't
// thread-safe, so once the link is in that run loop, the pacer touches it
// only on that thread: a call from another thread runs a task there. A link
// that the main thread makes, as AppKit asks, goes to that thread before
// anything else uses it. A display link retains its target until it is
// invalidated, so the target reaches the pacer through `Vsyncs`, which holds
// it weakly.
//
// The thread and its tasks allocate from `support.process_allocator()`.

@(private = "file")
Display_Link_Task :: support.Job

// What `display_link_tasks` returns. The queue lives in the process allocator
// and is made on first use.
@(private = "file")
waiting_link_tasks: struct {
	once:  sync.Once,
	mutex: sync.Mutex,
	tasks: queue.Queue(Display_Link_Task), // guarded by mutex; each Owned
}

// The tasks that wait for the link thread.
@(private = "file")
display_link_tasks :: proc() -> ^type_of(waiting_link_tasks) {
	sync.once_do(&waiting_link_tasks.once, proc() {
		_ = queue.init(&waiting_link_tasks.tasks, allocator = support.process_allocator())
	})
	return &waiting_link_tasks
}

// The link thread, once it started.
@(private = "file")
display_link_thread: struct {
	mutex:  sync.Mutex,
	thread: ^Display_Link_Link_Thread, // guarded by mutex; nil until it started. Never freed.
}

when FEATURE_TESTING {
	// What `display_link_links` returns. Its arrays live in the process
	// allocator.
	@(private = "file")
	tracked_links: struct {
		once:  sync.Once,
		mutex: sync.Mutex,
		links: Display_Link_Tracked_Links, // guarded by mutex
	}

	// The pacers' display links while they live, which a test refreshes in
	// place of the display (`Display_Link_Refreshes`).
	@(private = "file")
	display_link_links :: proc() -> ^type_of(tracked_links) {
		sync.once_do(&tracked_links.once, proc() {
			allocator := support.process_allocator()
			tracked_links.links = {
				links   = make([dynamic]Display_Link_Tracked_Links_Link, allocator),
				resumes = make([dynamic]Display_Link_Tracked_Links_Resume, allocator),
			}
		})
		return &tracked_links
	}

	// Notified when a display link in `display_link_links` resumes.
	@(private = "file")
	display_link_resumed: sync.Cond

	// The pacers' display links, by the thread that made each pacer, which
	// is a test's.
	@(private = "file")
	Display_Link_Tracked_Links :: struct {
		// Each link, with where it reports its refreshes and the thread
		// that made its pacer.
		links:   [dynamic]Display_Link_Tracked_Links_Link, // Owned.
		// How many times the links of each thread's pacers resumed.
		resumes: [dynamic]Display_Link_Tracked_Links_Resume, // Owned.
	}

	// A pacer's link, and what a test needs to refresh it.
	@(private = "file")
	Display_Link_Tracked_Links_Link :: struct {
		link:   Display_Link_Link, // Owned.
		vsyncs: Vsyncs, // Owned.
		maker:  int, // The thread, as `sync.current_thread_id` gives it.
	}

	// How many times the links of one thread's pacers resumed.
	@(private = "file")
	Display_Link_Tracked_Links_Resume :: struct {
		maker: int, // The thread, as `sync.current_thread_id` gives it.
		count: u64,
	}

	// How many times the links of `maker`'s pacers resumed.
	@(private = "file")
	display_link_tracked_links_resumes :: proc(self: ^Display_Link_Tracked_Links, maker: int) -> u64 {
		for resume in self.resumes {
			if resume.maker == maker {
				return resume.count
			}
		}
		return 0
	}

	// Counts a resume of `link`.
	@(private = "file")
	display_link_tracked_links_resumed :: proc(self: ^Display_Link_Tracked_Links, link: ^Display_Link_Link) {
		maker: int
		found := false
		for &tracked in self.links {
			if display_link_link_is(&tracked.link, link) {
				maker = tracked.maker
				found = true
				break
			}
		}
		if !found {
			return
		}
		counted := false
		for &resume in self.resumes {
			if resume.maker == maker {
				resume.count += 1
				counted = true
				break
			}
		}
		if !counted {
			append(&self.resumes, Display_Link_Tracked_Links_Resume{maker, 1})
		}
		sync.cond_broadcast(&display_link_resumed)
	}
}

// The run loop and its source, Core Foundation objects that the link thread and
// its callers share, are used from other threads only through
// `CFRunLoopSourceSignal` and `CFRunLoopWakeUp`, which are thread-safe. Crosses
// threads.
@(private = "file")
Display_Link_Link_Thread :: struct {
	id:       int, // The thread, as `sync.current_thread_id` gives it.
	run_loop: CF.RunLoopRef, // Strong (+1).
	// Signalled to run the tasks.
	source:   CF.RunLoopSourceRef, // Strong (+1).
}

// The thread, which starts on first use and lives for the rest of the process.
@(private = "file")
display_link_link_thread_get :: proc() -> (thread_: ^Display_Link_Link_Thread, err: mln_style.Error) {
	started := &display_link_thread
	sync.guard(&started.mutex)
	if started.thread != nil {
		return started.thread, nil
	}
	allocator := support.process_allocator()
	ready, readied := support.channel_make(Display_Link_Link_Thread, proc(item: ^Display_Link_Link_Thread) {
			CF.Release(item.run_loop)
			CF.Release(item.source)
		}, allocator)
	defer support.receiver_destroy(&readied)
	work := support.job_make(ready, proc(ready: ^support.Sender(Display_Link_Link_Thread)) {
			display_link_run(ready)
		}, proc(ready: ^support.Sender(Display_Link_Link_Thread)) {support.sender_destroy(ready)}, allocator)
	handle, spawn_err := builder_spawn(builder("MLN frame pacer"), work, allocator)
	if spawn_err != platform.NO_ERROR {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "the frame pacer could not start its thread: ")
		support.write_rust_os_error(&message, i32(spawn_err))
		return nil, mln_style.error_failed(strings.to_string(message))
	}
	join_handle_destroy(&handle) // The thread runs alone.
	link_thread, ok := support.receiver_recv(readied)
	if !ok {
		return nil, mln_style.error_failed("the frame pacer's thread could not start its run loop")
	}
	thread_ = new(Display_Link_Link_Thread, allocator)
	thread_^ = link_thread
	started.thread = thread_
	return thread_, nil
}

@(private = "file")
display_link_link_thread_is_current :: proc(self: ^Display_Link_Link_Thread) -> bool {
	return sync.current_thread_id() == self.id
}

// Runs `task` on the thread, after the tasks sent before it. Takes ownership
// of `task`.
@(private = "file")
display_link_link_thread_send :: proc(self: ^Display_Link_Link_Thread, task: Display_Link_Task) {
	{
		tasks := display_link_tasks()
		sync.guard(&tasks.mutex)
		_, _ = queue.push_back(&tasks.tasks, task)
	}
	CF.RunLoopSourceSignal(self.source)
	CF.RunLoopWakeUp(self.run_loop)
}

// Runs `task` on the thread and waits for its result, which the task writes
// through its argument. Takes ownership of `task`.
@(private = "file")
display_link_link_thread_call :: proc(self: ^Display_Link_Link_Thread, task: support.Task(^$R)) -> (result: R) {
	task := task
	if display_link_link_thread_is_current(self) {
		support.task_run(&task, &result)
		return result
	}
	Call :: struct {
		task:   support.Task(^R), // Owned.
		result: ^R, // Borrowed: valid until `done`.
		done:   ^sync.One_Shot_Event, // Borrowed: valid until it is signalled.
	}
	done: sync.One_Shot_Event
	display_link_link_thread_send(self, support.job_make(Call{task, &result, &done}, proc(call: ^Call) {
				support.task_run(&call.task, call.result)
				sync.one_shot_event_signal(call.done)
			}, proc(call: ^Call) {support.task_discard(&call.task)}, support.process_allocator()))
	sync.one_shot_event_wait(&done)
	return result
}

// The link thread's body: sends the thread on `ready` once its run loop can
// take tasks, then runs the loop for the rest of the process.
@(private = "file")
display_link_run :: proc(ready: ^support.Sender(Display_Link_Link_Thread)) {
	// A vsync that waits behind other work delays the frames it demands.
	platform.thread_set_priority(true)
	run_loop := CF.RunLoopGetCurrent()
	if run_loop == nil {
		return
	}
	CF.Retain(run_loop)
	context_ := CF.RunLoopSourceContext {
		version = 0,
		perform = display_link_perform,
	}
	// A version 0 context whose callbacks take no `info`.
	source := CF.RunLoopSourceCreate(nil, 0, &context_)
	if source == nil {
		CF.Release(run_loop)
		return
	}
	// The source also keeps the run loop running: a run loop returns at
	// once while its mode has no source, as it has while no pacer has a
	// display link.
	CF.RunLoopAddSource(run_loop, source, CF.kRunLoopDefaultMode)
	thread_ := Display_Link_Link_Thread {
		id       = sync.current_thread_id(),
		run_loop = run_loop,
		source   = source,
	}
	if !support.sender_send(ready^, thread_) {
		return
	}
	for {
		CF.RunLoopRun()
	}
}

// The source's callback, on the link thread: runs the tasks that wait.
@(private = "file")
display_link_perform :: proc "c" (_info: rawptr) {
	context = support.thread_context(support.process_allocator())
	tasks := display_link_tasks()
	for {
		sync.mutex_lock(&tasks.mutex)
		task, ok := queue.pop_front_safe(&tasks.tasks)
		sync.mutex_unlock(&tasks.mutex)
		if !ok {
			return
		}
		defer free_all(context.temp_allocator)
		support.autorelease_scope()
		support.job_run(&task)
	}
}

@(private)
display_link_limit_range :: proc(limit: Limit) -> CA.FrameRateRange {
	rate := f32(limit.frames_per_second)
	return {minimum = rate, maximum = rate, preferred = rate}
}

// A display link, which only the link thread uses.
//
// The link's methods run only on the thread that makes it, until it hands the
// link to the link thread, and on the link thread after; other threads only
// retain and release it, which is thread-safe. Crosses threads.
@(private = "file")
Display_Link_Link :: ^CA.DisplayLink // Strong (+1).

// Another strong reference to the link; release it with
// `display_link_link_destroy`.
@(private = "file")
display_link_link_clone :: proc(self: ^Display_Link_Link) -> Display_Link_Link {
	self^->retain()
	return self^
}

// Releases the link, if there is one.
@(private = "file")
display_link_link_destroy :: proc(self: ^Display_Link_Link) {
	if self^ == nil {
		return
	}
	self^->release()
	self^ = nil
}

// Resumes the link, which calls back at the next refresh. Runs on
// the link thread.
@(private = "file")
display_link_link_resume :: proc(self: ^Display_Link_Link) {
	self^->setPaused(false)
	when FEATURE_TESTING {
		links := display_link_links()
		sync.guard(&links.mutex)
		display_link_tracked_links_resumed(&links.links, self)
	}
}

// Lets a display with a variable refresh rate slow down to `limit`,
// or, without one, run at its own rate again. Runs on the link
// thread.
@(private = "file")
display_link_link_set_limit :: proc(self: ^Display_Link_Link, limit: Maybe(Limit)) {
	range := CA.FrameRateRangeDefault
	if limit, ok := limit.?; ok {
		range = display_link_limit_range(limit)
	}
	self^->setPreferredFrameRateRange(range)
}

// Runs on the link thread.
@(private = "file")
display_link_link_add_to_current_run_loop :: proc(self: ^Display_Link_Link) {
	// The link thread's own run loop.
	self^->addToRunLoop(NS.RunLoop.currentRunLoop(), NS.DefaultRunLoopMode)
}

when FEATURE_TESTING {
	// Refreshes the link at `time_`, as the display would, unless it is
	// paused, as after the display's refresh. Runs on the link thread.
	@(private = "file")
	display_link_link_refresh_unless_paused :: proc(self: ^Display_Link_Link, vsyncs: ^Vsyncs, time_: time.Duration) {
		if !self^->isPaused() {
			display_link_refreshed(self^, vsyncs, time_)
		}
	}

	// Whether this is `other`.
	@(private = "file")
	display_link_link_is :: proc(self: ^Display_Link_Link, other: ^Display_Link_Link) -> bool {
		return self^ == other^
	}
}

// The instance variable of `Display_Link_Target`.
@(private = "file")
Display_Link_Target_Ivars :: struct {
	vsyncs: Vsyncs, // Owned.
}

// The display link's target. NSObject has no subclassing requirements, and
// the class adds only its instance variable.
@(private = "file", objc_class = "MLNOdinFramePacerTarget", objc_superclass = NS.Object, objc_implement, objc_ivar = Display_Link_Target_Ivars, objc_context_provider = display_link_target_context_provider)
Display_Link_Target :: struct {
	using _: NS.Object,
}

// The target's methods run on the link thread, or on whichever thread
// releases the target last.
@(private = "file")
display_link_target_context_provider :: proc "c" (self: ^Display_Link_Target) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// The display link's callback, on the link thread.
@(private = "file", objc_type = Display_Link_Target, objc_name = "vsync", objc_selector = "vsync:", objc_implement)
display_link_target_vsync :: proc(self: ^Display_Link_Target, link: ^CA.DisplayLink) {
	support.autorelease_scope()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	// The timestamp is in seconds on the host's monotonic clock.
	time_, _ := support.duration_try_from_secs_f64(link->timestamp())
	display_link_refreshed(link, &intrinsics.objc_ivar_get(self).vsyncs, time_)
}

// Destroys the instance variable, then runs the superclass' `dealloc`.
@(private = "file", objc_type = Display_Link_Target, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
display_link_target_dealloc :: proc(self: ^Display_Link_Target) {
	vsyncs_destroy(&intrinsics.objc_ivar_get(self).vsyncs)
	intrinsics.objc_super(self)->dealloc()
}

// A refresh of `link` at `time_`, on the link thread: pauses the link,
// which calls back no more until the pacer schedules another refresh,
// and reports the refresh to `vsyncs`.
@(private = "file")
display_link_refreshed :: proc(link: ^CA.DisplayLink, vsyncs: ^Vsyncs, time_: time.Duration) {
	link->setPaused(true)
	vsyncs_vsync(vsyncs, time_)
}

// Takes ownership of `vsyncs`. Returns a +1 target: the caller releases it.
@(private = "file")
display_link_target_create :: proc(vsyncs: Vsyncs) -> ^Display_Link_Target {
	self := Display_Link_Target.alloc()->init()
	intrinsics.objc_ivar_get(self)^ = {
		vsyncs = vsyncs,
	}
	return self
}

// An `NSView` whose window's display a pacer follows.
@(private)
Display_Link_View :: struct {
	ns_view: rawptr, // Borrowed: valid during the call that makes the pacer.
}

// The view, retained (+1). Runs on the main thread.
@(private = "file")
display_link_view_retain :: proc(self: Display_Link_View) -> (object: ^NS.Object, err: mln_style.Error) {
	// The caller's view, which `frame_pacer_for_view`'s contract makes a view.
	view := (^NS.Object)(self.ns_view)
	if view == nil {
		return nil, mln_style.error_invalid_argument("the frame pacer's view is null")
	}
	view->retain()
	return view, nil
}

// What makes the link: the view, whose link follows its window between
// displays, or the main `NSScreen`. Runs on the main thread, or without
// a view, on any. Returns a +1 object: the caller releases it.
@(private = "file")
display_link_link_owner :: proc(view: Maybe(Display_Link_View)) -> (owner: ^NS.Object, err: mln_style.Error) {
	if view, ok := view.?; ok {
		return display_link_view_retain(view)
	}
	NO_DISPLAY :: "the system has no display for the pacer to follow"
	// An array of screens, or nil without a window server.
	screens := AK.Screen.screens()
	if screens == nil {
		return nil, mln_style.error_failed(NO_DISPLAY)
	}
	// The main display, or nil.
	screen := (^NS.Object)(screens->firstObject())
	if screen == nil {
		return nil, mln_style.error_failed(NO_DISPLAY)
	}
	screen->retain()
	return screen, nil
}

// A new display link, paused and at `limit`, that reports to `vsyncs`.
// macOS's link calls back at its display's highest rate with the default
// range, and follows the view's window to a display with another. Takes
// ownership of `vsyncs`; free the link with `display_link_link_destroy`.
@(private = "file")
display_link_link_make :: proc(
	vsyncs: Vsyncs,
	limit: Maybe(Limit),
	view: Maybe(Display_Link_View),
) -> (
	link: Display_Link_Link,
	err: mln_style.Error,
) {
	target := display_link_target_create(vsyncs)
	defer target->release()
	owner := display_link_link_owner(view) or_return
	defer owner->release()
	// macOS 14 added the method to NSView and NSScreen.
	if !owner->respondsToSelector(intrinsics.objc_find_selector("displayLinkWithTarget:selector:")) {
		return {}, mln_style.error_unsupported("the frame pacer needs macOS 14 or later")
	}
	// The owner is an NSView or an NSScreen, whose methods of this name have
	// one signature.
	link = (^AK.Screen)(owner)->displayLinkWithTarget(target, intrinsics.objc_find_selector("vsync:"))
	if link == nil {
		return {}, mln_style.error_failed("the system has no display for the pacer to follow")
	}
	link->retain()
	link->setPaused(true)
	if limit != nil {
		display_link_link_set_limit(&link, limit)
	}
	return link, nil
}

// What the link thread's task gives back: a link, or why there is none.
@(private = "file")
Display_Link_Link_Result :: struct {
	value: Display_Link_Link, // Owned.
	err:   mln_style.Error, // Owned: in `support.process_allocator()`.
}

// A pacer's display link.
@(private = "file")
Display_Link_Display_Link_Source :: struct {
	vsync_source: Vsync_Source,
	thread:       ^Display_Link_Link_Thread, // Borrowed: valid for the rest of the process.
	link:         Display_Link_Link, // Owned.
}

@(private = "file", rodata)
display_link_display_link_source_vtable := Vsync_Source_VTable {
	schedule  = display_link_display_link_source_schedule,
	set_limit = display_link_display_link_source_set_limit,
	destroy   = display_link_display_link_source_destroy,
}

// A source on a link of `view`'s window's display, or of the main
// display. A view's link is made on the main thread, which must run
// this, and on macOS so is the main display's when this runs there. Takes
// ownership of `vsyncs`. Returns memory from `support.process_allocator()`;
// free with the vtable's `destroy`.
@(private)
display_link_display_link_source_make :: proc(
	vsyncs: Vsyncs,
	limit: Maybe(Limit),
	view: Maybe(Display_Link_View),
) -> (
	source: ^Vsync_Source,
	err: mln_style.Error,
) {
	vsyncs := vsyncs
	support.autorelease_scope()
	main := NS.Thread.isMainThreadStatic()
	if view != nil && !main {
		vsyncs_destroy(&vsyncs)
		return nil, mln_style.error_invalid_state("a frame pacer for a view must be made on the main thread")
	}
	allocator := support.process_allocator()
	when FEATURE_TESTING {
		reports := vsyncs_clone(&vsyncs)
		defer vsyncs_destroy(&reports)
	}

	thread_, thread_err := display_link_link_thread_get()
	if thread_err != nil {
		vsyncs_destroy(&vsyncs)
		return nil, thread_err
	}
	link: Display_Link_Link
	defer display_link_link_destroy(&link)
	if view != nil || main {
		link = display_link_link_make(vsyncs, limit, view) or_return
		// A link calls back on the thread whose run loop it is in.
		add := support.task_make(display_link_link_clone(&link), proc(added: ^Display_Link_Link, _: ^struct{}) {
				display_link_link_add_to_current_run_loop(added)
			}, proc(added: ^Display_Link_Link) {display_link_link_destroy(added)}, allocator)
		_ = display_link_link_thread_call(thread_, add)
	} else {
		Captured :: struct {
			vsyncs: Vsyncs, // Owned.
			limit:  Maybe(Limit),
		}
		make_link := support.task_make(
			Captured{vsyncs, limit},
			proc(captured: ^Captured, made: ^Display_Link_Link_Result) {
				vsyncs := captured.vsyncs
				captured.vsyncs = {}
				link, err := display_link_link_make(vsyncs, captured.limit, nil)
				if err != nil {
					made.err = mln_style.error_clone(err, support.process_allocator())
					return
				}
				display_link_link_add_to_current_run_loop(&link)
				made.value = link
			},
			proc(captured: ^Captured) {vsyncs_destroy(&captured.vsyncs)},
			allocator,
		)
		made := display_link_link_thread_call(thread_, make_link)
		if made.err != nil {
			defer mln_style.error_destroy(&made.err, allocator)
			return nil, mln_style.error_clone(made.err, context.temp_allocator)
		}
		link = made.value
	}

	when FEATURE_TESTING {
		tracked := Display_Link_Tracked_Links_Link{display_link_link_clone(&link), reports, sync.current_thread_id()}
		reports = {}
		links := display_link_links()
		sync.mutex_lock(&links.mutex)
		append(&links.links.links, tracked)
		sync.mutex_unlock(&links.mutex)
	}
	self := new(Display_Link_Display_Link_Source, allocator)
	self^ = {
		vsync_source = {vtable = &display_link_display_link_source_vtable},
		thread = thread_,
		link = link,
	}
	link = {}
	return &self.vsync_source, nil
}

@(private = "file")
display_link_display_link_source_schedule :: proc(self: ^Vsync_Source) {
	self := container_of(self, Display_Link_Display_Link_Source, "vsync_source")
	if display_link_link_thread_is_current(self.thread) {
		display_link_link_resume(&self.link)
		return
	}
	task := support.job_make(display_link_link_clone(&self.link), proc(link: ^Display_Link_Link) {
			display_link_link_resume(link)
		}, proc(link: ^Display_Link_Link) {display_link_link_destroy(link)}, support.process_allocator())
	display_link_link_thread_send(self.thread, task)
}

// Runs later even on the link thread, after the changes sent before
// it, so that the link ends with the last limit.
@(private = "file")
display_link_display_link_source_set_limit :: proc(self: ^Vsync_Source, limit: Maybe(Limit)) {
	self := container_of(self, Display_Link_Display_Link_Source, "vsync_source")
	Captured :: struct {
		link:  Display_Link_Link, // Owned.
		limit: Maybe(Limit),
	}
	captured := Captured{display_link_link_clone(&self.link), limit}
	task := support.job_make(captured, proc(captured: ^Captured) {
			display_link_link_set_limit(&captured.link, captured.limit)
		}, proc(captured: ^Captured) {display_link_link_destroy(&captured.link)}, support.process_allocator())
	display_link_link_thread_send(self.thread, task)
}

// Invalidates the link, which lets go of its target, and frees the source. It
// invalidates the link later even on the link thread, which can drop the
// pacer from its own callback.
@(private = "file")
display_link_display_link_source_destroy :: proc(self: ^Vsync_Source) {
	self := container_of(self, Display_Link_Display_Link_Source, "vsync_source")
	when FEATURE_TESTING {
		links := display_link_links()
		untracked: Display_Link_Tracked_Links_Link
		sync.mutex_lock(&links.mutex)
		// A source's link is tracked once.
		for &tracked, i in links.links.links {
			if display_link_link_is(&tracked.link, &self.link) {
				untracked = tracked
				ordered_remove(&links.links.links, i)
				break
			}
		}
		sync.mutex_unlock(&links.mutex)
		display_link_link_destroy(&untracked.link)
		vsyncs_destroy(&untracked.vsyncs)
	}
	task := support.job_make(display_link_link_clone(&self.link), proc(link: ^Display_Link_Link) {
			link^->invalidate()
		}, proc(link: ^Display_Link_Link) {display_link_link_destroy(link)}, support.process_allocator())
	display_link_link_thread_send(self.thread, task)
	display_link_link_destroy(&self.link)
	free(self, support.process_allocator())
}

when FEATURE_TESTING {
	// Hidden: The display refreshes that a test gives the display links of the
	// pacers that its thread makes, in place of the display, which calls
	// back at no refresh while it sleeps. A refresh of the display that
	// comes first calls back as the test's would, so a test that waits for
	// its waiters' calls passes whether the display sleeps or not. Tests
	// that run at once on threads of one process refresh only their own
	// pacers' links.
	Display_Link_Refreshes :: struct {
		// The test's thread, as `sync.current_thread_id` gives it.
		maker:    int,
		// The resumes of its pacers' links that the last refresh answered.
		answered: u64,
	}

	// Hidden: Refreshes that answer the links of this thread's pacers that
	// resume from now on.
	@(require_results)
	display_link_refreshes_make :: proc() -> Display_Link_Refreshes {
		maker := sync.current_thread_id()
		links := display_link_links()
		sync.guard(&links.mutex)
		return {maker = maker, answered = display_link_tracked_links_resumes(&links.links, maker)}
	}

	// Hidden: Waits until a link of this thread's pacers resumes since the last
	// refresh, as when its pacer schedules a refresh, then refreshes
	// each of them that waits for one at `time_`, on the link thread, as
	// the display would.
	display_link_refreshes_refresh_when_scheduled :: proc(
		self: ^Display_Link_Refreshes,
		time_: time.Duration,
	) -> (
		err: mln_style.Error,
	) {
		Captured :: struct {
			links: [dynamic]Display_Link_Tracked_Links_Link, // Owned.
			time:  time.Duration,
		}
		allocator := support.process_allocator()
		thread_ := display_link_link_thread_get() or_return
		captured := Captured {
			links = make([dynamic]Display_Link_Tracked_Links_Link, allocator),
			time  = time_,
		}
		{
			links := display_link_links()
			sync.guard(&links.mutex)
			for {
				resumes := display_link_tracked_links_resumes(&links.links, self.maker)
				if resumes != self.answered {
					self.answered = resumes
					break
				}
				sync.cond_wait(&display_link_resumed, &links.mutex)
			}
			for &tracked in links.links.links {
				if tracked.maker == self.maker {
					append(
						&captured.links,
						Display_Link_Tracked_Links_Link {
							display_link_link_clone(&tracked.link),
							vsyncs_clone(&tracked.vsyncs),
							tracked.maker,
						},
					)
				}
			}
		}
		refresh := support.task_make(captured, proc(captured: ^Captured, _: ^struct{}) {
				for &tracked in captured.links {
					display_link_link_refresh_unless_paused(&tracked.link, &tracked.vsyncs, captured.time)
				}
			}, proc(captured: ^Captured) {
				for &tracked in captured.links {
					display_link_link_destroy(&tracked.link)
					vsyncs_destroy(&tracked.vsyncs)
				}
				delete(captured.links)
			}, allocator)
		_ = display_link_link_thread_call(thread_, refresh)
		return nil
	}
}
