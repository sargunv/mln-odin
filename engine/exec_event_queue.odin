package mln_engine

import "core:sync"

import "mln:support"

// A queue of events that producers push and one owner drains.
//
// Producers on any thread push events. The owner takes them all at once, in
// the order they were pushed, when it's ready to handle them. An optional
// waker tells the owner that the queue has events again.

// Tells the owner of a queue that the queue has events to take. It runs on the
// thread that pushed the event, so it must not take the events itself there: it
// schedules the owner to do it, as by posting to its `Queue`.
Event_Queue_Waker :: support.Arc_Closure(proc(env: rawptr))

@(private = "file")
Shared :: struct($T: typeid) {
	using arc:    support.Arc,
	events_mutex: sync.Mutex,
	events:       [dynamic]T, // guarded by events_mutex. Owned.
	waker_mutex:  sync.Mutex,
	waker:        ^Event_Queue_Waker, // guarded by waker_mutex. Strong; nil for none.
	// nil when `T` owns nothing. Runs with `context.allocator` set to the
	// block's allocator, as `event_queue_make` says.
	destroy_t:    proc(event: ^T),
}

// Destroys the events never taken, then the waker.
@(private = "file")
shared_destroy :: proc(self: ^Shared($T)) {
	if self.destroy_t != nil {
		for &event in self.events {
			support.destroy_with(&event, self.destroy_t, self.allocator)
		}
	}
	delete(self.events)
	support.arc_release(self.waker)
}

// A queue of events. Clones push to and take from the same queue. Crosses
// threads.
Event_Queue :: struct($T: typeid) {
	shared: ^Shared(T), // Strong.
}

// Another handle to the same queue; destroy it with `event_queue_destroy`.
@(require_results)
event_queue_clone :: proc(self: ^Event_Queue($T)) -> Event_Queue(T) {
	return {support.arc_clone(self.shared)}
}

// Gives up the handle; the last one, on whichever thread it is, destroys the
// events never taken and the waker.
event_queue_destroy :: proc(self: ^Event_Queue($T)) {
	support.arc_release(self.shared)
	self^ = {}
}

// An empty queue without a waker. `destroy_t` (nil when `T` owns nothing) drops
// an event that no take hands out, with `context.allocator` set to `allocator`,
// since any thread may let go of the last handle: an event's memory comes from
// `allocator`, or `destroy_t` knows its own. Returns memory from `allocator`; free
// with `event_queue_destroy`.
@(require_results)
event_queue_make :: proc($T: typeid, destroy_t: proc(event: ^T), allocator := context.allocator) -> Event_Queue(T) {
	shared := Shared(T) {
		events    = make([dynamic]T, allocator),
		destroy_t = destroy_t,
	}
	return {support.arc_create(shared, shared_destroy, allocator)}
}

// Adds `event` at the end of the queue. The waker runs when the queue was
// empty, after the queue is unlocked. Takes ownership of `event`.
event_queue_push :: proc(self: ^Event_Queue($T), event: T) {
	sync.mutex_lock(&self.shared.events_mutex)
	append(&self.shared.events, event)
	was_empty := len(self.shared.events) == 1
	sync.mutex_unlock(&self.shared.events_mutex)
	if was_empty {
		sync.mutex_lock(&self.shared.waker_mutex)
		waker := support.arc_clone(self.shared.waker)
		sync.mutex_unlock(&self.shared.waker_mutex)
		if waker != nil {
			waker.closure.call(waker.closure.env)
			support.arc_release(waker)
		}
	}
}

// Takes every event in the queue, oldest first. The queue keeps its buffer for
// the events pushed next. The caller owns the events. Returns memory from
// `allocator`.
@(require_results)
event_queue_take :: proc(self: ^Event_Queue($T), allocator := context.allocator) -> [dynamic]T {
	sync.guard(&self.shared.events_mutex)
	events := make([dynamic]T, 0, len(self.shared.events), allocator)
	append(&events, ..self.shared.events[:])
	clear(&self.shared.events)
	return events
}

// Whether the queue has no events. A push counts once it has queued its event,
// before it runs the waker.
@(private)
@(require_results)
event_queue_is_empty :: proc(self: ^Event_Queue($T)) -> bool {
	sync.guard(&self.shared.events_mutex)
	return len(self.shared.events) == 0
}

// Sets the waker that the queue runs when it gets an event while empty (nil
// removes it). A queue that already has events runs the new waker at once.
// Takes ownership of `waker`, one strong reference.
event_queue_set_waker :: proc(self: ^Event_Queue($T), waker: ^Event_Queue_Waker) {
	// Kept for the call below, when another thread may replace it.
	own := support.arc_clone(waker)
	sync.mutex_lock(&self.shared.waker_mutex)
	previous := self.shared.waker
	self.shared.waker = waker
	sync.mutex_unlock(&self.shared.waker_mutex)
	support.arc_release(previous)
	if own != nil {
		if !event_queue_is_empty(self) {
			own.closure.call(own.closure.env)
		}
		support.arc_release(own)
	}
}
