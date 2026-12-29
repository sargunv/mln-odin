package mln_ffi_runtime

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// Render target attachment, frame demands, queries, and teardown methods on
// `Map`.
//
// Each takes ownership of its `reply`, and of every other argument that owns
// memory, on every path, but copies a string. An error lives in temp memory,
// and then `reply` was destroyed without running. A result's memory is from the
// runtime's allocator, `context.allocator` in a `reply`'s callback.

// Where an attached render target is in its life.
Render_Session_State :: enum {
	// The target is starting: it builds its renderer and binds to its map.
	Attaching,
	Attached,
	// A detach or release is on its way.
	Detaching,
	// The target let go of its map and its graphics objects.
	Detached,
	// The target couldn't build its renderer, or failed while it rendered, as
	// when its device was lost. Its snapshot says why.
	Failed,
	Abandoned,
}

// The state of a map's attached render target at one moment.
//
// It owns nothing: `failure` lives in temp memory, as errors do, so a keeper
// clones it.
Render_Session_Snapshot :: struct {
	state:            Render_Session_State,
	// The target's logical size, and the map's pixel ratio.
	extent:           mln_engine.Logical_Extent,
	// Grows each time the target changes size or is replaced.
	generation:       u64,
	// Counts the frames that the target rendered.
	frame_generation: u64,
	// Why the target failed; nil: it didn't. In temp memory.
	failure:          mln_style.Error,
	// Whether the target is attached and has a surface/ring/offscreen target
	// to render into. False from `map_release_target` until `map_set_surface`,
	// `map_set_ring`, or `map_set_exported` restores one.
	has_target:       bool,
	// How many of a borrowed/exported ring's frames the host holds.
	acquired_frames:  u32,
}

// What a map's attached render target can do.
//
// It has padding, which `==` compares too: compare two field by field.
Render_Session_Capabilities :: struct {
	driver:              Driver,
	// How many textures the target's texture ring has.
	texture_ring_depth:  u32,
	// Whether the host can take the frames it renders.
	frame_acquisition:   bool,
	// Whether `map_read_texture` can read its pixels.
	readback:            bool,
	// Whether it shows frames on a surface.
	presentation:        bool,
	// The kind of sync that a borrowed/exported ring's frames carry.
	producer_sync_kind:  Maybe(mln_gfx.Sync_Kind),
	// The kinds of sync that `acquired_frame_release` takes.
	consumer_sync_kinds: mln_gfx.Sync_Kinds,
	// How an exported ring shares its images, for an exported ring.
	export_kind:         Maybe(mln_gfx.Export_Kind),
}

// The current or most recent target: a new strong reference.
@(private = "file", require_results)
map_require_target :: proc(self: ^Map) -> (shared: ^Session_Shared, err: mln_style.Error) {
	if map_is_released(self) {
		return nil, map_shared_released()
	}
	target := map_shared_target(self.handle.shared)
	if target == nil {
		return nil, mln_style.error_invalid_state("the map has no attached render target")
	}
	return target, nil
}

// The attachment ID of the map's current or most recent target; `ok` is false
// if no target has been attached.
@(require_results)
map_target_id :: proc(self: ^Map) -> (id: u64, ok: bool) {
	target := map_shared_target(self.handle.shared)
	if target == nil {
		return
	}
	defer support.arc_release(target)
	return u64(target.id), true
}

// The call of a `map_target_operation`'s task: the task sets `value` or `err`.
// `value`, whose memory is from the session's allocator, is then the caller's,
// and `err` lives in temp memory.
@(private)
Map_Target_Operation_Call :: struct($T: typeid) {
	worker: ^Worker,
	turn:   ^Outbox,
	value:  T,
	err:    mln_style.Error,
}

// Sends `task` to the target's worker, after the work sent before, resizes
// included, and delivers its result to `reply`.
//
// Takes ownership of `reply` and `task` on every path. `destroy_t` destroys a
// result that nobody takes (nil when `T` owns nothing).
@(private)
map_target_operation :: proc(
	self: ^Map,
	reply: Reply($T),
	task: support.Task(^Map_Target_Operation_Call(T)),
	destroy_t: proc(value: ^T),
) -> (
	err: mln_style.Error,
) {
	shared, begin_err := map_begin_target_operation(self)
	if begin_err != nil {
		task := task
		begin_err = reply_refuse(reply, begin_err)
		support.task_discard(&task)
		return begin_err
	}
	prepared := support.task_make(
		task,
		proc(task: ^support.Task(^Map_Target_Operation_Call(T)), call: ^Prepared_Operation_Call(T)) {
			operation := Map_Target_Operation_Call(T) {
				worker = call.worker,
				turn   = call.turn,
			}
			support.task_run(task, &operation)
			call.value, call.err = operation.value, operation.err
		},
		proc(task: ^support.Task(^Map_Target_Operation_Call(T))) {support.task_discard(task)},
		shared.arc.allocator,
	)
	map_end_target_operation(shared, reply, prepared, destroy_t)
	return nil
}

// The call of the task that a `map_end_target_operation` sends, as
// `Map_Target_Operation_Call` with the demands that came before the operation.
@(private = "file")
Prepared_Operation_Call :: struct($T: typeid) {
	worker:  ^Worker,
	// The last demand serial that precedes the operation.
	demands: u64,
	turn:    ^Outbox,
	value:   T,
	err:     mln_style.Error,
}

// What the worker's task of a `map_end_target_operation` captures: the `task`
// that it was given, and the completion `work`.
@(private = "file")
Prepared_Operation :: struct($T: typeid) {
	resizes: u64,
	work:    Work_Id,
	task:    support.Task(^Prepared_Operation_Call(T)), // Owned.
}

// Runs the operation once the work sent before it ran.
@(private = "file")
prepared_operation_run :: proc(self: ^Prepared_Operation($T), run: Worker_Run_Task) {
	worker, turn := run.worker, run.outbox
	operation := self^
	self.task = {}
	after := support.task_make(operation, proc(self: ^Prepared_Operation(T), run: Worker_After_Earlier_Work_Task) {
			prepared_operation_after_earlier_work(self, run)
		}, proc(self: ^Prepared_Operation(T)) {support.task_discard(&self.task)}, worker.shared.arc.allocator)
	worker_after_earlier_work(worker, operation.resizes, after, turn)
}

@(private = "file")
prepared_operation_after_earlier_work :: proc(self: ^Prepared_Operation($T), run: Worker_After_Earlier_Work_Task) {
	worker, demands, turn := run.worker, run.last_demand, run.outbox
	resolver, waits := worker_take_work(worker, T, self.work)
	if !waits {
		return
	}
	call := Prepared_Operation_Call(T) {
		worker  = worker,
		demands = demands,
		turn    = turn,
	}
	support.task_run(&self.task, &call)
	outbox_resolve(turn, resolver, call.value, call.err)
}

// Checks that the map has a target that takes work, and leaves its state locked
// for `map_end_target_operation`, which takes `shared`, a strong reference, or
// `map_cancel_target_operation`. With an `err`, nothing is locked.
@(private = "file")
map_begin_target_operation :: proc(self: ^Map) -> (shared: ^Session_Shared, err: mln_style.Error) {
	shared = map_require_target(self) or_return
	sync.mutex_lock(&shared.state_mutex)
	if err = check_usable(&shared.state); err != nil {
		map_cancel_target_operation(shared)
		return nil, err
	}
	return shared, nil
}

@(private = "file")
map_cancel_target_operation :: proc(shared: ^Session_Shared) {
	sync.mutex_unlock(&shared.state_mutex)
	support.arc_release(shared)
}

// Sends `task` to the worker, as `map_target_operation` does, and unlocks the
// target. Takes ownership of `shared`, `reply` and `task`.
@(private = "file")
map_end_target_operation :: proc(
	shared: ^Session_Shared,
	reply: Reply($T),
	task: support.Task(^Prepared_Operation_Call(T)),
	destroy_t: proc(value: ^T),
) {
	state := &shared.state
	allocator := shared.arc.allocator
	operation := Prepared_Operation(T) {
		resizes = state.resizes_sent,
		work    = session_state_register(state, reply_into_resolver(reply, destroy_t, allocator)),
		task    = task,
	}
	post := session_queue_post_deferred(
		&shared.queue,
		support.task_make(
			operation,
			proc(self: ^Prepared_Operation(T), run: Worker_Run_Task) {prepared_operation_run(self, run)},
			proc(self: ^Prepared_Operation(T)) {support.task_discard(&self.task)},
			allocator,
		),
	)
	sync.mutex_unlock(&shared.state_mutex)
	mln_engine.post_effect_finish(post)
	support.arc_release(shared)
}

// Hands out the work of a `Driver.Caller_Thread` target, for the calling thread
// to run. Free it with `driver_work_destroy`.
map_take_driver_work :: proc(self: ^Map) -> (work: Driver_Work, err: mln_style.Error) {
	shared := map_require_target(self) or_return
	taken := false
	defer if !taken {
		support.arc_release(shared)
	}
	if shared.driver != .Caller_Thread {
		return {}, mln_style.error_unsupported("the render session runs on a core worker")
	}
	if sync.guard(&shared.state_mutex) {
		if shared.state.lifecycle == .Detached || shared.state.lifecycle == .Abandoned {
			return {}, mln_style.error_invalid_state("the render session ended")
		}
		_, set := sync.atomic_compare_exchange_strong_explicit(
			&shared.thread,
			0,
			platform.thread_current_id(),
			.Acq_Rel,
			.Acquire,
		)
		if !set {
			return {}, mln_style.error_invalid_state("the render session's driver work was taken already")
		}
	}
	taken = true
	return {shared = shared}, nil
}

// Check the session before retaining host objects for a replacement. The
// submission checks again under the lock that orders target changes.
map_check_target_replacement :: proc(self: ^Map, size: Maybe(mln_style.Size)) -> (err: mln_style.Error) {
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	sync.guard(&shared.state_mutex)
	check_usable(&shared.state) or_return
	if logical, ok := size.?; ok {
		_ = mln_engine.physical_size(logical, shared.state.sent_scale_factor) or_return
	}
	return nil
}

// What the map's attached render target can do.
map_render_capabilities :: proc(self: ^Map) -> (capabilities: Render_Session_Capabilities, err: mln_style.Error) {
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	sync.guard(&shared.state_mutex)
	if shared.state.released {
		return {}, session_shared_released()
	}
	_, readback := shared.kind.(mln_engine.Target_Kind_Offscreen)
	_, presentation := shared.kind.(mln_engine.Target_Kind_Surface)
	capabilities = {
		driver             = shared.driver,
		texture_ring_depth = 1,
		readback           = readback,
		presentation       = presentation,
	}
	if ring, ok := mln_engine.target_kind_ring(shared.kind); ok {
		capabilities.texture_ring_depth = u32(ring.depth)
		capabilities.frame_acquisition = true
		capabilities.producer_sync_kind = ring.producer
		capabilities.consumer_sync_kinds = ring.consumer
		capabilities.export_kind = ring.export_kind
	}
	return capabilities, nil
}

// The state of the map's current or most recent render target, or none (`ok`
// false) if no target has been attached yet.
map_render_snapshot :: proc(self: ^Map) -> (snapshot: Render_Session_Snapshot, ok: bool, err: mln_style.Error) {
	if map_is_released(self) {
		return {}, false, map_shared_released()
	}
	shared := map_shared_target(self.handle.shared)
	if shared == nil {
		return {}, false, nil
	}
	defer support.arc_release(shared)
	sync.guard(&shared.state_mutex)
	state := &shared.state
	if state.released {
		return {}, false, session_shared_released()
	}
	return {
			state = state.lifecycle,
			extent = {size = state.size, scale_factor = state.scale_factor},
			generation = state.generation,
			frame_generation = state.frame_generation,
			failure = mln_style.error_clone(state.failure, context.temp_allocator),
			has_target = state.lifecycle == .Attached && state.has_target,
			acquired_frames = state.acquired_frames,
		},
		true,
		nil
}

// Takes the newest frame that a borrowed or exported ring rendered, if one
// waits (`ok`). The caller owns it: give it back with
// `acquired_frame_release`, `acquired_frame_discard` or
// `acquired_frame_destroy`.
map_acquire_frame :: proc(self: ^Map) -> (frame: Acquired_Frame, ok: bool, err: mln_style.Error) {
	shared := map_require_target(self) or_return
	acquired := false
	defer if !acquired {
		support.arc_release(shared)
	}
	taken: mln_engine.Acquired_Frame
	if sync.guard(&shared.state_mutex) {
		state := &shared.state
		check_usable(state) or_return
		if state.pending_retargets != 0 {
			return {}, false, nil
		}
		taken, acquired = mln_engine.ring_state_acquire(&state.ring, u64(shared.id), shared.kind) or_return
		if !acquired {
			return {}, false, nil
		}
		state.acquired_frames += 1
	}
	return {shared = shared, frame = taken}, true, nil
}

// What `map_set_ring` replies with: the command, and what ends the session's
// use of the textures that it let go of.
Map_Set_Ring_Reply :: struct {
	applied:      Applied,
	release_sync: mln_gfx.Gpu_Sync,
}

// Gives a borrowed ring new textures of `size` logical pixels. Takes ownership
// of `ring`.
map_set_ring :: proc(
	self: ^Map,
	size: mln_style.Size,
	ring: mln_engine.Borrowed_Ring,
	reply: Reply(Map_Set_Ring_Reply),
) -> (
	err: mln_style.Error,
) {
	ring := ring
	shared, target_err := map_require_target(self)
	if target_err != nil {
		target_err = reply_refuse(reply, target_err)
		mln_engine.borrowed_ring_destroy(&ring)
		return target_err
	}
	defer support.arc_release(shared)
	return resize_target_then(
		shared,
		size,
		nil,
		mln_engine.target_change_borrowed(&ring),
		reply,
		support.task_make(
			ring,
			proc(ring: ^mln_engine.Borrowed_Ring, call: ^Resize_Target_Then_Call(Map_Set_Ring_Reply)) {
				sync_, err := worker_set_ring(call.worker, call.size, call.scale_factor, ring, call.turn)
				if err != nil {
					call.err = err
					return
				}
				call.value = {
					applied      = call.applied,
					release_sync = sync_,
				}
			},
			mln_engine.borrowed_ring_destroy,
			shared.arc.allocator,
		),
		nil,
	)
}

// Asks the map's attached render target to draw a frame.
map_demand_frame :: proc(self: ^Map, demand: mln_engine.Frame_Demand) -> (err: mln_style.Error) {
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	posts: Demand_Posts
	if sync.guard(&shared.state_mutex) {
		state := &shared.state
		posts = session_shared_demand_locked(shared, state, demand.mode, demand.token) or_return
		if pacing, ok := &state.pacing.?; ok {
			mln_engine.pacing_controller_clear(&pacing.controller)
		}
	}
	demand_posts_finish(posts)
	return nil
}

// Paces the map's attached render target with `pacer`, or stops pacing with
// nil. Takes ownership of the reference on every path.
map_set_frame_pacer :: proc(self: ^Map, pacer: ^mln_engine.Frame_Pacer) -> (err: mln_style.Error) {
	pacer := pacer
	defer support.arc_release(pacer)
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	replaced: Maybe(Pacing)
	request: Wake
	if sync.guard(&shared.state_mutex) {
		state := &shared.state
		check_usable(state) or_return
		if state.redraw_wake != nil {
			return mln_style.error_invalid_state("a render session with a redraw wake takes no frame pacer")
		}
		pacing, paced := &state.pacing.?
		if (pacing.pacer if paced else nil) == pacer {
			return nil
		}
		replaced = state.pacing
		state.pacing = nil
		if pacer != nil {
			made := pacing_make(pacer, support.arc_downgrade(shared))
			pacer = nil
			if !state.redraw_armed {
				request = pacing_request(&made, shared.arc.allocator)
			}
			state.pacing = made
		}
	}
	// Off the lock, which a refresh on the replaced pacer's thread takes.
	if held, ok := &replaced.?; ok {
		pacing_destroy(held)
	}
	if request != nil {
		run_wake(request)
	}
	return nil
}

// Takes waiting frame results, oldest first. The caller owns the list and its
// results (`mln_engine.frame_result_destroy`), which are from the runtime's
// allocator.
map_drain_frame_results :: proc(self: ^Map) -> (results: [dynamic]mln_engine.Frame_Result, err: mln_style.Error) {
	if map_is_released(self) {
		return nil, map_shared_released()
	}
	shared := map_shared_target(self.handle.shared)
	if shared == nil {
		return make([dynamic]mln_engine.Frame_Result, self.handle.shared.arc.allocator), nil
	}
	defer support.arc_release(shared)
	sync.guard(&shared.state_mutex)
	state := &shared.state
	if state.released {
		return nil, session_shared_released()
	}
	state.frame_woken = false
	results = state.results
	state.results = make([dynamic]mln_engine.Frame_Result, state.allocator)
	return results, nil
}

// Resizes the target that `shared` drives, for a resize of its map. Takes
// ownership of `reply`, and borrows `shared`.
@(private)
map_resize_target :: proc(
	shared: ^Session_Shared,
	extent: mln_engine.Logical_Extent,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return resize_target_then(
		shared,
		extent.size,
		extent.scale_factor,
		mln_engine.Target_Change_Resize{},
		reply,
		support.task_from_proc(proc(call: ^Resize_Target_Then_Call(Applied)) {
				call.err = worker_resize(call.worker, call.size, call.scale_factor, call.turn)
				call.value = call.applied
			}),
		nil,
	)
}

// Releases the attached surface or ring target while keeping the renderer and
// its loaded tiles alive.
map_release_target :: proc(self: ^Map, reply: Reply(Maybe(mln_gfx.Gpu_Sync))) -> (err: mln_style.Error) {
	shared, begin_err := map_begin_target_operation(self)
	if begin_err != nil {
		return reply_refuse(reply, begin_err)
	}
	state := &shared.state
	if err = mln_engine.target_kind_check(shared.kind, mln_engine.Target_Change_Release{}, state.acquired_frames != 0);
	   err != nil {
		map_cancel_target_operation(shared)
		return reply_refuse(reply, err)
	}
	if pacing, ok := &state.pacing.?; ok {
		mln_engine.pacing_controller_clear(&pacing.controller)
	}
	task := support.task_make(
		retarget_guard_of_ring(shared, state),
		proc(guard: ^Retarget_Guard, call: ^Prepared_Operation_Call(Maybe(mln_gfx.Gpu_Sync))) {
			sync_, ok, err := worker_release_target(call.worker, call.demands, call.turn)
			if err != nil {
				call.err = err
				return
			}
			retarget_guard_finish(guard^)
			guard^ = {}
			if ok {
				call.value = sync_
			}
		},
		retarget_guard_destroy,
		shared.arc.allocator,
	)
	map_end_target_operation(shared, reply, task, nil)
	return nil
}

// Gives an exported-ring target new images of `size` logical pixels. `ring` is
// borrowed.
map_set_exported :: proc(
	self: ^Map,
	size: mln_style.Size,
	ring: ^mln_gfx.Exported_Ring,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	shared, target_err := map_require_target(self)
	if target_err != nil {
		return reply_refuse(reply, target_err)
	}
	defer support.arc_release(shared)
	return resize_target_then(
		shared,
		size,
		nil,
		mln_engine.Target_Change_Exported(ring),
		reply,
		support.task_from_proc(proc(call: ^Resize_Target_Then_Call(Applied)) {
				call.err = worker_restore_exported(call.worker, call.size, call.scale_factor, call.turn)
				call.value = call.applied
			}),
		nil,
	)
}

// Gives a surface target a new surface of `size` logical pixels. Takes
// ownership of `surface`.
map_set_surface :: proc(
	self: ^Map,
	size: mln_style.Size,
	surface: mln_engine.Device_Surface,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	surface := surface
	shared, target_err := map_require_target(self)
	if target_err != nil {
		target_err = reply_refuse(reply, target_err)
		mln_engine.device_surface_destroy(&surface)
		return target_err
	}
	defer support.arc_release(shared)
	change := mln_engine.target_change_surface(&surface)
	return resize_target_then(
		shared,
		size,
		nil,
		change,
		reply,
		support.task_make(surface, proc(sent: ^mln_engine.Device_Surface, call: ^Resize_Target_Then_Call(Applied)) {
				received := sent^
				sent^ = {}
				call.err = worker_set_surface(call.worker, call.size, call.scale_factor, received, call.turn)
				call.value = call.applied
			}, mln_engine.device_surface_destroy, shared.arc.allocator),
		nil,
	)
}

// Ends pending frame demands and completes once earlier target work has run.
map_render_barrier :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	shared, begin_err := map_begin_target_operation(self)
	if begin_err != nil {
		return reply_refuse(reply, begin_err)
	}
	task := support.task_from_proc(proc(call: ^Prepared_Operation_Call(struct {})) {
		worker_barrier(call.worker, call.demands, call.turn)
	})
	map_end_target_operation(shared, reply, task, nil)
	return nil
}

// Frees memory that the attached renderer can rebuild, such as caches.
map_reduce_memory_use :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	return map_target_operation(self, reply, support.task_from_proc(proc(call: ^Map_Target_Operation_Call(struct {})) {
			call.err = worker_reduce_memory_use(call.worker)
		}), nil)
}

// Clears what the attached renderer holds, such as loaded tiles.
map_clear_data :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	return map_target_operation(self, reply, support.task_from_proc(proc(call: ^Map_Target_Operation_Call(struct {})) {
			call.err = worker_clear_data(call.worker, call.turn)
		}), nil)
}

// Reads back the pixels of the last frame rendered on an offscreen target. The
// callback frees the image with `mln_style.bitmap_image_destroy`.
map_read_texture :: proc(self: ^Map, reply: Reply(mln_style.Premultiplied_Image)) -> (err: mln_style.Error) {
	reply := reply
	defer reply_destroy(&reply)
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	if sync.guard(&shared.state_mutex) {
		check_usable(&shared.state) or_return
	}
	mln_engine.target_kind_check_readback(shared.kind) or_return
	accepted := reply
	reply = {}
	return map_target_operation(
		self,
		accepted,
		support.task_from_proc(proc(call: ^Map_Target_Operation_Call(mln_style.Premultiplied_Image)) {
				call.value, call.err = worker_read_texture(call.worker)
			}),
		proc(image: ^mln_style.Premultiplied_Image) {mln_style.bitmap_image_destroy(image)},
	)
}

// What a `map_query_rendered_features` captures.
@(private = "file")
Rendered_Features_Query :: struct {
	geometry: mln_engine.Rendered_Query_Geometry, // Owned.
	options:  mln_engine.Rendered_Query_Options, // Owned.
}

@(private = "file")
rendered_features_query_destroy :: proc(self: ^Rendered_Features_Query) {
	mln_engine.rendered_query_geometry_destroy(&self.geometry)
	mln_engine.rendered_query_options_destroy(&self.options)
}

// Destroys the features of a query that nobody takes, and their list.
@(private = "file")
tile_features_destroy :: proc(features: ^[dynamic]mln_engine.Tile_Feature) {
	support.destroy_list(features, mln_engine.tile_feature_destroy)
}

// Queries rendered features drawn in `geometry` on the attached target. Takes
// ownership of `geometry` and `options`. The callback frees each feature with
// `mln_engine.tile_feature_destroy`, then the list.
map_query_rendered_features :: proc(
	self: ^Map,
	geometry: mln_engine.Rendered_Query_Geometry,
	options: mln_engine.Rendered_Query_Options,
	reply: Reply([dynamic]mln_engine.Tile_Feature),
) -> (
	err: mln_style.Error,
) {
	query := Rendered_Features_Query{geometry, options}
	if _, points_err := mln_engine.rendered_query_geometry_points(&query.geometry, context.temp_allocator);
	   points_err != nil {
		points_err = reply_refuse(reply, points_err)
		rendered_features_query_destroy(&query)
		return points_err
	}
	return map_target_operation(
		self,
		reply,
		support.task_make(
			query,
			proc(query: ^Rendered_Features_Query, call: ^Map_Target_Operation_Call([dynamic]mln_engine.Tile_Feature)) {
				call.value, call.err = worker_query_rendered_features(call.worker, &query.geometry, &query.options)
			},
			rendered_features_query_destroy,
			self.handle.shared.arc.allocator,
		),
		tile_features_destroy,
	)
}

// What a `map_query_source_features` captures.
@(private = "file")
Source_Features_Query :: struct {
	source_id: string, // Owned.
	options:   mln_engine.Source_Query_Options, // Owned.
	allocator: runtime.Allocator, // `source_id`'s.
}

@(private = "file")
source_features_query_destroy :: proc(self: ^Source_Features_Query) {
	delete(self.source_id, self.allocator)
	mln_engine.source_query_options_destroy(&self.options)
	self^ = {}
}

// Queries loaded source features on the attached target. Takes ownership of
// `options`. The callback frees each feature with
// `mln_engine.tile_feature_destroy`, then the list.
map_query_source_features :: proc(
	self: ^Map,
	source_id: string,
	options: mln_engine.Source_Query_Options,
	reply: Reply([dynamic]mln_engine.Tile_Feature),
) -> (
	err: mln_style.Error,
) {
	allocator := self.handle.shared.arc.allocator
	query := Source_Features_Query {
		options   = options,
		allocator = allocator,
	}
	query.source_id, err = source_id_of(source_id, allocator)
	if err != nil {
		err = reply_refuse(reply, err)
		source_features_query_destroy(&query)
		return err
	}
	return map_target_operation(
		self,
		reply,
		support.task_make(
			query,
			proc(query: ^Source_Features_Query, call: ^Map_Target_Operation_Call([dynamic]mln_engine.Tile_Feature)) {
				call.value, call.err = worker_query_source_features(call.worker, query.source_id, &query.options)
			},
			source_features_query_destroy,
			allocator,
		),
		tile_features_destroy,
	)
}

// The call of a `map_query_cluster`'s query: the query sets `value`, whose
// memory is from `context.allocator`, the session's, or `err`, in temp memory.
// The rest is borrowed for the call.
@(private = "file")
Map_Query_Cluster_Call :: struct($T: typeid) {
	sources:    ^mln_style.Source_List, // nil: none.
	source_id:  string,
	cluster_id: u32,
	value:      T,
	err:        mln_style.Error,
}

// What a `map_query_cluster` captures.
@(private = "file")
Cluster_Query :: struct($T: typeid) {
	source_id:  string, // Owned.
	cluster_id: u32,
	query:      support.Task(^Map_Query_Cluster_Call(T)), // Owned.
	allocator:  runtime.Allocator, // `source_id`'s.
}

@(private = "file")
cluster_query_destroy :: proc(self: ^Cluster_Query($T)) {
	support.task_discard(&self.query)
	delete(self.source_id, self.allocator)
	self^ = {}
}

@(private = "file")
cluster_query_run :: proc(self: ^Cluster_Query($T), call: ^Map_Target_Operation_Call(T)) {
	sources, err := worker_rendered_sources(call.worker)
	if err != nil {
		call.err = err
		return
	}
	cluster := Map_Query_Cluster_Call(T) {
		sources    = sources,
		source_id  = self.source_id,
		cluster_id = self.cluster_id,
	}
	support.task_run(&self.query, &cluster)
	call.value, call.err = cluster.value, cluster.err
}

// Takes ownership of `reply` and `query` on every path. `destroy_t` destroys a
// result that nobody takes (nil when `T` owns nothing).
@(private = "file")
map_query_cluster :: proc(
	self: ^Map,
	source_id: string,
	cluster_id: u32,
	reply: Reply($T),
	query: support.Task(^Map_Query_Cluster_Call(T)),
	destroy_t: proc(value: ^T),
) -> (
	err: mln_style.Error,
) {
	allocator := self.handle.shared.arc.allocator
	captures := Cluster_Query(T) {
		cluster_id = cluster_id,
		query      = query,
		allocator  = allocator,
	}
	captures.source_id, err = source_id_of(source_id, allocator)
	if err != nil {
		cluster_query_destroy(&captures)
		return reply_refuse(reply, err)
	}
	return map_target_operation(
		self,
		reply,
		support.task_make(
			captures,
			proc(self: ^Cluster_Query(T), call: ^Map_Target_Operation_Call(T)) {cluster_query_run(self, call)},
			proc(self: ^Cluster_Query(T)) {cluster_query_destroy(self)},
			allocator,
		),
		destroy_t,
	)
}

// Queries the immediate children of a cluster in a clustered GeoJSON source on
// the attached target.
map_cluster_children :: proc(
	self: ^Map,
	source_id: string,
	cluster_id: u32,
	reply: Reply(mln_builtins.Features),
) -> (
	err: mln_style.Error,
) {
	return map_query_cluster(
		self,
		source_id,
		cluster_id,
		reply,
		support.task_from_proc(proc(call: ^Map_Query_Cluster_Call(mln_builtins.Features)) {
				call.value, call.err = mln_builtins.cluster_children(call.sources, call.source_id, call.cluster_id)
			}),
		mln_builtins.features_destroy,
	)
}

// Queries the leaf points of a cluster in a clustered GeoJSON source on the
// attached target.
map_cluster_leaves :: proc(
	self: ^Map,
	source_id: string,
	cluster_id: u32,
	page: mln_builtins.Page,
	reply: Reply(mln_builtins.Features),
) -> (
	err: mln_style.Error,
) {
	return map_query_cluster(
		self,
		source_id,
		cluster_id,
		reply,
		support.task_make(page, proc(page: ^mln_builtins.Page, call: ^Map_Query_Cluster_Call(mln_builtins.Features)) {
				call.value, call.err = mln_builtins.cluster_leaves(
					call.sources,
					call.source_id,
					call.cluster_id,
					page^,
				)
			}, allocator = self.handle.shared.arc.allocator),
		mln_builtins.features_destroy,
	)
}

// Queries the zoom level at which a cluster expands on the attached target.
map_cluster_expansion_zoom :: proc(
	self: ^Map,
	source_id: string,
	cluster_id: u32,
	reply: Reply(u8),
) -> (
	err: mln_style.Error,
) {
	return map_query_cluster(
		self,
		source_id,
		cluster_id,
		reply,
		support.task_from_proc(proc(call: ^Map_Query_Cluster_Call(u8)) {
				call.value, call.err = mln_builtins.cluster_expansion_zoom(
					call.sources,
					call.source_id,
					call.cluster_id,
				)
			}),
		nil,
	)
}

// Fails unless the session of `state`, which is locked, can detach. The error
// lives in temp memory.
@(private = "file")
check_detachable :: proc(state: ^Session_State) -> (err: mln_style.Error) {
	if state.lifecycle != .Failed {
		check_usable(state) or_return
	} else if state.released {
		return session_shared_released()
	}
	if state.acquired_frames != 0 {
		return mln_style.error_invalid_state("release every acquired frame before the session detaches")
	}
	return nil
}

// Detaches the attached render target and frees its graphics objects.
map_detach_target :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	reply := reply
	defer reply_destroy(&reply)
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	sync.mutex_lock(&shared.state_mutex)
	state := &shared.state
	if err = check_detachable(state); err != nil {
		sync.mutex_unlock(&shared.state_mutex)
		return err
	}
	append(&state.detach_waiters, reply_into_resolver(reply, nil, shared.arc.allocator))
	reply = {}
	session_shared_start_detach(shared)
	return nil
}

// Abandons the attached render target at once without running pending graphics
// work, returning how many graphics objects are kept until process exit.
map_abandon_target :: proc(self: ^Map) -> (kept: u32, err: mln_style.Error) {
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	return session_shared_abandon(shared, .Host, false)
}

// Abandons the attached render target without making further graphics calls,
// keeping its graphics objects until process exit.
map_abandon_target_keeping_graphics :: proc(self: ^Map) -> (kept: u32, err: mln_style.Error) {
	shared := map_require_target(self) or_return
	defer support.arc_release(shared)
	return session_shared_abandon(shared, .Host, true)
}

// Counts a host's frame demand until the target evaluates or ends it, or
// discards it unrun.
@(private)
Demand_Guard :: distinct ^Session_Shared // Strong.

// Uncounts the demand, under the session's `state_mutex`.
@(private)
demand_guard_destroy :: proc(self: ^Demand_Guard) {
	if self^ == nil {
		return
	}
	shared := (^Session_Shared)(self^)
	self^ = nil
	if sync.guard(&shared.state_mutex) {
		shared.state.pending_demands = max(shared.state.pending_demands - 1, 0)
	}
	support.arc_release(shared)
}

// Counts a pending ring resize, replacement or release until it runs or is
// cancelled.
//
// Private to the file but for its test, `port__render__session__..` of
// render_session_test.odin.
@(private)
Retarget_Guard :: struct {
	shared:   ^Session_Shared, // Strong.
	finished: bool,
}

// Counts a change of `shared`'s ring in `state`, its locked state. Takes its
// own reference to `shared`. End it with `retarget_guard_finish`, or cancel it
// with `retarget_guard_destroy`.
@(private, require_results)
retarget_guard_make :: proc(shared: ^Session_Shared, state: ^Session_State) -> Retarget_Guard {
	state.pending_retargets += 1
	return {shared = support.arc_clone(shared)}
}

// A guard for a target with a ring, and the zero value, which counts nothing,
// for another.
@(private = "file", require_results)
retarget_guard_of_ring :: proc(shared: ^Session_Shared, state: ^Session_State) -> Retarget_Guard {
	if _, has_ring := mln_engine.target_kind_ring(shared.kind); !has_ring {
		return {}
	}
	return retarget_guard_make(shared, state)
}

// The change ran. Takes ownership of `self`.
@(private)
retarget_guard_finish :: proc(self: Retarget_Guard) {
	guard := self
	guard.finished = true
	retarget_guard_destroy(&guard)
}

// Uncounts the change, under the session's `state_mutex`, and has the worker
// resume the demands that waited for one that was cancelled or failed.
@(private)
retarget_guard_destroy :: proc(self: ^Retarget_Guard) {
	if self.shared == nil {
		return
	}
	guard := self^
	self^ = {}
	resume := false
	if sync.guard(&guard.shared.state_mutex) {
		state := &guard.shared.state
		state.pending_retargets = intrinsics.saturating_sub(state.pending_retargets, 1)
		resume = !guard.finished && state.pending_retargets == 0 && state.lifecycle == .Attached
	}
	// Resume demands after a cancelled change or failed release without running
	// subsequent work inside the release.
	if resume {
		session_queue_post(
			&guard.shared.queue,
			support.task_from_proc(proc(run: Worker_Run_Task) {worker_pump(run.worker, run.outbox)}),
		)
	}
	support.arc_release(guard.shared)
}

// The call of a `resize_target_then`'s change: the change sets `value` or
// `err`, as `Map_Target_Operation_Call`'s task does.
@(private = "file")
Resize_Target_Then_Call :: struct($T: typeid) {
	worker:       ^Worker,
	size:         mln_style.Size,
	scale_factor: f64,
	applied:      Applied,
	turn:         ^Outbox,
	value:        T,
	err:          mln_style.Error,
}

// What the session runs with the outcome of a resize: the task that a
// `resize_target_then` sends with it captures it.
@(private = "file")
Resized_Target :: struct($T: typeid) {
	work:         Work_Id,
	change:       support.Task(^Resize_Target_Then_Call(T)), // Owned.
	size:         mln_style.Size,
	scale_factor: f64,
	guard:        Retarget_Guard, // Owned; zero: none.
	landing:      Resize_Landing, // Owned.
}

@(private = "file")
resized_target_destroy :: proc(self: ^Resized_Target($T)) {
	support.task_discard(&self.change)
	retarget_guard_destroy(&self.guard)
	resize_landing_destroy(&self.landing)
}

@(private = "file")
resized_target_run :: proc(self: ^Resized_Target($T), reply: Session_Reply_Task(Applied)) {
	worker, turn := reply.worker, reply.outbox
	if resolver, waits := worker_take_work(worker, T, self.work); waits {
		call := Resize_Target_Then_Call(T) {
			worker       = worker,
			size         = self.size,
			scale_factor = self.scale_factor,
			applied      = reply.result.value,
			turn         = turn,
			err          = reply.result.err,
		}
		if call.err == nil {
			support.task_run(&self.change, &call)
		} else {
			support.task_discard(&self.change)
		}
		if self.guard.shared != nil {
			retarget_guard_finish(self.guard)
			self.guard = {}
		}
		outbox_resolve(turn, resolver, call.value, call.err)
	}
	landing := self.landing
	self.landing = {}
	resize_landing_land(landing, worker, turn)
}

// Takes ownership of `reply` and `change` on every path, and borrows `shared`.
// `destroy_t` destroys a result that nobody takes (nil when `T` owns nothing).
@(private = "file")
resize_target_then :: proc(
	shared: ^Session_Shared,
	size: mln_style.Size,
	scale_factor: Maybe(f64),
	retarget: mln_engine.Target_Change,
	reply: Reply($T),
	change: support.Task(^Resize_Target_Then_Call(T)),
	destroy_t: proc(value: ^T),
) -> (
	err: mln_style.Error,
) {
	reply, change := reply, change
	// Once the change is on its way, these do nothing.
	defer {
		support.task_discard(&change)
		reply_destroy(&reply)
	}
	allocator := shared.arc.allocator
	post: mln_engine.Post_Effect
	map_: ^Map_Shared
	defer support.arc_release(map_)
	if sync.guard(&shared.state_mutex) {
		state := &shared.state
		check_usable(state) or_return
		map_ = support.arc_clone(state.map_)
		if map_ == nil {
			return mln_style.error_invalid_state("the render session has no map")
		}
		scale_factor := scale_factor.? or_else state.sent_scale_factor
		_ = mln_engine.physical_size(size, scale_factor) or_return
		mln_engine.target_kind_check(shared.kind, retarget, state.acquired_frames != 0) or_return
		sequence := map_shared_begin_command(map_) or_return
		state.sent_scale_factor = scale_factor
		state.resizes_sent += 1
		resized := Resized_Target(T) {
			work = session_state_register(state, reply_into_resolver(reply, destroy_t, allocator)),
			change = change,
			size = size,
			scale_factor = scale_factor,
			guard = retarget_guard_of_ring(shared, state),
			landing = {queue = session_queue_clone(&shared.queue)},
		}
		reply, change = {}, {}
		task := support.task_make(
			resized,
			proc(self: ^Resized_Target(T), reply: Session_Reply_Task(Applied)) {resized_target_run(self, reply)},
			proc(self: ^Resized_Target(T)) {resized_target_destroy(self)},
			allocator,
		)
		post = map_shared_end_resize(map_, sequence, size, scale_factor, support.arc_clone(shared), task)
	}
	mln_engine.post_effect_finish(post)
	return nil
}

// A copy of `source_id`, which must not be empty, from `allocator`.
@(private = "file")
source_id_of :: proc(source_id: string, allocator := context.allocator) -> (id: string, err: mln_style.Error) {
	if source_id == "" {
		return "", mln_style.error_invalid_argument("the source ID must not be empty")
	}
	return strings.clone(source_id, allocator), nil
}
