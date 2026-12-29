package mln_ffi_runtime

import "base:runtime"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Shared cross-thread map state, published snapshots, and handle lifecycle.

// What the runtime's thread publishes for a map's handles. Always behind a
// reference. Crosses threads.
@(private)
Published :: struct {
	using arc:          support.Arc,
	state_mutex:        sync.Mutex,
	// The map's snapshot and its ground as of its last flush, nil until
	// the map is built: one lock, so that a projection's view and ground
	// come from the same flush.
	state:              Maybe(Published_State), // guarded by state_mutex; Owned.
	cached_view_mutex:  sync.Mutex,
	// The converter built for the most recently queried explicit `Map_View`,
	// scoped to the currently published terrain ground and reused across
	// repeated conversion calls on the same rendered frame.
	cached_view:        Cached_View_State, // guarded by cached_view_mutex; Owned.
	updates_once:       sync.Once, // sets `updates`
	// The map's updates for its renderer, once the map is built: read it only
	// once `updates_once` is done.
	updates:            mln_engine.Update_Reader, // Owned.
	// The sequence number of the last command that ran and whose changes a
	// frame can show.
	applied:            u64, // atomic
	frame_clock_once:   sync.Once, // sets `frame_clock`
	// The map's frame clock, once the map is built (read it only once
	// `frame_clock_once` is done): each frame demand sets it, unless it is held.
	frame_clock:        mln_engine.Transform_Frame_Clock, // Owned.
	// The frame samples that demands asked for, numbered from 1, and the
	// last that the map took and a frame can show.
	samples_requested:  u64, // atomic
	sampled:            u64, // atomic
	// Whether a sample is on its way to the runtime's thread, which takes
	// the demands that ask meanwhile.
	sample_queued:      bool, // atomic
	event_mask:         Event_Mask, // atomic
	// What `state` and `cached_view` allocate from: the runtime's allocator.
	contents_allocator: runtime.Allocator,
}

@(private)
published_destroy :: proc(self: ^Published) {
	if state, ok := &self.state.?; ok {
		published_state_destroy(state)
	}
	cached_view_state_destroy(&self.cached_view)
	mln_engine.update_reader_destroy(&self.updates)
	mln_engine.transform_frame_clock_destroy(&self.frame_clock)
}

// The entry of a `Cached_View_State`: the view that was asked for, and its converter.
@(private)
Cached_View :: struct {
	view:      mln_engine.Map_View, // Owned.
	converter: mln_engine.View_Converter, // Owned.
}

@(private)
cached_view_destroy :: proc(self: ^Cached_View) {
	mln_engine.map_view_destroy(&self.view)
	mln_engine.view_converter_destroy(&self.converter)
}

// Cached converter for an explicit caller-supplied `mln_engine.Map_View`,
// scoped to one published terrain ground epoch so ground changes and map
// teardown evict it.
@(private)
Cached_View_State :: struct {
	ground_epoch: u64,
	closed:       bool,
	entry:        Maybe(Cached_View), // Owned.
}

@(private)
cached_view_state_destroy :: proc(self: ^Cached_View_State) {
	if entry, ok := &self.entry.?; ok {
		cached_view_destroy(entry)
	}
	self^ = {}
}

// The map's state as of a flush. Free it with `published_state_destroy`.
@(private)
Published_State :: struct {
	snapshot:      mln_engine.Map_Snapshot, // Owned.
	// To the least and to the greatest zoom.
	zoom_headroom: [2]f64,
	// The events that the map reported as of the flush.
	event_mask:    Event_Mask,
	// The ground the map draws (`mln_engine.map_ground`).
	ground:        ^mln_engine.Elevation, // Strong; nil: none.
	// Monotonic counter incremented whenever `ground` changes.
	ground_epoch:  u64,
	// Converter for the map's published view and ground, built directly from
	// the map's live state without round-tripping through `Map_View`.
	converter:     mln_engine.View_Converter, // Owned.
}

@(private)
published_state_destroy :: proc(self: ^Published_State) {
	mln_engine.map_snapshot_destroy(&self.snapshot)
	mln_engine.elevation_release(self.ground)
	mln_engine.view_converter_destroy(&self.converter)
	self^ = {}
}

// The sequence number of the last command that ran and whose changes a
// frame can show.
@(private, require_results)
published_applied :: proc(self: ^Published) -> u64 {
	return sync.atomic_load_explicit(&self.applied, .Seq_Cst)
}

// The last frame sample that the map took and a frame can show.
@(private, require_results)
published_sampled :: proc(self: ^Published) -> u64 {
	return sync.atomic_load_explicit(&self.sampled, .Seq_Cst)
}

// Whether a camera command was still animating as of the map's last
// published state.
@(private, require_results)
published_animating :: proc(self: ^Published) -> bool {
	if sync.guard(&self.state_mutex) {
		if state, ok := &self.state.?; ok {
			return state.snapshot.transition_in_progress
		}
	}
	return false
}

// What the handles of a map share with its render session. Always behind a
// reference, made by `map_make` in memory from the runtime's allocator,
// `arc.allocator`, which every command's memory comes from. Where both are
// held, `target_mutex` is locked before `sent_mutex`. Crosses threads.
@(private)
Map_Shared :: struct {
	using arc:          support.Arc,
	id:                 Map_Id,
	runtime:            ^Runtime_Shared, // Strong.
	mode:               mln_engine.Map_Mode,
	// The map's scale factor, an `f64`'s bits: the options' pixel ratio,
	// until a resize sends another.
	scale_factor:       u64, // atomic
	tile_cache_enabled: bool,
	system_fonts:       bool,
	local_ideographs:   bool,
	text_language:      ^support.Shared_String, // Strong; nil: none.
	target_mutex:       sync.Mutex,
	// The current or most recent attached render target, if any.
	target:             Maybe(Target_Slot), // guarded by target_mutex; Owned.
	// Monotonic counter for target generations across attach, resize, and
	// target replacement on this map.
	target_generation:  u64, // atomic
	sent_mutex:         sync.Mutex,
	// The sequence number of the last command sent. It stays locked while
	// a command is numbered and posted, so the runtime's thread runs the
	// map's commands in the order of their numbers.
	sent:               u64, // guarded by sent_mutex
	// Whether the handles refuse commands.
	released:           bool, // atomic
	// Whether the map's removal was posted to the runtime's thread.
	removed:            bool, // atomic
	published:          ^Published, // Strong.
}

// The target that a resize goes to, and the resize's reply, which nothing
// committed yet. The holder releases the session and uses the reply up.
@(private)
Target_Resize :: struct {
	session: ^Session_Shared, // Strong.
	reply:   Reply(Applied), // Owned.
}

// Takes ownership of `runtime_` and `published`, a strong reference each.
// Borrows `options`. Returns memory from `allocator`, the runtime's; pass the
// value to `map_make`, or free it with `map_shared_destroy`, which removes the
// map from its runtime.
@(private, require_results)
map_shared_make :: proc(
	id: Map_Id,
	runtime_: ^Runtime_Shared,
	options: ^Map_Options,
	published: ^Published,
	allocator := context.allocator,
) -> Map_Shared {
	text_language: ^support.Shared_String
	if language, ok := options.map_.text_language.?; ok {
		text_language = support.shared_string_create(language, allocator)
	}
	return {
		id = id,
		runtime = runtime_,
		mode = options.map_.map_mode,
		scale_factor = transmute(u64)options.map_.scale_factor,
		tile_cache_enabled = options.map_.tile_cache_enabled,
		system_fonts = options.map_.system_fonts,
		local_ideographs = options.map_.local_ideographs,
		text_language = text_language,
		sent = 1,
		published = published,
	}
}

@(private)
map_shared_next_target_generation :: proc(self: ^Map_Shared) -> u64 {
	return sync.atomic_add_explicit(&self.target_generation, 1, .Relaxed) + 1
}

@(private, require_results)
map_shared_is_released :: proc(self: ^Map_Shared) -> bool {
	return sync.atomic_load_explicit(&self.released, .Seq_Cst)
}

@(private, require_results)
map_shared_sent_sequence :: proc(self: ^Map_Shared) -> u64 {
	sync.guard(&self.sent_mutex)
	return self.sent
}

// Checks that the map is not released and the runtime is still running, and
// numbers a command. Without an `err`, it leaves the lock held that orders the
// commands: `map_shared_end_command` posts the command and unlocks, and what the
// command takes over is moved into its task in between. The error lives in temp
// memory.
@(private)
map_shared_begin_command :: proc(self: ^Map_Shared) -> (sequence: u64, err: mln_style.Error) {
	sync.mutex_lock(&self.sent_mutex)
	if map_shared_is_released(self) {
		err = map_shared_released()
	} else {
		err = runtime_shared_check_running(self.runtime)
	}
	if err != nil {
		sync.mutex_unlock(&self.sent_mutex)
		return 0, err
	}
	self.sent += 1
	return self.sent, nil
}

// Posts the `task` of the command that `map_shared_begin_command` numbered, and
// unlocks. Takes ownership of `task`. The caller finishes `post`, the wake or
// the rejected task, once it released its own locks.
@(private, require_results)
map_shared_end_command :: proc(self: ^Map_Shared, task: support.Task(Run_Task)) -> (post: mln_engine.Post_Effect) {
	post = runtime_shared_post_deferred(self.runtime, task)
	sync.mutex_unlock(&self.sent_mutex)
	return post
}

// The arguments of a `map_shared_send`'s `command`: the runtime, its outbox,
// the map, the command's sequence number and its resolver.
@(private)
Map_Command :: struct($R: typeid) {
	core:     ^Runtime_Core, // Borrowed: valid for the call.
	outbox:   ^Outbox, // Borrowed: valid for the call.
	map_id:   Map_Id,
	sequence: u64,
	resolver: Resolver(R), // Owned: the call takes it over.
}

// Numbers a command and posts it to the runtime's thread.
//
// Takes ownership of `reply` and `command` on every path. `destroy_r` destroys
// a result that nobody takes (nil when `R` owns nothing).
@(private)
map_shared_send :: proc(
	self: ^Map_Shared,
	reply: Reply($R),
	command: support.Task(Map_Command(R)),
	destroy_r: proc(value: ^R),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		command:  support.Task(Map_Command(R)), // Owned.
		id:       Map_Id,
		sequence: u64,
		resolver: Resolver(R), // Owned.
	}
	sequence, refused := map_shared_begin_command(self)
	if refused != nil {
		command := command
		refused = reply_refuse(reply, refused)
		support.task_discard(&command)
		return refused
	}
	allocator := self.runtime.arc.allocator
	captures := Captures{command, self.id, sequence, reply_into_resolver(reply, destroy_r, allocator)}
	task := support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
			resolver := c_.resolver
			c_.resolver = {}
			support.task_run(&c_.command, Map_Command(R){task.core, task.outbox, c_.id, c_.sequence, resolver})
		}, proc(c_: ^Captures) {
			support.task_discard(&c_.command)
			resolver_destroy(&c_.resolver)
		}, allocator)
	mln_engine.post_effect_finish(map_shared_end_command(self, task))
	return nil
}

// Refuses the commands sent from now on. Fails when the map was
// released already.
@(private)
map_shared_close :: proc(self: ^Map_Shared) -> (err: mln_style.Error) {
	sync.guard(&self.sent_mutex)
	if sync.atomic_exchange_explicit(&self.released, true, .Seq_Cst) {
		return map_shared_released()
	}
	return nil
}

// Removes the closed map from its runtime's thread, after the commands sent
// before, once. Takes ownership of `done` (nil: none), which reports the
// removal and is cancelled when the map was removed already.
@(private)
map_shared_remove :: proc(self: ^Map_Shared, done: Maybe(Resolver(struct {}))) {
	Done :: Maybe(Resolver(struct {}))
	done := done
	if sync.atomic_exchange_explicit(&self.removed, true, .Seq_Cst) {
		if resolver, ok := &done.?; ok {
			resolver_destroy(resolver)
		}
		return
	}
	allocator := self.runtime.arc.allocator
	// A runtime that a panic stopped let go of the map already.
	runtime_shared_remove_map(
		self.runtime,
		done,
		support.task_make(self.id, proc(id: ^Map_Id, task: Remove_Map_Task(Done)) {
				remove(task.core, id^, task.payload, task.outbox)
			}, allocator),
		support.task_from_proc(proc(done: Done) {
			if resolver, ok := done.?; ok {
				resolver_resolve(resolver)
			}
		}),
		proc(done: ^Done) {
			if resolver, ok := &done.?; ok {
				resolver_destroy(resolver)
			}
		},
	)
}

// Claims the target and orders its binding before subsequent commands.
// Commit the attach reply only once the claim can no longer fail.
//
// Takes ownership of `session`, a strong reference, on every path. `size` is
// that of its target, and `reply` the attach's, which the session takes over
// with the claim and leaves zero. Returns the binding's sequence number.
@(private)
map_shared_claim_and_bind_session :: proc(
	self: ^Map_Shared,
	session: ^Session_Shared,
	size: mln_style.Size,
	reply: ^Reply(struct {}),
) -> (
	sequence: u64,
	err: mln_style.Error,
) {
	Bound :: Bound_Session
	Captures :: struct {
		map_:     Map_Id,
		sequence: u64,
		extent:   mln_engine.Logical_Extent,
		link:     Session_Link, // Owned.
		reply:    Session_Reply(Bound), // Owned.
	}
	Bind :: struct {
		captures: ^Captures, // Borrowed: valid for the call.
		err:      mln_style.Error, // The resize's, in temp memory; nil: a success.
	}
	session := session
	// What an early return leaves, and the slot's old value, go once both locks
	// are free.
	replaced: Maybe(Target_Slot)
	defer {
		support.arc_release(session)
		if slot, ok := &replaced.?; ok {
			target_slot_destroy(slot)
		}
	}
	post: mln_engine.Post_Effect
	if sync.guard(&self.target_mutex) {
		sync.guard(&self.sent_mutex)
		if map_shared_is_released(self) {
			return 0, map_shared_released()
		}
		if existing, ok := &self.target.?; ok && existing.claimed {
			return 0, mln_style.error_invalid_state("the map already has an attached render target")
		}
		runtime_shared_check_running(self.runtime) or_return
		extent := session_shared_commit_attach(session, self, size, reply) or_return
		replaced = self.target
		self.target = Target_Slot {
			session = support.arc_clone(session),
			claimed = true,
		}
		self.sent += 1
		sequence = self.sent
		map_ := self.id
		allocator := self.runtime.arc.allocator
		link := Session_Link {
			id      = session.id,
			queue   = session_queue_clone(&session.queue),
			awaited = support.arc_clone(session.awaited_command),
		}
		binding := Session_Reply(Bound) {
			session_queue_clone(&link.queue),
			support.task_from_proc(proc(call: Session_Reply_Task(Bound)) {
				worker, bound, turn := call.worker, call.result, call.outbox
				if bound.err != nil {
					worker_bind_failed(worker, bound.err, turn)
					return
				}
				worker_bound(worker, bound.value.updates, bound.value.events, bound.value.published, turn)
			}),
			bound_session_destroy,
			allocator,
		}
		captures := Captures{map_, sequence, extent, link, binding}
		task := support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
				core, outbox := task.core, task.outbox
				if !mln_style.sorted_map_contains_key(&core.maps, c_.map_) {
					reply := c_.reply
					c_.reply = {}
					session_reply_send(reply, Bound{}, missing_map())
					return
				}
				bind := Bind {
					captures = c_,
				}
				apply_command(core, c_.map_, c_.sequence, outbox, proc(entry: ^Map_Entry, _: ^Outbox, bind: ^Bind) {
						if previous, ok := &entry.session.?; ok {
							session_link_destroy(previous)
						}
						entry.session = bind.captures.link
						bind.captures.link = {}
						bind.err = mln_engine.map_resize(&entry.map_, bind.captures.extent)
					}, proc(entry: ^Map_Entry, _: Applied, _: ^Outbox, bind: ^Bind) {
						reply := bind.captures.reply
						bind.captures.reply = {}
						if bind.err != nil {
							session_reply_send(reply, Bound{}, bind.err)
							return
						}
						session_reply_send(
							reply,
							Bound {
								mln_engine.map_update_reader(&entry.map_),
								mln_engine.map_renderer_events(&entry.map_),
								support.arc_clone(entry.published),
							},
						)
					}, &bind)
			}, proc(c_: ^Captures) {
				session_reply_destroy(&c_.reply)
				session_link_destroy(&c_.link)
			}, allocator)
		post = runtime_shared_post_bind(self.runtime, map_, session, task)
		session = nil
	}
	mln_engine.post_effect_finish(post)
	return sequence, nil
}

// What the map answers a session's binding with, in the `Session_Reply` of
// `map_shared_claim_and_bind_session`: the arguments of `worker_bound`.
@(private = "file")
Bound_Session :: struct {
	updates:   mln_engine.Update_Reader, // Owned.
	events:    mln_engine.Renderer_Events, // Owned.
	published: ^Published, // Strong.
}

@(private = "file")
bound_session_destroy :: proc(self: ^Bound_Session) {
	mln_engine.update_reader_destroy(&self.updates)
	mln_engine.event_queue_destroy(&self.events)
	support.arc_release(self.published)
	self^ = {}
}

// Marks the target `id` as no longer claiming the map so another target
// may attach, keeping its terminal snapshot readable until replaced, and
// removes the map when a release or dispose waited for it.
@(private)
map_shared_release_target_claim :: proc(self: ^Map_Shared, id: Session_Id) {
	removal: Maybe(Resolver(struct {}))
	if sync.guard(&self.target_mutex) {
		if existing, ok := &self.target.?; ok && existing.session.id == id {
			existing.claimed = false
			removal, existing.removal = existing.removal, nil
		}
	}
	if removal != nil {
		map_shared_remove(self, removal)
	}
}

// Returns the map's current or most recent target (nil: none), a new strong
// reference.
@(private, require_results)
map_shared_target :: proc(self: ^Map_Shared) -> ^Session_Shared {
	sync.guard(&self.target_mutex)
	if slot, ok := &self.target.?; ok {
		return support.arc_clone(slot.session)
	}
	return nil
}

// Post an unattached resize before a target can claim the map, or
// leave the reply uncommitted for the target that claimed it first.
//
// Takes ownership of `reply` on every path; `resize`, given when `ok`, hands
// it back with the target, a strong reference.
@(private)
map_shared_resize_unattached_or_target :: proc(
	self: ^Map_Shared,
	extent: mln_engine.Logical_Extent,
	reply: Reply(Applied),
) -> (
	resize: Target_Resize,
	ok: bool,
	err: mln_style.Error,
) {
	Captures :: struct {
		id:       Map_Id,
		sequence: u64,
		extent:   mln_engine.Logical_Extent,
		resolver: Resolver(Applied), // Owned.
	}
	reply := reply
	// The zero value, once the reply moved on.
	defer reply_destroy(&reply)
	post: mln_engine.Post_Effect
	if sync.guard(&self.target_mutex) {
		sync.guard(&self.sent_mutex)
		if map_shared_is_released(self) {
			return {}, false, map_shared_released()
		}
		if target, exists := &self.target.?; exists && target.claimed {
			resize = {support.arc_clone(target.session), reply}
			reply = {}
			return resize, true, nil
		}
		_ = mln_engine.physical_size(extent.size, extent.scale_factor) or_return
		runtime_shared_check_running(self.runtime) or_return
		sync.atomic_store_explicit(&self.scale_factor, transmute(u64)extent.scale_factor, .Seq_Cst)
		self.sent += 1
		allocator := self.runtime.arc.allocator
		captures := Captures{self.id, self.sent, extent, reply_into_resolver(reply, nil, allocator)}
		reply = {}
		post = runtime_shared_post_deferred(
			self.runtime,
			support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
					resolver := c_.resolver
					c_.resolver = {}
					run_command(
						task.core,
						c_.id,
						c_.sequence,
						applied_result,
						resolver,
						task.outbox,
						nil,
						proc(call: ^Map_Call(struct {}), extent: ^mln_engine.Logical_Extent) {
							call.err = mln_engine.map_resize(call.map_, extent^)
						},
						&c_.extent,
					)
				}, proc(c_: ^Captures) {
					resolver_destroy(&c_.resolver)
				}, allocator),
		)
	}
	mln_engine.post_effect_finish(post)
	return {}, false, nil
}

// What the tasks of `map_shared_unbind_session` and
// `map_shared_clear_gpu_frames` capture.
@(private = "file")
Map_Shared_Session_Task :: struct {
	map_id: Map_Id,
	id:     Session_Id,
}

// Unbinds the target `id` from the map on the runtime's thread, after
// the commands sent before. Finish the effect after unlocking.
@(private, require_results)
map_shared_unbind_session :: proc(self: ^Map_Shared, id: Session_Id) -> mln_engine.Post_Effect {
	captures := Map_Shared_Session_Task{self.id, id}
	// A runtime that shut down has no map to unbind from.
	return runtime_shared_post_if_running(
		self.runtime,
		support.task_make(captures, proc(c_: ^Map_Shared_Session_Task, task: Run_Task) {
				unbind(task.core, c_.map_id, c_.id)
			}, self.runtime.arc.allocator),
	)
}

// `clear_gpu_frames` on the runtime's thread, after the commands sent before.
// Finish the effect after unlocking.
@(private, require_results)
map_shared_clear_gpu_frames :: proc(self: ^Map_Shared, id: Session_Id) -> mln_engine.Post_Effect {
	captures := Map_Shared_Session_Task{self.id, id}
	return runtime_shared_post_if_running(
		self.runtime,
		support.task_make(captures, proc(c_: ^Map_Shared_Session_Task, task: Run_Task) {
				clear_gpu_frames(task.core, c_.map_id, c_.id)
			}, self.runtime.arc.allocator),
	)
}

// For a frame demanded now: sets the map's frame clock, which its
// animations sample at and its camera commands start from, and while
// an animation runs, has the map sample it at this time. Returns the
// sample that the frame waits for, or 0 for none, and the post to finish after
// unlocking.
@(private, require_results)
map_shared_frame_demanded :: proc(self: ^Map_Shared) -> (sample: u64, post: mln_engine.Post_Effect) {
	published := self.published
	if sync.atomic_load_explicit(&published.frame_clock_once.done, .Acquire) {
		mln_engine.transform_frame_clock_set(&published.frame_clock, mln_style.clock_now(nil))
	}
	if self.mode != .Continuous || !published_animating(published) {
		return 0, {}
	}
	sample = sync.atomic_add_explicit(&published.samples_requested, 1, .Seq_Cst) + 1
	if sync.atomic_exchange_explicit(&published.sample_queued, true, .Seq_Cst) {
		return sample, {}
	}
	post = runtime_shared_post_apart(self.runtime, support.task_make(self.id, proc(id: ^Map_Id, task: Run_Task) {
				sample_frame(task.core, id^, task.outbox)
			}, self.runtime.arc.allocator))
	return sample, post
}

// Ends the command `sequence` that `map_shared_begin_command` numbered with one
// that resizes the map to `size` at `scale_factor`, then runs `resized` with its
// outcome on the thread of the target that `session` drives, before the target
// learns of any later command.
//
// Takes ownership of `session`, a strong reference, and `resized`. Finish `post`
// after unlocking.
@(private, require_results)
map_shared_end_resize :: proc(
	self: ^Map_Shared,
	sequence: u64,
	size: mln_style.Size,
	scale_factor: f64,
	session: ^Session_Shared,
	resized: support.Task(Session_Reply_Task(Applied)),
) -> (
	post: mln_engine.Post_Effect,
) {
	Captures :: struct {
		session:  ^Session_Shared, // Strong.
		id:       Map_Id,
		sequence: u64,
		extent:   mln_engine.Logical_Extent,
		reply:    Session_Reply(Applied), // Owned.
	}
	Resize :: struct {
		captures: ^Captures, // Borrowed: valid for the call.
		err:      mln_style.Error, // In temp memory; nil: a success.
	}
	sync.atomic_store_explicit(&self.scale_factor, transmute(u64)scale_factor, .Seq_Cst)
	allocator := self.runtime.arc.allocator
	captures := Captures {
		session  = session,
		id       = self.id,
		sequence = sequence,
		extent   = {size, scale_factor},
		reply    = Session_Reply(Applied){session_queue_clone(&session.queue), resized, nil, allocator},
	}
	return map_shared_end_command(self, support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
				core, outbox := task.core, task.outbox
				abandoned: bool
				if sync.guard(&c_.session.state_mutex) {
					state := &c_.session.state
					abandoned = c_.session.driver == .Core_Worker && state.lifecycle == .Abandoned
					if !abandoned {
						state.resizes_started += 1
					}
				}
				if abandoned {
					reply := c_.reply
					c_.reply = {}
					session_reply_send(
						reply,
						Applied{},
						mln_style.error_target_lost("the render session was abandoned"),
					)
					return
				}
				if !mln_style.sorted_map_contains_key(&core.maps, c_.id) {
					reply := c_.reply
					c_.reply = {}
					session_reply_send(reply, Applied{}, missing_map())
					return
				}
				resize := Resize {
					captures = c_,
				}
				apply_command(core, c_.id, c_.sequence, outbox, proc(entry: ^Map_Entry, _: ^Outbox, resize: ^Resize) {
						resize.err = mln_engine.map_resize(&entry.map_, resize.captures.extent)
					}, proc(_: ^Map_Entry, applied: Applied, _: ^Outbox, resize: ^Resize) {
						reply := resize.captures.reply
						resize.captures.reply = {}
						session_reply_send(reply, applied if resize.err == nil else Applied{}, resize.err)
					}, &resize)
			}, proc(c_: ^Captures) {
				support.arc_release(c_.session)
				session_reply_destroy(&c_.reply)
			}, allocator))
}

// Closes the map and removes it from its runtime, with the removal that its
// target still held.
@(private)
map_shared_destroy :: proc(self: ^Map_Shared) {
	if self.runtime == nil {
		return
	}
	_ = map_shared_close(self)
	deferred: Maybe(Resolver(struct {}))
	if slot, ok := &self.target.?; ok {
		deferred, slot.removal = slot.removal, nil
		target_slot_destroy(slot)
	}
	self.target = nil
	map_shared_remove(self, deferred)
	support.arc_release(self.runtime)
	support.arc_release(self.text_language)
	support.arc_release(self.published)
}

// Tears down any active target and closes the map when the last external `Map`
// handle is destroyed. Always behind a reference, which only the `Map`s share.
// Crosses threads.
@(private)
Map_Handle :: struct {
	using arc: support.Arc,
	shared:    ^Map_Shared, // Strong.
}

// Unless the map was released, closes it, disposes of its target, whose end it
// waits for off the library's threads when a core worker drives it, and removes
// the map.
@(private)
map_handle_destroy :: proc(self: ^Map_Handle) {
	if self.shared == nil {
		return
	}
	shared := self.shared
	self.shared = nil
	defer support.arc_release(shared)
	if map_shared_is_released(shared) {
		return
	}
	_ = map_shared_close(shared)
	if target := map_shared_target(shared); target != nil {
		defer support.arc_release(target)
		wait := target.driver == .Core_Worker && !mln_engine.is_library_thread() && !session_shared_is_released(target)
		if wait {
			allocator := shared.runtime.arc.allocator
			done: sync.One_Shot_Event
			reply := reply_callback(
				support.task_make(
					&done,
					proc(_: ^^sync.One_Shot_Event, _: Reply_Result(struct {})) {},
					proc(done: ^^sync.One_Shot_Event) {sync.one_shot_event_signal(done^)},
					allocator,
				),
			)
			if err := session_shared_dispose(target, reply_into_resolver(reply, nil, allocator)); err == nil {
				sync.one_shot_event_wait(&done)
			}
		} else {
			_ = session_shared_dispose(target, nil)
		}
	}
	deferred: Maybe(Resolver(struct {}))
	if sync.guard(&shared.target_mutex) {
		if slot, ok := &shared.target.?; ok {
			deferred, slot.removal = slot.removal, nil
		}
	}
	map_shared_remove(shared, deferred)
}

// The error of a call on a released map, in temp memory.
@(private, require_results)
map_shared_released :: proc() -> mln_style.Error {
	return mln_style.error_invalid_state("the map was released")
}

// The error of a command whose map failed to be built, or was released
// while the command was on its way, in temp memory.
@(private, require_results)
missing_map :: proc() -> mln_style.Error {
	return mln_style.error_invalid_state("the map failed to be built or was released")
}

// The arguments of what a render session runs with the outcome of a command it
// waits for, `Session_Reply.reply`: the session's worker, the outcome, whose
// value the call takes over and whose error it borrows, and the turn's outbox.
@(private)
Session_Reply_Task :: struct($T: typeid) {
	worker: ^Worker, // Borrowed: valid for the call.
	result: Reply_Result(T), // The value is Owned.
	outbox: ^Outbox, // Borrowed: valid for the call.
}

// What a render session waits for from a command on the runtime's thread:
// `reply` runs on the session's thread with the command's outcome, or with an
// error if the command is discarded without one, as when a panic stopped the
// runtime.
//
// A movable value, which `session_reply_send` uses up; free one that isn't sent
// with `session_reply_destroy`. Crosses threads.
//
// Private to the file but for its test, `port__map__shared__..` of
// render_session_test.odin.
@(private)
Session_Reply :: struct($T: typeid) {
	queue:     Session_Queue, // Owned.
	reply:     support.Task(Session_Reply_Task(T)), // Owned; empty once sent.
	// Destroys a value that no worker takes; nil when `T` owns nothing.
	destroy_t: proc(value: ^T),
	// What the posted tasks, and the copy of an error that one carries, are
	// from: the runtime's allocator.
	allocator: runtime.Allocator,
}

// Takes ownership of `self` and `value`, and copies `err` (nil: a success).
@(private)
session_reply_send :: proc(self: Session_Reply($T), value: T, err: mln_style.Error = nil) {
	self := self
	session_reply_post(&self, value, err)
	session_queue_destroy(&self.queue)
}

// Posts the reply's task with the outcome to the session's worker, and leaves
// the reply empty. Takes ownership of `value`, and copies `err` (nil: a
// success).
@(private = "file")
session_reply_post :: proc(self: ^Session_Reply($T), value: T, err: mln_style.Error) {
	Captures :: struct {
		reply:     support.Task(Session_Reply_Task(T)), // Owned.
		value:     T, // Owned while `has_value`.
		has_value: bool,
		err:       mln_style.Error, // Owned; nil: a success.
		destroy_t: proc(value: ^T),
		allocator: runtime.Allocator,
	}
	captures := Captures {
		self.reply,
		value,
		err == nil,
		mln_style.error_clone(err, self.allocator),
		self.destroy_t,
		self.allocator,
	}
	self.reply = {}
	session_queue_post(&self.queue, support.task_make(captures, proc(c_: ^Captures, task: Worker_Run_Task) {
				value := c_.value
				c_.value, c_.has_value = {}, false
				support.task_run(&c_.reply, Session_Reply_Task(T){task.worker, {value, c_.err}, task.outbox})
			}, proc(c_: ^Captures) {
				support.task_discard(&c_.reply)
				if c_.has_value && c_.destroy_t != nil {
					support.destroy_with(&c_.value, c_.destroy_t, c_.allocator)
				}
				mln_style.error_destroy(&c_.err, c_.allocator)
			}, self.allocator))
}

// Posts a cancellation to the session unless the reply was sent.
@(private)
session_reply_destroy :: proc(self: ^Session_Reply($T)) {
	if self.reply.run != nil {
		session_reply_post(self, T{}, mln_style.error_cancelled("the runtime stopped before the command ran"))
	}
	session_queue_destroy(&self.queue)
	self^ = {}
}
