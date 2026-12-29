package mln_ffi_runtime

import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Attaches a render target to `map_`, running `on_claim` with the attachment ID
// and claim sequence before a caller-driven target's driver-work wake is
// installed. `reply` receives the attach result once the target builds and
// binds to the map, and is destroyed without running if this call returns an
// error.
//
// Takes ownership of `target`, `options` and `reply` on every path. `on_claim`
// gets `data` and runs at most once; nil: none. The session's memory is from
// the runtime's allocator. The error lives in temp memory.
@(private)
attach :: proc(
	map_: ^Map,
	target: mln_engine.Map_Target,
	options: Attach_Options,
	reply: Reply(struct {}),
	on_claim: proc(id, claim_order: u64, data: rawptr) = nil,
	data: rawptr = nil,
) -> (
	err: mln_style.Error,
) {
	reply := reply
	options := options
	allocator := map_.handle.shared.arc.allocator
	id := Session_Id(sync.atomic_add_explicit(&next_session_id, 1, .Relaxed))
	unleased, plan_err := mln_engine.map_target_plan(target, allocator)
	if plan_err != nil {
		reply_destroy(&reply)
		attach_options_destroy(&options)
		return plan_err
	}
	size := unleased.size
	kind := mln_engine.target_plan_kind(&unleased)
	plan, lease := mln_engine.target_plan_lease_devices(unleased)
	driver := options.driver
	scale_factor := map_scale_factor(map_)
	// Without a ring, the zero value has no slots.
	ring, _ := mln_engine.target_kind_ring(kind)
	shared := support.arc_create(
		Session_Shared {
			id = id,
			driver = driver,
			queue = session_queue_make(allocator),
			thread = map_.handle.shared.runtime.thread if driver == .Core_Worker else 0,
			state = {
				lifecycle = .Attaching,
				size = size,
				scale_factor = scale_factor,
				sent_scale_factor = scale_factor,
				generation = map_shared_next_target_generation(map_.handle.shared),
				has_target = true,
				results = make([dynamic]mln_engine.Frame_Result, allocator),
				redraw_armed = true,
				detach_waiters = make([dynamic]Resolver(struct {}), allocator),
				release_waiters = make([dynamic]Resolver(struct {}), allocator),
				pending = mln_style.sorted_map_make(
					Work_Id,
					^Pending_Work,
					nil,
					proc(work: ^^Pending_Work) {pending_work_destroy(work^)},
					allocator = allocator,
				),
				map_ = support.arc_clone(map_.handle.shared),
				init = support.erased_make(
					Init {
						plan = plan,
						scale_factor = scale_factor,
						factory = map_renderer_factory(map_),
						tile_cache_enabled = map_.handle.shared.tile_cache_enabled,
						allocator = allocator,
					},
					init_destroy,
					allocator,
				),
				ring = mln_engine.ring_state_make(ring.depth, allocator),
				frame_wake = options.frame_wake,
				redraw_wake = options.redraw_wake,
				driver_work_wake = options.driver_work_wake,
				allocator = allocator,
			},
			lease = lease,
			kind = kind,
			driver_armed = support.arc_create(Session_Shared_Driver_Armed{driver_armed = true}, allocator),
			awaited_command = support.arc_create(
				Session_Shared_Awaited_Command{awaited_command = max(u64)},
				allocator,
			),
		},
		session_shared_destroy,
		allocator,
	)
	options = {}
	defer support.arc_release(shared)
	defer reply_destroy(&reply)
	// Keep runtime service behind the claim callback, which can abandon the
	// unbuilt target without taking the driver's gate.
	claim := driver == .Core_Worker
	if claim {
		sync.mutex_lock(&shared.claim_gate)
	}
	defer if claim {
		sync.mutex_unlock(&shared.claim_gate)
	}
	claim_order := map_shared_claim_and_bind_session(
		map_.handle.shared,
		support.arc_clone(shared),
		size,
		&reply,
	) or_return
	if on_claim != nil {
		on_claim(u64(id), claim_order, data)
	}

	// The caller's first wake publishes work only after the host knows the
	// attachment. Core drivers start when the runtime binds the session.
	if driver == .Caller_Thread {
		sync.mutex_lock(&shared.state_mutex)
		state := &shared.state
		if state.lifecycle == .Detached || state.lifecycle == .Abandoned {
			wake := state.driver_work_wake
			state.driver_work_wake = nil
			sync.mutex_unlock(&shared.state_mutex)
			support.arc_release(wake)
		} else if state.driver_work_wake != nil {
			registered := support.arc_downgrade(state.driver_work_wake)
			session_shared_set_driver_waker(shared, support.closure_create(registered, proc(env: rawptr) {
						registered := (^Registered_Wake)(env)
						if wake := support.weak_upgrade(registered^); wake != nil {
							run_wake(wake)
						}
					}, support.weak_release, allocator))
			sync.mutex_unlock(&shared.state_mutex)
			session_queue_wake(&shared.queue)
		} else {
			sync.mutex_unlock(&shared.state_mutex)
		}
	}
	return nil
}

// The driver-work wake as the session's queue holds it: only the session keeps
// it alive.
@(private = "file")
Registered_Wake :: support.Weak(support.Arc_Closure(proc(env: rawptr)))

// Gives the session that claims `map_` the map's scale factor and the attach's
// `reply`, which it takes over and leaves zero. Returns its target's extent. The
// caller holds the locks that publish the claim.
@(private)
session_shared_commit_attach :: proc(
	self: ^Session_Shared,
	map_: ^Map_Shared,
	size: mln_style.Size,
	reply: ^Reply(struct {}),
) -> (
	extent: mln_engine.Logical_Extent,
	err: mln_style.Error,
) {
	// An unattached resize may have posted while we made the session. Read its
	// scale under the same locks that publish this claim.
	scale_factor := transmute(f64)sync.atomic_load_explicit(&map_.scale_factor, .Seq_Cst)
	_ = mln_engine.physical_size(size, scale_factor) or_return
	if sync.guard(&self.state_mutex) {
		state := &self.state
		state.scale_factor = scale_factor
		state.sent_scale_factor = scale_factor
		if init, ok := support.erased_get(state.init, Init); ok {
			init.scale_factor = scale_factor
		}
		state.attach = reply_into_resolver(reply^, nil, self.arc.allocator)
		reply^ = {}
	}
	return {size = size, scale_factor = scale_factor}, nil
}

// The ID of the process's next session.
@(private = "file")
next_session_id: u64 = 1 // atomic
