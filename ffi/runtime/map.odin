package mln_ffi_runtime

import "base:runtime"
import "core:strings"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A handle to a map that lives on its runtime's thread.
//
// What a command keeps (the copies of its strings, its closures' boxes) and
// what its result owns comes from the runtime's allocator,
// `self.handle.shared.arc.allocator`.

// The ID of a map, unique within its runtime.
Map_Id :: distinct u64

// How to create a map.
//
// The zero value is not the default: start from `MAP_OPTIONS_DEFAULT`. The
// options own the strings of `map_`, which hold no allocator: copy and free
// them with `mln_engine.map_options_clone` and
// `mln_engine.map_options_destroy`.
Map_Options :: struct {
	map_:       mln_engine.Map_Options `debug:"map"`, // Owned.
	// The events that the map reports.
	event_mask: Event_Mask,
}

// The default map, which reports every event. Owns no memory.
MAP_OPTIONS_DEFAULT :: Map_Options {
	map_       = mln_engine.MAP_OPTIONS_DEFAULT,
	event_mask = EVENT_MASK_ALL,
}

// What a map command left behind once it ran.
Applied :: struct {
	// The command's place among the map's commands: the map's creation is
	// 1, and each command takes the next number when it is sent.
	sequence:                 u64,
	// The map's generation after the command: a snapshot with this
	// generation or a later one includes the command.
	generation:               u64,
	// The map's update generation after the command: a frame that renders
	// this update or a later one shows the command.
	render_update_generation: u64,
}

// The camera, and the generation of the map that it belongs to.
Camera_Query :: struct {
	generation: u64,
	camera:     mln_engine.Camera,
}

// A handle to a map, which lives on its runtime's thread and may have an
// attached GPU render target.
//
// Each command takes the next sequence number when it is sent and runs on the
// runtime's thread after every command sent before it, to this map, another map
// or the runtime. Its result is delivered to its `Reply`, or the call returns
// an error, in temp memory, when it can't be sent, in which case the reply is
// destroyed without running. A command sent before the map is built waits for
// it. `map_clone` is another handle to the same map, and any thread may use
// one.
//
// The map lives until `map_release`, `map_dispose`, or until its last handle is
// destroyed. A command on a released map fails with
// `mln_style.Error_Kind.Invalid_State`.
//
// Every command takes ownership of its `reply`, and of each owned argument, on
// every path; it borrows and copies strings.
//
// A handle can move between calls. Crosses threads.
Map :: struct {
	handle:         ^Map_Handle, // Strong.
	// What a `mln_engine.Gesture_Recognizer(Map)` drives the map through, which
	// `map_make` sets.
	gesture_camera: mln_engine.Gesture_Camera,
}

// Another handle to the same map. Free it with `map_destroy`.
@(require_results)
map_clone :: proc(self: ^Map) -> Map {
	return {handle = support.arc_clone(self.handle), gesture_camera = {vtable = &map_gesture_camera_vtable}}
}

// Releases the handle, whose last reference closes the map
// (`map_handle_destroy`).
map_destroy :: proc(self: ^Map) {
	support.arc_release(self.handle)
	self^ = {}
}

// Takes ownership of `shared`. Returns memory from `allocator`, the runtime's;
// free it with `map_destroy`.
@(private, require_results)
map_make :: proc(shared: Map_Shared, allocator := context.allocator) -> Map {
	shared_ := support.arc_create(shared, map_shared_destroy, allocator)
	return {
		handle = support.arc_create(Map_Handle{shared = shared_}, map_handle_destroy, allocator),
		gesture_camera = {vtable = &map_gesture_camera_vtable},
	}
}

// Numbers a command and posts it to the runtime's thread.
//
// Takes ownership of `reply` and `command` on every path. `destroy_r` destroys
// a result that nobody takes (nil when `R` owns nothing).
@(private)
map_post :: proc(
	self: ^Map,
	reply: Reply($R),
	command: support.Task(Map_Command(R)),
	destroy_r: proc(value: ^R),
) -> (
	err: mln_style.Error,
) {
	return map_shared_send(self.handle.shared, reply, command, destroy_r)
}

@(require_results)
map_id :: proc(self: ^Map) -> Map_Id {
	return self.handle.shared.id
}

// When the map renders, as its options set it.
@(require_results)
map_mode :: proc(self: ^Map) -> mln_engine.Map_Mode {
	return self.handle.shared.mode
}

// The runtime that the map lives on: another handle to it, freed with
// `runtime_destroy`.
@(require_results)
map_runtime :: proc(self: ^Map) -> Runtime {
	return {shared = support.arc_clone(self.handle.shared.runtime)}
}

// The sequence number of the last command sent to the map.
@(require_results)
map_sent_sequence :: proc(self: ^Map) -> u64 {
	return map_shared_sent_sequence(self.handle.shared)
}

// The sequence number of the last command that ran. While the
// runtime's thread runs several queued commands as one burst, they
// count once the frame that shows them all can.
@(require_results)
map_applied_sequence :: proc(self: ^Map) -> u64 {
	return sync.atomic_load_explicit(&self.handle.shared.published.applied, .Seq_Cst)
}

// The map's state after the last command that ran, without waiting for
// the commands still on their way. To read the state after them, send a
// command and read the snapshot once it completes, or use a query such
// as `map_camera`. Its `update_generation` counts the
// renderer's updates as they are when it is read, which can be later
// than the rest of the state.
//
// Fails with `mln_style.Error_Kind.Invalid_State` until the
// map is built, and after it is released. The error lives in temp memory.
//
// Returns memory from `allocator`; free it with
// `mln_engine.map_snapshot_destroy`.
map_snapshot :: proc(
	self: ^Map,
	allocator := context.allocator,
) -> (
	snapshot: mln_engine.Map_Snapshot,
	err: mln_style.Error,
) {
	snapshot, _ = map_snapshot_and_event_mask(self, allocator) or_return
	return snapshot, nil
}

// The `map_snapshot` and the events that the map reported
// at the same point, so both show the same commands.
//
// Fails as `map_snapshot` does. Returns memory from `allocator`; free the
// snapshot with `mln_engine.map_snapshot_destroy`.
map_snapshot_and_event_mask :: proc(
	self: ^Map,
	allocator := context.allocator,
) -> (
	snapshot: mln_engine.Map_Snapshot,
	event_mask: Event_Mask,
	err: mln_style.Error,
) {
	{
		state := map_lock_published(self) or_return
		defer map_unlock_published(self)
		snapshot = mln_engine.map_snapshot_clone(&state.snapshot, allocator)
		event_mask = state.event_mask
	}
	// The map publishes an update, which the renderer may draw at once,
	// before it copies the snapshot: count the updates as they are now, so
	// a frame never shows a later update than the snapshot.
	published := self.handle.shared.published
	if sync.atomic_load_explicit(&published.updates_once.done, .Acquire) {
		snapshot.update_generation = mln_engine.update_reader_generation(&published.updates)
	}
	return snapshot, event_mask, nil
}

// A converter for `view`, or for the map's view as of `map_snapshot` for nil,
// on the ground the map drew then (`mln_engine.map_ground`): it converts as the
// map does, in the view's projection, over terrain on the ground the renderer
// drew when `view` shares its coordinate system, else on the flat map. It is
// the caller's, and doesn't follow the map.
//
// Fails as `map_snapshot` does, and for `view` as
// `mln_engine.map_view_to_state`.
//
// Borrows `view`. Free the converter with `mln_engine.view_converter_destroy`;
// it shares its view's memory, from the runtime's allocator, with the map.
map_view_converter :: proc(
	self: ^Map,
	view: ^mln_engine.Map_View,
) -> (
	converter: mln_engine.View_Converter,
	err: mln_style.Error,
) {
	ground: ^mln_engine.Elevation // Strong; nil: none.
	ground_epoch: u64
	{
		state := map_lock_published(self) or_return
		defer map_unlock_published(self)
		if view == nil || mln_engine.map_view_equal(&state.snapshot.view, view) {
			return mln_engine.view_converter_clone(&state.converter), nil
		}
		ground = mln_engine.elevation_retain(state.ground)
		ground_epoch = state.ground_epoch
	}
	published := self.handle.shared.published
	is_cached: bool
	if sync.guard(&published.cached_view_mutex) {
		cache := &published.cached_view
		if entry, ok := &cache.entry.?;
		   ok && !cache.closed && cache.ground_epoch == ground_epoch && mln_engine.map_view_equal(&entry.view, view) {
			converter, is_cached = mln_engine.view_converter_clone(&entry.converter), true
		}
	}
	if is_cached {
		mln_engine.elevation_release(ground)
		return converter, nil
	}
	allocator := published.contents_allocator
	converter, err = mln_engine.view_converter_from_view(view, allocator)
	if err != nil {
		mln_engine.elevation_release(ground)
		return {}, err
	}
	converter = mln_engine.view_converter_with_ground(converter, ground, allocator)
	// Move any evicted entry out before destroying it so a caller-owned CRS
	// destructor cannot re-enter this mutex.
	evicted: Maybe(Cached_View)
	if sync.guard(&published.cached_view_mutex) {
		cache := &published.cached_view
		if !cache.closed && cache.ground_epoch == ground_epoch {
			evicted = cache.entry
			cache.entry = Cached_View {
				mln_engine.map_view_clone(view, allocator),
				mln_engine.view_converter_clone(&converter),
			}
		}
	}
	if entry, ok := &evicted.?; ok {
		cached_view_destroy(entry)
	}
	return converter, nil
}

// Locks what the map's last flush published, which `map_unlock_published`
// unlocks; `state` is valid until then. Fails with
// `mln_style.Error_Kind.Invalid_State`, and nothing locked, until the map is
// built, and after it is released.
@(private)
map_lock_published :: proc(self: ^Map) -> (state: ^Published_State, err: mln_style.Error) {
	shared := self.handle.shared
	if map_shared_is_released(shared) {
		return nil, map_shared_released()
	}
	sync.mutex_lock(&shared.published.state_mutex)
	published, ok := &shared.published.state.?
	if !ok {
		sync.mutex_unlock(&shared.published.state_mutex)
		return nil, mln_style.error_invalid_state("the map isn't built")
	}
	return published, nil
}

@(private)
map_unlock_published :: proc(self: ^Map) {
	sync.mutex_unlock(&self.handle.shared.published.state_mutex)
}

// The events that the map reports, as of the last command that ran.
@(require_results)
map_event_mask :: proc(self: ^Map) -> Event_Mask {
	return sync.atomic_load_explicit(&self.handle.shared.published.event_mask, .Seq_Cst)
}

// The call of a command's body, and what the body makes of it.
@(private)
Map_Call :: struct($T: typeid) {
	map_:   ^mln_engine.Map `debug:"map"`, // Borrowed: valid for the call; `entry`'s.
	entry:  ^Map_Entry, // Borrowed: valid for the call.
	outbox: ^Outbox, // Borrowed: valid for the call.
	// Owned by the caller once the call returns, in memory from
	// `context.allocator`, the runtime's.
	value:  T,
	err:    mln_style.Error, // In temp memory; nil: a success.
}

// Sends a command that runs `apply` on the map's entry, and delivers what
// `finish` makes of its result and the map after it to `reply`.
//
// Takes ownership of `reply` and `apply` on every path. `finish` takes
// ownership of `value`. `destroy_t` and `destroy_r` destroy a value and a
// result that nobody takes (nil when the type owns nothing).
@(private)
map_send :: proc(
	self: ^Map,
	reply: Reply($R),
	apply: support.Task(^Map_Call($T)),
	finish: proc(value: T, entry: ^Map_Entry) -> R,
	destroy_t: proc(value: ^T),
	destroy_r: proc(value: ^R),
) -> (
	err: mln_style.Error,
) {
	sequence, refused := map_shared_begin_command(self.handle.shared)
	if refused != nil {
		apply := apply
		refused = reply_refuse(reply, refused)
		support.task_discard(&apply)
		return refused
	}
	map_end_command(self, sequence, reply, apply, finish, destroy_t, destroy_r)
	return nil
}

// Posts the command `sequence` that `map_shared_begin_command` numbered, and
// unlocks. The rest is as for `map_send`.
@(private)
map_end_command :: proc(
	self: ^Map,
	sequence: u64,
	reply: Reply($R),
	apply: support.Task(^Map_Call($T)),
	finish: proc(value: T, entry: ^Map_Entry) -> R,
	destroy_t: proc(value: ^T),
	destroy_r: proc(value: ^R),
) {
	Captures :: struct {
		id:        Map_Id,
		sequence:  u64,
		apply:     support.Task(^Map_Call(T)), // Owned.
		finish:    proc(value: T, entry: ^Map_Entry) -> R,
		destroy_t: proc(value: ^T),
		resolver:  Resolver(R), // Owned.
	}
	shared := self.handle.shared
	resolver := reply_into_resolver(reply, destroy_r, shared.arc.allocator)
	captures := Captures{shared.id, sequence, apply, finish, destroy_t, resolver}
	task := support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
			resolver := c_.resolver
			c_.resolver = {}
			run_command(
				task.core,
				c_.id,
				c_.sequence,
				c_.finish,
				resolver,
				task.outbox,
				c_.destroy_t,
				proc(call: ^Map_Call(T), apply: ^support.Task(^Map_Call(T))) {support.task_run(apply, call)},
				&c_.apply,
			)
		}, proc(c_: ^Captures) {
			support.task_discard(&c_.apply)
			resolver_destroy(&c_.resolver)
		}, shared.arc.allocator)
	mln_engine.post_effect_finish(map_shared_end_command(shared, task))
}

// The strings that a command's task owns, copies of the caller's: its string
// arguments in order, and `before`, the layer to insert below.
@(private)
Command_Texts :: struct {
	texts:     [3]string, // Owned.
	before:    Maybe(string), // Owned.
	allocator: runtime.Allocator,
}

// Copies the texts to memory from the runtime's allocator; free them with
// `command_texts_destroy`.
@(private, require_results)
command_texts_make :: proc(self: ^Map, texts: [3]string, before: Maybe(string) = nil) -> (copied: Command_Texts) {
	copied.allocator = self.handle.shared.arc.allocator
	for text, i in texts {
		copied.texts[i] = strings.clone(text, copied.allocator)
	}
	if text, ok := before.?; ok {
		copied.before = strings.clone(text, copied.allocator)
	}
	return copied
}

@(private)
command_texts_destroy :: proc(self: ^Command_Texts) {
	for text in self.texts {
		delete(text, self.allocator)
	}
	if text, ok := self.before.?; ok {
		delete(text, self.allocator)
	}
	self^ = {}
}

// The `destroy_r` of a query whose result is a text.
@(private)
result_text_destroy :: proc(value: ^string) {
	delete(value^)
	value^ = ""
}

// The `destroy_r` of a query whose result is a text or nil.
@(private)
result_maybe_text_destroy :: proc(value: ^Maybe(string)) {
	if text, ok := value.?; ok {
		delete(text)
	}
	value^ = nil
}

// A command that changes the map. Takes ownership of `reply` and `apply` on
// every path.
@(private)
map_command :: proc(
	self: ^Map,
	reply: Reply(Applied),
	apply: support.Task(^Map_Call(struct {})),
) -> (
	err: mln_style.Error,
) {
	return map_send(self, reply, apply, applied_result, nil, nil)
}

// A command that reads the map. Takes ownership of `reply` and `read` on every
// path. `destroy_t` destroys a result that nobody takes (nil when `T` owns
// nothing).
@(private)
map_query :: proc(
	self: ^Map,
	reply: Reply($T),
	read: support.Task(^Map_Call(T)),
	destroy_t: proc(value: ^T),
) -> (
	err: mln_style.Error,
) {
	return map_send(self, reply, read, proc(value: T, _: ^Map_Entry) -> T {return value}, destroy_t, destroy_t)
}

// The call of a `map_with_core`'s `f`: the map, then its result.
Map_With_Core_Call :: struct($R: typeid) {
	map_:  ^mln_engine.Map `debug:"map"`, // Borrowed: valid for the call.
	// Owned by the caller once the call returns, in memory from
	// `context.allocator`, the runtime's.
	value: R,
}

// Runs `f` on the map itself, on the runtime's thread, in its place among the
// map's commands. It sees the effects of the commands sent before it. The map
// handles what `f` changed, and reports its events, before `reply` runs.
//
// Takes ownership of `f` and `reply` on every path. `destroy_r` destroys a
// result that nobody takes (nil when `R` owns nothing).
map_with_core :: proc(
	self: ^Map,
	f: support.Task(^Map_With_Core_Call($R)),
	reply: Reply(R),
	destroy_r: proc(value: ^R),
) -> (
	err: mln_style.Error,
) {
	F :: support.Task(^Map_With_Core_Call(R))
	read := support.task_make(f, proc(f: ^F, call: ^Map_Call(R)) {
			core := Map_With_Core_Call(R) {
				map_ = call.map_,
			}
			support.task_run(f, &core)
			call.value = core.value
		}, proc(f: ^F) {
			support.task_discard(f)
		}, self.handle.shared.arc.allocator)
	return map_query(self, reply, read, destroy_r)
}

// Releases the map and any attached render target in order. `reply`
// reports once both the target (if attached) and the map have been torn
// down.
//
// Fails with `mln_style.Error_Kind.Invalid_State`
// when the map was released already or while the host still holds an
// acquired frame from the map's render target.
map_release :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	return map_begin_release(self, false, false, reply)
}

// Releases the map as `map_release` does, calling
// `on_retiring` with the active target's attachment ID (nil: none) once
// release has been accepted and before teardown can resolve `reply`.
//
// `on_retiring` gets `data` and runs at most once, on this thread.
map_release_with :: proc(
	self: ^Map,
	reply: Reply(struct {}),
	on_retiring: proc(target: Maybe(u64), data: ^$D),
	data: ^D,
) -> (
	err: mln_style.Error,
) {
	return map_begin_release(self, false, false, reply, (proc(target: Maybe(u64), data: rawptr))(on_retiring), data)
}

// Releases the map and any attached render target in any state, without
// waiting: a caller-driven target is abandoned immediately so teardown
// does not wait for another service call.
//
// Fails with `mln_style.Error_Kind.Invalid_State`
// when the map was released already.
map_dispose :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	return map_begin_release(self, true, false, reply)
}

// Releases the map in any state, abandoning any attached target without
// making further graphics calls (keeping its graphics objects until
// process exit), for host shutdown and GC finalizers.
//
// Fails with `mln_style.Error_Kind.Invalid_State`
// when the map was released already.
map_dispose_keeping_graphics :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	return map_begin_release(self, true, true, reply)
}

// Releases the map and any attached render target in any state, calling
// `on_retiring` with the retiring target's ID (nil: none) before starting
// teardown so FFI callers can keep a caller-driven target serviceable if
// teardown must still be driven to completion.
//
// `on_retiring` gets `data` and runs at most once, on this thread.
map_dispose_with :: proc(
	self: ^Map,
	keep_graphics: bool,
	reply: Reply(struct {}),
	on_retiring: proc(target: Maybe(u64), data: ^$D),
	data: ^D,
) -> (
	err: mln_style.Error,
) {
	return map_begin_release(
		self,
		true,
		keep_graphics,
		reply,
		(proc(target: Maybe(u64), data: rawptr))(on_retiring),
		data,
	)
}

// Finishes the teardown of a closed map once `on_retiring` returned: commits
// the reply, and removes the map, or leaves its removal to the target that still
// claims it and finishes that target's release.
//
// Takes ownership of `reply`, and of `session`, a strong reference (nil: none).
@(private = "file")
map_finish_release :: proc(
	shared: ^Map_Shared,
	session: ^Session_Shared,
	reply: Reply(struct {}),
	force: bool,
	keep_graphics: bool,
) {
	resolver := reply_into_resolver(reply, nil, shared.runtime.arc.allocator)
	if session == nil {
		map_shared_remove(shared, resolver)
		return
	}
	defer support.arc_release(session)
	unmatched: Maybe(Resolver(struct {})) = resolver
	if sync.guard(&shared.target_mutex) {
		if held, ok := &shared.target.?; ok && held.claimed && held.session.id == session.id {
			// Nothing else holds a removal of a map that this call closed.
			held.removal, unmatched = resolver, nil
		}
	}
	if unmatched != nil {
		// The session finished detaching while `on_retiring` ran.
		map_shared_remove(shared, unmatched)
		return
	}
	session_shared_finish_release_for_map(session, nil, force, keep_graphics)
}

// Takes ownership of `reply` on every path. `on_retiring` gets `data` and runs
// at most once, on this thread; nil: none.
@(private = "file")
map_begin_release :: proc(
	self: ^Map,
	force: bool,
	keep_graphics: bool,
	reply: Reply(struct {}),
	on_retiring: proc(target: Maybe(u64), data: rawptr) = nil,
	data: rawptr = nil,
) -> (
	err: mln_style.Error,
) {
	reply := reply
	// The zero value, once the release was accepted.
	defer reply_destroy(&reply)
	shared := self.handle.shared
	active: ^Session_Shared
	if sync.guard(&shared.target_mutex) {
		if map_shared_is_released(shared) {
			return map_shared_released()
		}
		if held, ok := &shared.target.?; ok && held.claimed {
			session_shared_reserve_for_map_release(held.session, !force, keep_graphics) or_return
			map_shared_close(shared) or_return
			active = support.arc_clone(held.session)
		} else {
			map_shared_close(shared) or_return
		}
	}
	// Notify outside `target_mutex` so the hook can inspect the `Map` without
	// deadlocking, and before publishing `held.removal` / queuing removal
	// so teardown cannot resolve `reply` before `on_retiring` returns.
	retiring_id: Maybe(u64)
	if active != nil {
		retiring_id = u64(active.id)
	}
	accepted := reply
	reply = {}
	if on_retiring != nil {
		on_retiring(retiring_id, data)
	}
	map_finish_release(shared, active, accepted, force, keep_graphics)
	return nil
}

// Sets the map's size and scale factor. When a render target is attached,
// resizes both the map and the target in lockstep; otherwise updates the
// logical map. Fails with
// `mln_style.Error_Kind.Invalid_Argument` for an
// empty size, invalid scale factor or physical size overflow, and with
// `.Unsupported` for a borrowed
// texture ring (which `map_set_ring` resizes).
map_resize :: proc(self: ^Map, extent: mln_engine.Logical_Extent, reply: Reply(Applied)) -> (err: mln_style.Error) {
	target, attached := map_shared_resize_unattached_or_target(self.handle.shared, extent, reply) or_return
	if !attached {
		return nil
	}
	defer support.arc_release(target.session)
	return map_resize_target(target.session, extent, target.reply)
}

// Renders a new frame of a continuous map, even when nothing changed.
// Fails with `mln_style.Error_Kind.Invalid_State` for a
// static or tile map, which renders only still images.
map_request_repaint :: proc(self: ^Map, reply: Reply(Applied)) -> (err: mln_style.Error) {
	if err = mln_engine.map_mode_check_repaint(map_mode(self)); err != nil {
		return reply_refuse(reply, err)
	}
	return map_command(self, reply, support.task_from_proc(proc(call: ^Map_Call(struct {})) {
			call.err = mln_engine.map_request_repaint(call.map_)
		}))
}

// Holds the map's changes back from rendering until the matching
// `map_end_command_group`, so that they show in
// the same frame. Groups nest, and the changes show when the outermost
// group ends.
map_begin_command_group :: proc(self: ^Map, reply: Reply(Applied)) -> (err: mln_style.Error) {
	return map_command(self, reply, support.task_from_proc(proc(call: ^Map_Call(struct {})) {
			mln_engine.map_begin_command_group(call.map_)
		}))
}

// Ends the group that `map_begin_command_group`
// began. Completes with `mln_style.Error_Kind.Invalid_State`
// when no group is open.
map_end_command_group :: proc(self: ^Map, reply: Reply(Applied)) -> (err: mln_style.Error) {
	return map_command(self, reply, support.task_from_proc(proc(call: ^Map_Call(struct {})) {
			call.err = mln_engine.map_end_command_group(call.map_)
		}))
}

// Begins a command group that ends when it is destroyed
// (`command_group_destroy`), or with `command_group_end`.
map_command_group :: proc(self: ^Map) -> (group: Command_Group, err: mln_style.Error) {
	map_begin_command_group(self, reply_ignore(Applied)) or_return
	return {map_ = map_clone(self)}, nil
}

// Selects the events that the map reports.
map_set_event_mask :: proc(self: ^Map, mask: Event_Mask, reply: Reply(Applied)) -> (err: mln_style.Error) {
	apply := support.task_make(mask, proc(mask: ^Event_Mask, call: ^Map_Call(struct {})) {
			map_entry_set_event_mask(call.entry, mask^)
		}, self.handle.shared.arc.allocator)
	return map_command(self, reply, apply)
}

// What `map_set_event_mask` and `map_set_settings` do with a mask on the
// runtime's thread.
@(private = "file")
map_entry_set_event_mask :: proc(entry: ^Map_Entry, mask: Event_Mask) {
	if entry.mask != mask {
		entry.mask = mask
		sync.atomic_store_explicit(&entry.published.event_mask, mask, .Seq_Cst)
		mln_engine.map_record_change(&entry.map_)
	}
}

// Rendering

// Attaches a render session, which renders the map into `target`, and
// sizes the map to the target. A map has one session at a time. The
// session takes frame demands and other work at once, and runs them
// once `reply` reports it ready.
//
// Takes ownership of `target`, `options` and `reply` on every path.
map_attach_target :: proc(
	self: ^Map,
	target: mln_engine.Map_Target,
	options: Attach_Options,
	reply: Reply(struct {}),
) -> (
	err: mln_style.Error,
) {
	return attach(self, target, options, reply)
}

// Attaches a render target as `map_attach_target` does, calling `on_claim` with
// the attachment ID and the map's claim sequence before a caller-driven
// target's driver-work wake may run.
//
// Takes ownership of `target`, `options` and `reply` on every path. `on_claim`
// gets `data` and runs at most once, on this thread.
map_attach_target_with :: proc(
	self: ^Map,
	target: mln_engine.Map_Target,
	options: Attach_Options,
	reply: Reply(struct {}),
	on_claim: proc(id, claim_order: u64, data: ^$D),
	data: ^D,
) -> (
	err: mln_style.Error,
) {
	return attach(self, target, options, reply, (proc(id, claim_order: u64, data: rawptr))(on_claim), data)
}

// Renders a still image of a static or tile map, once every resource
// that it needs has loaded. The map's attached render target draws it,
// and `map_read_texture` reads its pixels once `reply`
// reports success.
map_request_still_image :: proc(self: ^Map, reply: Reply(struct {})) -> (err: mln_style.Error) {
	if err = mln_engine.map_mode_check_still_image(map_mode(self)); err != nil {
		return reply_refuse(reply, err)
	}
	Request :: struct {
		resolver: Resolver(struct {}), // Owned; zero once the entry took it.
		err:      mln_style.Error, // In temp memory; nil: a success.
	}
	command := support.task_from_proc(
	proc(command: Map_Command(struct {})) {
		core, outbox, id := command.core, command.outbox, command.map_id
		request := Request {
			resolver = command.resolver,
		}
		if !mln_style.sorted_map_contains_key(&core.maps, id) {
			outbox_resolve(outbox, request.resolver, missing_map())
			return
		}
		// Once the resolver is taken, this does nothing.
		defer resolver_destroy(&request.resolver)
		apply_command(core, id, command.sequence, outbox, proc(entry: ^Map_Entry, _: ^Outbox, request: ^Request) {
				if err := mln_engine.map_request_still_image(&entry.map_); err != nil {
					request.err = still_image_error(err)
					return
				}
				if previous, ok := &entry.pending_still.?; ok {
					resolver_destroy(previous)
				}
				entry.pending_still = request.resolver
				request.resolver = {}
			}, proc(_: ^Map_Entry, _: Applied, outbox: ^Outbox, request: ^Request) {
				if request.err != nil {
					resolver := request.resolver
					request.resolver = {}
					outbox_resolve(outbox, resolver, request.err)
				}
			}, &request)
	},
	)
	return map_post(self, reply, command, nil)
}

// Whether the map was released or disposed.
@(private, require_results)
map_is_released :: proc(self: ^Map) -> bool {
	return map_shared_is_released(self.handle.shared)
}

// The map's scale factor: device pixels per logical pixel. It is the
// pixel ratio of the map's options until `map_resize` sets
// another.
@(require_results)
map_scale_factor :: proc(self: ^Map) -> f64 {
	return transmute(f64)sync.atomic_load_explicit(&self.handle.shared.scale_factor, .Seq_Cst)
}

// The renderer factory for targets attached to this map, carrying its
// runtime's shared caches, registry, pool, and this map's local-glyph
// configuration. Free it with `mln_engine.renderer_factory_destroy`.
@(private, require_results)
map_renderer_factory :: proc(self: ^Map) -> mln_engine.Renderer_Factory {
	shared := self.handle.shared
	local_glyphs := mln_engine.map_local_glyphs_for(shared.system_fonts, shared.local_ideographs, shared.arc.allocator)
	with_glyphs := mln_engine.renderer_factory_with_local_glyphs(&shared.runtime.renderer_factory, local_glyphs)
	defer mln_engine.renderer_factory_destroy(&with_glyphs)
	return mln_engine.renderer_factory_with_text_language(&with_glyphs, support.arc_clone(shared.text_language))
}

// What the map parses its style against, its renderer draws and its
// tile workers lay out: its runtime's `runtime_registry`. Borrowed: valid while
// the handle lives; a keeper retains it.
@(require_results)
map_registry :: proc(self: ^Map) -> ^mln_engine.Registry {
	return self.handle.shared.runtime.renderer_factory.registry
}

// Feature state

// Takes ownership of `state`, whose memory comes from `allocator`, on every
// path. Borrows `selector` and copies it.
map_set_feature_state :: proc(
	self: ^Map,
	selector: ^mln_engine.Feature_State_Selector,
	state: mln_engine.Feature_State,
	reply: Reply(Applied),
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		selector:  mln_engine.Feature_State_Selector, // Owned.
		state:     mln_engine.Feature_State, // Owned.
		allocator: runtime.Allocator, // `selector`'s.
	}
	if _, err = mln_engine.feature_state_selector_key(selector, true, context.temp_allocator); err != nil {
		err = reply_refuse(reply, err)
		state := state
		mln_style.sorted_map_destroy(&state)
		return err
	}
	own := self.handle.shared.arc.allocator
	captures := Captures{mln_engine.feature_state_selector_clone(selector, own), state, own}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				state := c_.state
				c_.state = {}
				_, call.err = mln_engine.map_set_feature_state(call.map_, &c_.selector, state)
			}, proc(c_: ^Captures) {
				mln_engine.feature_state_selector_destroy(&c_.selector, c_.allocator)
				mln_style.sorted_map_destroy(&c_.state)
			}, own))
}

// The state of the feature that `selector` names, empty when it has
// none. Fails with `mln_style.Error_Kind.Invalid_Argument`
// for a selector without a feature. Borrows `selector` and copies it.
map_feature_state :: proc(
	self: ^Map,
	selector: ^mln_engine.Feature_State_Selector,
	reply: Reply(mln_engine.Feature_State),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		selector:  mln_engine.Feature_State_Selector, // Owned.
		allocator: runtime.Allocator, // `selector`'s.
	}
	if _, err = mln_engine.feature_state_selector_key(selector, true, context.temp_allocator); err != nil {
		return reply_refuse(reply, err)
	}
	allocator := self.handle.shared.arc.allocator
	captures := Captures{mln_engine.feature_state_selector_clone(selector, allocator), allocator}
	return map_query(
		self,
		reply,
		support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(mln_engine.Feature_State)) {
				call.value, call.err = mln_engine.map_feature_state(call.map_, &c_.selector)
			}, proc(c_: ^Captures) {
				mln_engine.feature_state_selector_destroy(&c_.selector, c_.allocator)
			}, allocator),
		proc(state: ^mln_engine.Feature_State) {
			mln_style.sorted_map_destroy(state)
		},
	)
}

// Removes the state that `selector` selects: one key of a feature, all
// of a feature's state, or that of every feature in a source layer.
// Fails with `mln_style.Error_Kind.Invalid_Argument`
// for a state key without a feature. Borrows `selector` and copies it.
map_remove_feature_state :: proc(
	self: ^Map,
	selector: ^mln_engine.Feature_State_Selector,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		selector:  mln_engine.Feature_State_Selector, // Owned.
		allocator: runtime.Allocator, // `selector`'s.
	}
	if _, err = mln_engine.feature_state_selector_key(selector, false, context.temp_allocator); err != nil {
		return reply_refuse(reply, err)
	}
	allocator := self.handle.shared.arc.allocator
	captures := Captures{mln_engine.feature_state_selector_clone(selector, allocator), allocator}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				_, call.err = mln_engine.map_remove_feature_state(call.map_, &c_.selector)
			}, proc(c_: ^Captures) {
				mln_engine.feature_state_selector_destroy(&c_.selector, c_.allocator)
			}, allocator))
}

// Style

// Loads the map's style from `url`.
map_set_style_url :: proc(self: ^Map, url: string, reply: Reply(Applied)) -> (err: mln_style.Error) {
	if url == "" {
		return reply_refuse(reply, mln_style.error_invalid_argument("style URL must not be empty"))
	}
	return map_load_style(self, Style_Load_Url(strings.clone(url, self.handle.shared.arc.allocator)), reply)
}

// Loads the map's style from JSON text.
map_set_style_json :: proc(self: ^Map, json_: string, reply: Reply(Applied)) -> (err: mln_style.Error) {
	if json_ == "" {
		return reply_refuse(reply, mln_style.error_invalid_argument("style JSON must not be empty"))
	}
	return map_load_style(self, Style_Load_Json(strings.clone(json_, self.handle.shared.arc.allocator)), reply)
}

// Takes ownership of `load`, whose text comes from the runtime's allocator, and
// of `reply` on every path.
@(private = "file")
map_load_style :: proc(self: ^Map, load: Style_Load, reply: Reply(Applied)) -> (err: mln_style.Error) {
	Captures :: struct {
		load:      Style_Load, // Owned.
		allocator: runtime.Allocator, // `load`'s.
	}
	allocator := self.handle.shared.arc.allocator
	command := support.task_make(Captures{load, allocator}, proc(c_: ^Captures, command: Map_Command(Applied)) {
			load := c_.load
			c_.load = {}
			load_style(command.core, command.map_id, command.sequence, load, command.resolver, command.outbox)
		}, proc(c_: ^Captures) {
			style_load_destroy(&c_.load, c_.allocator)
		}, allocator)
	return map_post(self, reply, command, nil)
}

// The JSON of the style that the map loaded, without the changes made
// since.
map_loaded_style_json :: proc(self: ^Map, reply: Reply(string)) -> (err: mln_style.Error) {
	return map_query(self, reply, support.task_from_proc(proc(call: ^Map_Call(string)) {
			call.value = strings.clone(mln_style.style_json(&call.map_.style.style))
		}), result_text_destroy)
}

// The URL of the map's style, or nil for a style loaded from JSON.
map_style_url :: proc(self: ^Map, reply: Reply(Maybe(string))) -> (err: mln_style.Error) {
	return map_query(self, reply, support.task_from_proc(proc(call: ^Map_Call(Maybe(string))) {
			if url := call.map_.loader.url.? or_else ""; url != "" {
				call.value = strings.clone(url)
			}
		}), result_maybe_text_destroy)
}

// Adds a source to the style from its JSON. See
// `mln_engine.map_add_source_json` for the errors.
map_add_style_source_json :: proc(
	self: ^Map,
	source_id: string,
	json_: string,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {source_id, json_, ""})
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_add_style_source_json(call.map_, c_.texts[0], c_.texts[1])
			}, command_texts_destroy, texts.allocator))
}

// Removes a source from the style.
map_remove_style_source :: proc(self: ^Map, source_id: string, reply: Reply(Applied)) -> (err: mln_style.Error) {
	texts := command_texts_make(self, {source_id, "", ""})
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_remove_style_source(call.map_, c_.texts[0])
			}, command_texts_destroy, texts.allocator))
}

// Adds a layer to the style from its JSON, below `before_layer_id` or
// above every layer (nil).
map_add_style_layer_json :: proc(
	self: ^Map,
	json_: string,
	before_layer_id: Maybe(string),
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {json_, "", ""}, before_layer_id)
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_add_style_layer_json(call.map_, c_.texts[0], c_.before)
			}, command_texts_destroy, texts.allocator))
}

// Adds `layer` to the style, below `before_layer_id` or above every
// layer (nil). Takes ownership of `layer` on every path.
map_add_style_layer :: proc(
	self: ^Map,
	layer: mln_style.Layer,
	before_layer_id: Maybe(string),
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		layer: mln_style.Layer, // Owned.
		texts: Command_Texts, // Owned.
	}
	captures := Captures{layer, command_texts_make(self, {}, before_layer_id)}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				layer := c_.layer
				c_.layer = {}
				call.err = mln_engine.map_add_style_layer(call.map_, layer, c_.texts.before)
			}, proc(c_: ^Captures) {
				mln_style.layer_destroy(&c_.layer)
				command_texts_destroy(&c_.texts)
			}, captures.texts.allocator))
}

// Removes a layer from the style.
map_remove_style_layer :: proc(self: ^Map, layer_id: string, reply: Reply(Applied)) -> (err: mln_style.Error) {
	texts := command_texts_make(self, {layer_id, "", ""})
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_remove_style_layer(call.map_, c_.texts[0])
			}, command_texts_destroy, texts.allocator))
}

// A layer of the style as JSON, or nil when the style has no such
// layer.
map_style_layer_json :: proc(self: ^Map, layer_id: string, reply: Reply(Maybe(string))) -> (err: mln_style.Error) {
	texts := command_texts_make(self, {layer_id, "", ""})
	return map_query(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(Maybe(string))) {
				if json, ok := mln_style.style_layer_json(&call.map_.style.style, c_.texts[0]); ok {
					call.value = json
				}
			}, command_texts_destroy, texts.allocator), result_maybe_text_destroy)
}

// Sets a property of a layer to a JSON value.
map_set_style_layer_property :: proc(
	self: ^Map,
	layer_id: string,
	name: string,
	json_: string,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {layer_id, name, json_})
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_set_style_layer_property(call.map_, c_.texts[0], c_.texts[1], c_.texts[2])
			}, command_texts_destroy, texts.allocator))
}

// A property of a layer as JSON, or nil when the layer doesn't set it.
map_style_layer_property :: proc(
	self: ^Map,
	layer_id: string,
	name: string,
	reply: Reply(Maybe(string)),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {layer_id, name, ""})
	return map_query(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(Maybe(string))) {
				call.value, call.err = mln_style.style_layer_property_json(
					&call.map_.style.style,
					c_.texts[0],
					c_.texts[1],
				)
			}, command_texts_destroy, texts.allocator), result_maybe_text_destroy)
}

// Sets a root property of the style to a JSON value, without reloading.
map_set_style_root_property :: proc(
	self: ^Map,
	name: string,
	json_: string,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {name, json_, ""})
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_set_style_root_property(call.map_, c_.texts[0], c_.texts[1])
			}, command_texts_destroy, texts.allocator))
}

// A root property of the style as JSON, or nil when neither the
// style nor the map sets it.
map_style_root_property :: proc(self: ^Map, name: string, reply: Reply(Maybe(string))) -> (err: mln_style.Error) {
	texts := command_texts_make(self, {name, "", ""})
	return map_query(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(Maybe(string))) {
				call.value, call.err = mln_engine.map_style_root_property(call.map_, c_.texts[0])
			}, command_texts_destroy, texts.allocator), result_maybe_text_destroy)
}

// Camera

// A failed camera command ends its transition as cancelled.
//
// Takes ownership of `reply`, `end` and `apply` on every path.
@(private = "file")
map_camera_command :: proc(
	self: ^Map,
	reply: Reply(Applied),
	end: Maybe(Reply(mln_engine.Transition_End)),
	apply: support.Task(^Map_Call(mln_engine.Camera_Command_Id)),
) -> (
	err: mln_style.Error,
) {
	End :: mln_engine.Transition_End
	Captures :: struct {
		id:       Map_Id,
		sequence: u64,
		apply:    support.Task(^Map_Call(mln_engine.Camera_Command_Id)), // Owned.
		end:      Maybe(Resolver(End)), // Owned.
		resolver: Resolver(Applied), // Owned.
	}
	shared := self.handle.shared
	allocator := shared.arc.allocator
	sequence, refused := map_shared_begin_command(shared)
	if refused != nil {
		refused = reply_refuse(reply, refused)
		if end, ok := end.?; ok {
			refused = reply_refuse(end, refused)
		}
		apply := apply
		support.task_discard(&apply)
		return refused
	}
	captures := Captures {
		id       = shared.id,
		sequence = sequence,
		apply    = apply,
		resolver = reply_into_resolver(reply, nil, allocator),
	}
	if end, ok := end.?; ok {
		captures.end = reply_into_resolver(end, nil, allocator)
	}
	task := support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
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
				proc(call: ^Map_Call(struct {}), c_: ^Captures) {
					command := Map_Call(mln_engine.Camera_Command_Id) {
						map_   = call.map_,
						entry  = call.entry,
						outbox = call.outbox,
					}
					support.task_run(&c_.apply, &command)
					call.err = command.err
					end, has_end := c_.end.?
					c_.end = nil
					if !has_end {
						return
					}
					if call.err != nil {
						generation := call.map_.generation
						outbox_resolve(call.outbox, end, End{.Cancelled, generation})
						return
					}
					if replaced, ok := &call.entry.camera_commands[command.value]; ok {
						resolver_destroy(replaced)
					}
					call.entry.camera_commands[command.value] = end
				},
				c_,
			)
		}, proc(c_: ^Captures) {
			support.task_discard(&c_.apply)
			if end, ok := &c_.end.?; ok {
				resolver_destroy(end)
			}
			resolver_destroy(&c_.resolver)
		}, allocator)
	mln_engine.post_effect_finish(map_shared_end_command(shared, task))
	return nil
}

// What the tasks of `map_apply_camera_delta` and `map_apply_camera_delta_then`
// do.
@(private = "file")
map_camera_command_apply_delta :: proc(
	call: ^Map_Call(mln_engine.Camera_Command_Id),
	delta: ^mln_engine.Camera_Delta,
) {
	command, err := mln_engine.map_apply_camera_delta(call.map_, delta)
	if err != .None {
		message := strings.builder_make(context.temp_allocator)
		mln_engine.camera_error_format(&message, err)
		call.err = mln_style.error_invalid_argument(strings.to_string(message))
		return
	}
	call.value = command
}

// What the tasks of `map_fit_camera` and `map_fit_camera_then` capture.
@(private = "file")
Map_Fit_Camera_Captures :: struct {
	area:   mln_engine.Camera_Fit_Area, // Owned.
	update: mln_engine.Camera_Fit_Update,
}

// Moves the camera to absolute values, by a jump, an ease or a flight.
map_update_camera :: proc(
	self: ^Map,
	update: mln_engine.Camera_Update,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_camera_command(
		self,
		reply,
		nil,
		support.task_make(
			update,
			proc(update: ^mln_engine.Camera_Update, call: ^Map_Call(mln_engine.Camera_Command_Id)) {
				call.value = mln_engine.map_update_camera(call.map_, update)
			},
			self.handle.shared.arc.allocator,
		),
	)
}

// Moves the camera as `map_update_camera` does, and
// calls `on_end` with how the change ended on the runtime's thread.
//
// Takes ownership of `on_end` and `reply` on every path.
map_update_camera_then :: proc(
	self: ^Map,
	update: mln_engine.Camera_Update,
	on_end: support.Task(Reply_Result(mln_engine.Transition_End)),
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_camera_command(
		self,
		reply,
		reply_callback(on_end),
		support.task_make(
			update,
			proc(update: ^mln_engine.Camera_Update, call: ^Map_Call(mln_engine.Camera_Command_Id)) {
				call.value = mln_engine.map_update_camera(call.map_, update)
			},
			self.handle.shared.arc.allocator,
		),
	)
}

// Moves the camera relative to where it is, as a gesture does.
map_apply_camera_delta :: proc(
	self: ^Map,
	delta: mln_engine.Camera_Delta,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_camera_command(
		self,
		reply,
		nil,
		support.task_make(delta, proc(delta: ^mln_engine.Camera_Delta, call: ^Map_Call(mln_engine.Camera_Command_Id)) {
				map_camera_command_apply_delta(call, delta)
			}, self.handle.shared.arc.allocator),
	)
}

// Applies `delta` as `map_apply_camera_delta`
// does, and calls `on_end` with how the change ended.
//
// Takes ownership of `on_end` and `reply` on every path.
map_apply_camera_delta_then :: proc(
	self: ^Map,
	delta: mln_engine.Camera_Delta,
	on_end: support.Task(Reply_Result(mln_engine.Transition_End)),
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_camera_command(
		self,
		reply,
		reply_callback(on_end),
		support.task_make(delta, proc(delta: ^mln_engine.Camera_Delta, call: ^Map_Call(mln_engine.Camera_Command_Id)) {
				map_camera_command_apply_delta(call, delta)
			}, self.handle.shared.arc.allocator),
	)
}

// The camera that fits `area` in the map's view, after the commands
// sent before. Takes ownership of `area` on every path.
map_camera_for :: proc(
	self: ^Map,
	area: mln_engine.Camera_Fit_Area,
	options: mln_engine.Camera_Fit_Options,
	reply: Reply(mln_engine.Camera_Options),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		area:    mln_engine.Camera_Fit_Area, // Owned.
		options: mln_engine.Camera_Fit_Options,
	}
	read := support.task_make(
		Captures{area, options},
		proc(c_: ^Captures, call: ^Map_Call(mln_engine.Camera_Options)) {
			call.value, call.err = mln_engine.map_camera_for(call.map_, &c_.area, &c_.options)
		},
		proc(c_: ^Captures) {
			mln_engine.camera_fit_area_destroy(&c_.area)
		},
		self.handle.shared.arc.allocator,
	)
	return map_query(self, reply, read, nil)
}

// Moves the camera to the one that `map_camera_for`
// finds once the commands sent before have run. Takes ownership of `area` on
// every path.
map_fit_camera :: proc(
	self: ^Map,
	area: mln_engine.Camera_Fit_Area,
	update: ^mln_engine.Camera_Fit_Update,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_camera_command(
		self,
		reply,
		nil,
		support.task_make(
			Map_Fit_Camera_Captures{area, update^},
			proc(c_: ^Map_Fit_Camera_Captures, call: ^Map_Call(mln_engine.Camera_Command_Id)) {
				call.value, call.err = mln_engine.map_fit_camera(call.map_, &c_.area, &c_.update)
			},
			proc(c_: ^Map_Fit_Camera_Captures) {
				mln_engine.camera_fit_area_destroy(&c_.area)
			},
			self.handle.shared.arc.allocator,
		),
	)
}

// Fits the camera as `map_fit_camera` does, and calls
// `on_end` with how the change ended.
//
// Takes ownership of `area`, `on_end` and `reply` on every path.
map_fit_camera_then :: proc(
	self: ^Map,
	area: mln_engine.Camera_Fit_Area,
	update: ^mln_engine.Camera_Fit_Update,
	on_end: support.Task(Reply_Result(mln_engine.Transition_End)),
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_camera_command(
		self,
		reply,
		reply_callback(on_end),
		support.task_make(
			Map_Fit_Camera_Captures{area, update^},
			proc(c_: ^Map_Fit_Camera_Captures, call: ^Map_Call(mln_engine.Camera_Command_Id)) {
				call.value, call.err = mln_engine.map_fit_camera(call.map_, &c_.area, &c_.update)
			},
			proc(c_: ^Map_Fit_Camera_Captures) {
				mln_engine.camera_fit_area_destroy(&c_.area)
			},
			self.handle.shared.arc.allocator,
		),
	)
}

// Stops every camera animation.
map_cancel_camera_transitions :: proc(self: ^Map, reply: Reply(Applied)) -> (err: mln_style.Error) {
	return map_command(self, reply, support.task_from_proc(proc(call: ^Map_Call(struct {})) {
			mln_engine.map_cancel_transitions(call.map_)
		}))
}

// Stops the camera animations whose transition ID is `transition_id`.
map_cancel_camera_transitions_with_id :: proc(
	self: ^Map,
	transition_id: u64,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_command(
		self,
		reply,
		support.task_make(transition_id, proc(transition_id: ^u64, call: ^Map_Call(struct {})) {
				mln_engine.map_cancel_transitions_with_id(call.map_, transition_id^)
			}, self.handle.shared.arc.allocator),
	)
}

// The camera after the commands sent before.
map_camera :: proc(self: ^Map, reply: Reply(Camera_Query)) -> (err: mln_style.Error) {
	return map_send(
		self,
		reply,
		support.Task(^Map_Call(struct {})){},
		proc(_: struct{}, entry: ^Map_Entry) -> Camera_Query {
			return {generation = entry.map_.generation, camera = mln_engine.map_camera(&entry.map_)}
		},
		nil,
		nil,
	)
}

// The area that `camera` would show, with the fields that `camera`
// leaves out from the map's camera.
map_lat_lng_bounds_for_camera :: proc(
	self: ^Map,
	camera: mln_engine.Camera_Options,
	reply: Reply(mln_style.Lat_Lng_Bounds),
) -> (
	err: mln_style.Error,
) {
	read := support.task_make(
		camera,
		proc(camera: ^mln_engine.Camera_Options, call: ^Map_Call(mln_style.Lat_Lng_Bounds)) {
			call.value, call.err = mln_engine.map_lat_lng_bounds_for_camera_unwrapped(call.map_, camera)
		},
		self.handle.shared.arc.allocator,
	)
	return map_query(self, reply, read, nil)
}

// Sets the limits on the camera. Borrows `settings` and copies it.
map_set_camera_settings :: proc(
	self: ^Map,
	settings: ^mln_engine.Camera_Settings_Options,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	allocator := self.handle.shared.arc.allocator
	apply := support.task_make(
		mln_engine.camera_settings_options_clone(settings, allocator),
		proc(settings: ^mln_engine.Camera_Settings_Options, call: ^Map_Call(struct {})) {
			call.err = mln_engine.map_set_camera_settings(call.map_, settings)
		},
		proc(settings: ^mln_engine.Camera_Settings_Options) {
			mln_engine.camera_settings_options_destroy(settings)
		},
		allocator,
	)
	return map_command(self, reply, apply)
}

// Sets the camera's position and orientation in three dimensions.
map_set_free_camera_options :: proc(
	self: ^Map,
	camera: mln_engine.Free_Camera_Options,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_command(
		self,
		reply,
		support.task_make(camera, proc(camera: ^mln_engine.Free_Camera_Options, call: ^Map_Call(struct {})) {
				mln_engine.map_set_free_camera_options(call.map_, camera)
			}, self.handle.shared.arc.allocator),
	)
}

// Sets how the map orients and constrains its view.
map_set_viewport_options :: proc(
	self: ^Map,
	options: mln_engine.Viewport_Options,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_command(
		self,
		reply,
		support.task_make(options, proc(options: ^mln_engine.Viewport_Options, call: ^Map_Call(struct {})) {
				mln_engine.map_set_viewport_options(call.map_, options)
			}, self.handle.shared.arc.allocator),
	)
}

// Sets how the map picks the tiles to load.
map_set_tile_options :: proc(
	self: ^Map,
	options: mln_engine.Tile_Options,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_command(
		self,
		reply,
		support.task_make(options, proc(options: ^mln_engine.Tile_Options, call: ^Map_Call(struct {})) {
				mln_engine.map_set_tile_options(call.map_, options)
			}, self.handle.shared.arc.allocator),
	)
}

// Changes the settings that `settings` sets, in one command. Borrows
// `settings` and copies it.
map_set_settings :: proc(self: ^Map, settings: ^Map_Settings, reply: Reply(Applied)) -> (err: mln_style.Error) {
	allocator := self.handle.shared.arc.allocator
	apply := support.task_make(
		Map_Settings{mln_engine.map_map_settings_clone(&settings.map_, allocator), settings.event_mask},
		proc(settings: ^Map_Settings, call: ^Map_Call(struct {})) {
			call.err = mln_engine.map_apply_settings(&call.entry.map_, &settings.map_)
			if call.err != nil {
				return
			}
			if mask, ok := settings.event_mask.?; ok {
				map_entry_set_event_mask(call.entry, mask)
			}
		},
		proc(settings: ^Map_Settings) {
			mln_engine.map_map_settings_destroy(&settings.map_)
		},
		allocator,
	)
	return map_command(self, reply, apply)
}

// The settings that `map_set_settings` changes. Each nil, and each member of
// the options that is nil, keeps the map's current setting.
//
// Copy `map_` with `mln_engine.map_map_settings_clone`, and free it with
// `mln_engine.map_map_settings_destroy`.
Map_Settings :: struct {
	map_:       mln_engine.Map_Map_Settings `debug:"map"`, // Owned.
	// The events that the map reports.
	event_mask: Maybe(Event_Mask),
}

// A command group of a map. It ends with `command_group_end`, or when it is
// destroyed.
Command_Group :: struct {
	map_: Maybe(Map) `debug:"map"`, // Owned; nil once the group ended.
}

// Ends the group, as `map_end_command_group` does. Takes ownership of `self`
// and `reply` on every path.
command_group_end :: proc(self: Command_Group, reply: Reply(Applied)) -> (err: mln_style.Error) {
	self := self
	if map_, ok := &self.map_.?; ok {
		defer map_destroy(map_)
		return map_end_command_group(map_, reply)
	}
	return reply_refuse(reply, mln_style.error_invalid_state("the group ended already"))
}

// Ends the group unless it ended, then destroys the map's handle.
command_group_destroy :: proc(self: ^Command_Group) {
	if map_, ok := &self.map_.?; ok {
		_ = map_end_command_group(map_, reply_ignore(Applied))
		map_destroy(map_)
	}
	self^ = {}
}
