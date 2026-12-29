package mln_ffi_runtime

import "base:runtime"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// What a session's thread needs to build its `mln_engine.Target_Session`.
//
// `Session_State.init` holds it as a `support.Erased` until `worker_build`
// takes it. Crosses threads.
@(private)
Init :: struct {
	plan:               mln_engine.Target_Plan(mln_engine.Device_Surface), // Owned.
	scale_factor:       f64,
	factory:            mln_engine.Renderer_Factory, // Owned.
	tile_cache_enabled: bool,
	// Why the session's device couldn't be made before the build: in the
	// browser, whose WebGPU makes devices asynchronously. Always nil in this
	// build.
	failure:            mln_style.Error, // Owned.
	// The session's, which `failure` is from.
	allocator:          runtime.Allocator,
}

// For an `Init` that nothing built.
@(private)
init_destroy :: proc(self: ^Init) {
	mln_engine.target_plan_destroy(&self.plan)
	mln_engine.renderer_factory_destroy(&self.factory)
	mln_style.error_destroy(&self.failure, self.allocator)
	self^ = {}
}

// Builds the session's `mln_engine.Target_Session`, on the thread that renders
// with it from then on.
//
// Takes ownership of `self` on every path, and borrows `events`, which the
// renderer keeps a handle of its own to. Returns memory from `self.allocator`;
// free it with `mln_engine.target_session_destroy`. The error lives in temp
// memory.
@(private, require_results)
init_build :: proc(
	self: Init,
	events: ^mln_engine.Renderer_Events,
) -> (
	session: mln_engine.Target_Session,
	err: mln_style.Error,
) {
	self := self
	defer init_destroy(&self)
	allocator := self.allocator
	if self.failure != nil {
		err = mln_style.error_clone(self.failure, context.temp_allocator)
		return
	}
	scale_factor := self.scale_factor
	size := self.plan.size
	borrowed_ring: Maybe(mln_engine.Borrowed_Ring)
	if ring := mln_engine.target_plan_borrowed_ring(&self.plan); ring != nil {
		borrowed_ring = mln_engine.borrowed_ring_clone(ring, allocator)
	}
	// What the session doesn't take over.
	defer if ring, ok := &borrowed_ring.?; ok {
		mln_engine.borrowed_ring_destroy(ring)
	}
	physical := mln_engine.physical_size(size, scale_factor) or_return
	plan := self.plan
	self.plan = {}
	local := mln_engine.target_plan_build(plan, physical, nil, allocator) or_return
	waker := invalidate(events, allocator)
	mln_engine.renderer_factory_install(
		&self.factory,
		&local,
		f32(scale_factor),
		self.tile_cache_enabled,
		waker,
		events,
		allocator,
	)
	support.arc_release(waker)
	session = mln_engine.target_session_make(local, self.factory, size, scale_factor, borrowed_ring)
	self.factory = {}
	borrowed_ring = nil
	return
}

// The worker of `shared`'s session, from the session's `Init`; `ok` is false
// when an earlier build or an abandon took it. The caller owns the worker.
//
// The gate covers taking the plan as well as building it. An abandon
// that finds the plan still here needn't wait for any graphics calls.
@(private, require_results)
worker_build :: proc(shared: ^Session_Shared) -> (worker: Worker, ok: bool) {
	sync.guard(&shared.gate)
	erased: support.Erased
	if sync.guard(&shared.state_mutex) {
		erased = shared.state.init
		shared.state.init = {}
	}
	defer support.erased_destroy(&erased)
	init := support.erased_get(erased, Init) or_return
	taken := init^
	init^ = {}
	return worker_make(support.arc_clone(shared), taken), true
}

// The renderer's waker for queued reporting: it asks the map for an update
// through `events`, the queue the renderer reports to.
//
// A new strong reference, which holds a handle of its own to `events`, in
// memory from `allocator`, the session's, as any thread may let go of it.
@(private, require_results)
invalidate :: proc(
	events: ^mln_engine.Renderer_Events,
	allocator := context.allocator,
) -> ^mln_engine.Event_Queue_Waker {
	return support.arc_closure_create(mln_engine.event_queue_clone(events), proc(env: rawptr) {
			mln_engine.event_queue_push((^mln_engine.Renderer_Events)(env), mln_engine.Renderer_Event_Invalidate{})
		}, mln_engine.event_queue_destroy, allocator)
}
