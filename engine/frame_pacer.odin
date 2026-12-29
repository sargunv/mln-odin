package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Frame pacing: a `Frame_Pacer` calls back at a display's refreshes, at the
// rate a `Limit` allows, so that a host draws each frame when the display
// is ready for it rather than on a timer of its own.
//
// A `Vsync_Source` reports each refresh. `frame_pacer_create` follows the
// platform's display: a `CADisplayLink` on macOS and iOS, and an `AChoreographer`
// on Android. On macOS and iOS `frame_pacer_for_view` follows the display that a
// view's window is on. A host with a source of its own gives it to
// `frame_pacer_with_source`.
//
// Times are durations on a source's monotonic clock.

// Whether `frame_pacer_create` follows this system's display.
HAS_FRAME_PACER :: ODIN_OS == .Darwin || ODIN_PLATFORM_SUBTARGET == .Android

// A frame rate limit.
Limit :: struct {
	frames_per_second: u32,
	period:            time.Duration,
}

// A limit of `frames_per_second`; nil when that is zero.
@(require_results)
limit_make :: proc(frames_per_second: u32) -> Maybe(Limit) {
	if frames_per_second == 0 {
		return nil
	}
	period := time.Second / time.Duration(frames_per_second)
	return Limit{frames_per_second = frames_per_second, period = period}
}

// How early a refresh can come and still count as on time: a display
// that runs at the limit's rate reports refreshes with some jitter, and
// a pacer that skipped each one that came a little early would call
// back at half the rate.
@(private = "file")
limit_slack :: proc(self: Limit) -> time.Duration {
	return self.period / 10
}

// Which refreshes a limit lets the pacer call back at.
//
// It calls back on a grid of the limit's period, so that over any span it
// calls back no more than the limit's rate, give or take one frame. A
// refresh within the slack before the grid's next point takes that point,
// and one that comes a whole period after it, as after an idle spell,
// starts the grid again. A new limit's grid starts a period of it after the
// last callback.
@(private)
Throttle :: struct {
	limit: Maybe(Limit),
	// The grid's next point.
	next:  Maybe(time.Duration),
	// The refresh that the pacer last called back at, with or without a
	// limit.
	last:  Maybe(time.Duration),
}

// Whether the pacer may call back at a refresh at `time_`, which then
// counts as a callback.
@(private)
throttle_admit :: proc(self: ^Throttle, time_: time.Duration) -> bool {
	limit, limited := self.limit.?
	if !limited {
		self.last = time_
		return true
	}
	// A clock that moves backward starts the grid again.
	if last, ok := self.last.?; ok && time_ < last {
		self.next = nil
	}
	// A host's source can report a time near the end of `time.Duration`'s
	// range, where the grid stops.
	next, has_next := self.next.?
	if has_next && intrinsics.saturating_add(time_, limit_slack(limit)) < next {
		return false
	}
	if has_next && time_ < intrinsics.saturating_add(next, limit.period) {
		self.next = intrinsics.saturating_add(next, limit.period)
	} else {
		self.next = intrinsics.saturating_add(time_, limit.period)
	}
	self.last = time_
	return true
}

// Takes `limit` from the next refresh on, counted from the last
// callback: a refresh within the new limit's period after it waits for
// the next.
@(private)
throttle_set_limit :: proc(self: ^Throttle, limit: Maybe(Limit)) {
	self.limit = limit
	self.next = nil
	if limit, limited := limit.?; limited {
		if last, ok := self.last.?; ok {
			self.next = intrinsics.saturating_add(last, limit.period)
		}
	}
}

// A platform's source of display refreshes, embedded in its implementation.
// Crosses threads.
Vsync_Source :: struct {
	vtable: ^Vsync_Source_VTable,
}

// The methods of `Vsync_Source`.
Vsync_Source_VTable :: struct {
	schedule:  proc(self: ^Vsync_Source),
	// nil for a source whose refreshes don't depend on the limit.
	set_limit: proc(self: ^Vsync_Source, limit: Maybe(Limit)),
	// Stops the source and frees it.
	destroy:   proc(self: ^Vsync_Source),
}

// Arranges one call to `vsyncs_vsync` at the display's next refresh.
// It runs on any thread, holding none of the pacer's locks, and doesn't
// block.
vsync_source_schedule :: proc(self: ^Vsync_Source) {
	self.vtable.schedule(self)
}

// Follows a new frame rate limit, which the pacer's throttle applies to
// the refreshes either way. It runs on any thread, holding the pacer's
// limit lock and no other lock of the pacer's, and doesn't block. A source
// whose refreshes don't depend on the limit ignores it.
vsync_source_set_limit :: proc(self: ^Vsync_Source, limit: Maybe(Limit)) {
	if self.vtable.set_limit != nil {
		self.vtable.set_limit(self, limit)
	}
}

// Where a `Vsync_Source` reports refreshes: to its pacer, while it lives.
// A source that the pacer drops can still report the refreshes it
// scheduled, which then go nowhere. Crosses threads.
Vsyncs :: distinct ^Vsyncs_Data // Strong.

// The pacer, once `frame_pacer_with_source` has made it.
@(private)
Vsyncs_Data :: struct {
	using arc: support.Arc,
	pacer:     support.Weak(Frame_Pacer), // Weak. Written once, before `is_set`.
	is_set:    bool, // atomic
}

// A `Vsyncs` that has no pacer yet. Returns memory from `allocator`; free with
// `vsyncs_destroy`.
@(private = "file")
vsyncs_default :: proc(allocator := context.allocator) -> Vsyncs {
	return Vsyncs(
		support.arc_create(Vsyncs_Data{}, proc(self: ^Vsyncs_Data) {support.weak_release(&self.pacer)}, allocator),
	)
}

// Another strong reference to where `self` reports; release it with
// `vsyncs_destroy`.
vsyncs_clone :: proc(self: ^Vsyncs) -> Vsyncs {
	return Vsyncs(support.arc_clone((^Vsyncs_Data)(self^)))
}

// Releases the reference that `self` holds.
vsyncs_destroy :: proc(self: ^Vsyncs) {
	cell := self^
	self^ = nil
	support.arc_release(cell)
}

// Reports a refresh at `time_` on a monotonic clock. The pacer calls its
// waiters on this thread before it returns, when the refresh is one
// that it calls back at.
vsyncs_vsync :: proc(self: ^Vsyncs, time_: time.Duration) {
	cell := self^
	if cell == nil || !sync.atomic_load_explicit(&cell.is_set, .Acquire) {
		return
	}
	if pacer := support.weak_upgrade(cell.pacer); pacer != nil {
		defer support.arc_release(pacer)
		frame_pacer_on_vsync(pacer, time_)
	}
}

// What waits for a pacer's refresh, embedded in its implementation. Crosses
// threads.
Refresh_Waiter :: struct {
	vtable: ^Refresh_Waiter_VTable,
	owner:  ^support.Arc, // the implementation's header
}

// The methods of `Refresh_Waiter`.
Refresh_Waiter_VTable :: struct {
	refresh: proc(self: ^Refresh_Waiter, time_: time.Duration),
}

// The refresh at `time_` on the source's monotonic clock. It runs on the
// source's thread, holding none of the pacer's locks.
refresh_waiter_refresh :: proc(self: ^Refresh_Waiter, time_: time.Duration) {
	self.vtable.refresh(self, time_)
}

// Another strong reference to `self`. Nil is allowed.
refresh_waiter_retain :: proc(self: ^Refresh_Waiter) -> ^Refresh_Waiter {
	return support.arc_clone(self)
}

// Releases a strong reference. Nil is allowed.
refresh_waiter_release :: proc(self: ^Refresh_Waiter) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// A closure as a waiter.
@(private)
Refresh_Waiter_Closure :: struct {
	using arc:      support.Arc,
	refresh_waiter: Refresh_Waiter,
	closure:        support.Closure(proc(env: rawptr, time_: time.Duration)), // Owned.
}

// A waiter that calls `closure`, on whichever thread the refresh comes. Takes
// ownership of `closure`. Returns memory from `allocator`; free with
// `refresh_waiter_release`.
refresh_waiter_from_closure :: proc(
	closure: support.Closure(proc(env: rawptr, time_: time.Duration)),
	allocator := context.allocator,
) -> ^Refresh_Waiter {
	self := support.arc_create(
		Refresh_Waiter_Closure{closure = closure},
		proc(self: ^Refresh_Waiter_Closure) {support.closure_destroy(&self.closure)},
		allocator,
	)
	self.refresh_waiter = {
		vtable = &refresh_waiter_closure_vtable,
		owner  = &self.arc,
	}
	return &self.refresh_waiter
}

@(private = "file", rodata)
refresh_waiter_closure_vtable := Refresh_Waiter_VTable {
	refresh = proc(self: ^Refresh_Waiter, time_: time.Duration) {
		waiter := container_of(self, Refresh_Waiter_Closure, "refresh_waiter")
		waiter.closure.call(waiter.closure.env, time_)
	},
}

// Calls each waiter that requested a refresh (`frame_pacer_request`) once, at
// the first refresh that its limit allows after the request. Dropping the
// pacer drops its source, which stops.
//
// `support.arc_clone` and `support.arc_release` share it. Crosses threads.
Frame_Pacer :: struct {
	using arc:   support.Arc,
	state_mutex: sync.Mutex,
	state:       Pacer_State, // guarded by state_mutex
	// Held while the limit changes, so that the source ends with the
	// throttle's limit.
	limit_lock:  sync.Mutex,
	source:      ^Vsync_Source, // Owned.
}

@(private)
Pacer_State :: struct {
	// The waiters that asked for a refresh since the last callback.
	waiting:   [dynamic]^Refresh_Waiter, // Owned; each Strong.
	// Whether the source has a refresh on its way.
	scheduled: bool,
	throttle:  Throttle,
}

@(private = "file")
pacer_state_destroy :: proc(self: ^Pacer_State) {
	for waiter in self.waiting {
		refresh_waiter_release(waiter)
	}
	delete(self.waiting)
	self^ = {}
}

// A pacer on the platform's main display. It calls back on a thread of
// its own.
//
// Fails with `mln_style.Error_Kind.Unsupported` on other platforms and before
// macOS 14, and with `.Failed` without a display or when the platform source
// cannot start.
//
// The pacer lives in the process allocator, since the platform's thread can
// let go of it, and of the waiters it called, after its owner has: a waiter's
// memory must live as long. Free with `support.arc_release`.
frame_pacer_create :: proc(limit: Maybe(Limit)) -> (pacer: ^Frame_Pacer, err: mln_style.Error) {
	return frame_pacer_with_source(limit, platform_vsync_source_create, support.process_allocator())
}

when ODIN_OS == .Darwin {
	// A pacer on the display that `view`'s window is on. `view` points to an
	// `NSView`, and is not nil.
	//
	// Fails with `mln_style.Error_Kind.Invalid_State` off the main thread, and
	// with `.Unsupported` before macOS 14. The pacer lives in the process
	// allocator, as `frame_pacer_create`'s does; free with
	// `support.arc_release`.
	frame_pacer_for_view :: proc(view: rawptr, limit: Maybe(Limit)) -> (pacer: ^Frame_Pacer, err: mln_style.Error) {
		source :: proc(
			vsyncs: Vsyncs,
			limit: Maybe(Limit),
			view_: ^Display_Link_View,
		) -> (
			source: ^Vsync_Source,
			err: mln_style.Error,
		) {
			return display_link_display_link_source_make(vsyncs, limit, view_^)
		}
		view_ := Display_Link_View{view}
		return frame_pacer_with_source(limit, source, &view_, support.process_allocator())
	}
}

// A pacer on the source that `source` makes from where it reports
// refreshes and the limit.
//
// `source` runs once: it takes ownership of the `Vsyncs` on every path, and the
// pacer of the source it returns. The zero `E` is success; `source`'s error is
// returned as it is. Returns memory from `allocator`, which must outlive the
// source's last `Vsyncs`, on whichever thread that goes; free with
// `support.arc_release`.
frame_pacer_with_source :: proc {
	frame_pacer_with_source_plain,
	frame_pacer_with_source_data,
}

frame_pacer_with_source_plain :: proc(
	limit: Maybe(Limit),
	source: proc(vsyncs: Vsyncs, limit: Maybe(Limit)) -> (source: ^Vsync_Source, err: $E),
	allocator := context.allocator,
) -> (
	pacer: ^Frame_Pacer,
	err: E,
) {
	vsyncs := vsyncs_default(allocator)
	defer vsyncs_destroy(&vsyncs)
	refreshes: ^Vsync_Source
	refreshes, err = source(vsyncs_clone(&vsyncs), limit)
	success: E
	if err != success {
		return nil, err
	}
	return frame_pacer_create_on(&vsyncs, refreshes, limit, allocator), err
}

frame_pacer_with_source_data :: proc(
	limit: Maybe(Limit),
	source: proc(vsyncs: Vsyncs, limit: Maybe(Limit), data: $D) -> (source: ^Vsync_Source, err: $E),
	data: D,
	allocator := context.allocator,
) -> (
	pacer: ^Frame_Pacer,
	err: E,
) {
	vsyncs := vsyncs_default(allocator)
	defer vsyncs_destroy(&vsyncs)
	refreshes: ^Vsync_Source
	refreshes, err = source(vsyncs_clone(&vsyncs), limit, data)
	success: E
	if err != success {
		return nil, err
	}
	return frame_pacer_create_on(&vsyncs, refreshes, limit, allocator), err
}

// The pacer of `source`, which reports its refreshes to `vsyncs`: new, so not
// set yet. Takes ownership of `source`.
@(private = "file", require_results)
frame_pacer_create_on :: proc(
	vsyncs: ^Vsyncs,
	source: ^Vsync_Source,
	limit: Maybe(Limit),
	allocator: runtime.Allocator,
) -> ^Frame_Pacer {
	pacer := support.arc_create(
		Frame_Pacer {
			state = {waiting = make([dynamic]^Refresh_Waiter, allocator), throttle = {limit = limit}},
			source = source,
		},
		frame_pacer_destroy,
		allocator,
	)
	vsyncs^.pacer = support.arc_downgrade(pacer)
	sync.atomic_store_explicit(&vsyncs^.is_set, true, .Release)
	return pacer
}

// Releases the waiters, then frees the source, which stops.
@(private = "file")
frame_pacer_destroy :: proc(self: ^Frame_Pacer) {
	pacer_state_destroy(&self.state)
	if self.source != nil {
		self.source.vtable.destroy(self.source)
	}
}

// Asks for a call to `waiter` at the next refresh that the limit allows.
// A waiter that asked since the last callback waits for that one. The pacer
// takes a strong reference of its own to `waiter` until it calls it.
frame_pacer_request :: proc(self: ^Frame_Pacer, waiter: ^Refresh_Waiter) {
	{
		sync.guard(&self.state_mutex)
		if !slice.contains(self.state.waiting[:], waiter) {
			append(&self.state.waiting, refresh_waiter_retain(waiter))
		}
		scheduled := self.state.scheduled
		self.state.scheduled = true
		if scheduled {
			return
		}
	}
	vsync_source_schedule(self.source)
}

// The frame rate limit.
@(require_results)
frame_pacer_limit :: proc(self: ^Frame_Pacer) -> Maybe(Limit) {
	sync.guard(&self.state_mutex)
	return self.state.throttle.limit
}

// Takes `limit` from the next refresh on, including one that is on its
// way already.
frame_pacer_set_limit :: proc(self: ^Frame_Pacer, limit: Maybe(Limit)) {
	sync.guard(&self.limit_lock)
	{
		sync.guard(&self.state_mutex)
		throttle_set_limit(&self.state.throttle, limit)
	}
	vsync_source_set_limit(self.source, limit)
}

@(private = "file")
frame_pacer_on_vsync :: proc(self: ^Frame_Pacer, time_: time.Duration) {
	due: Maybe([dynamic]^Refresh_Waiter) // Owned; each Strong.
	{
		sync.guard(&self.state_mutex)
		if len(self.state.waiting) == 0 {
			self.state.scheduled = false
			return
		}
		if throttle_admit(&self.state.throttle, time_) {
			self.state.scheduled = false
			due = self.state.waiting
			self.state.waiting = make([dynamic]^Refresh_Waiter, self.allocator)
		}
	}
	if waiters, ok := due.?; ok {
		for waiter in waiters {
			refresh_waiter_refresh(waiter, time_)
		}
		for waiter in waiters {
			refresh_waiter_release(waiter)
		}
		delete(waiters)
	} else {
		// Waits for the next refresh.
		vsync_source_schedule(self.source)
	}
}
