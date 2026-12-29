package mln_engine

import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"

// The map's latest update for the renderer that draws it.
//
// The map publishes an `Update_Parameters` after each change that a frame
// shows, and a renderer, on the map's thread or another, draws the latest
// one it finds. An update replaces the one before it, whether or not a
// renderer drew that one, and the slot keeps the latest while no renderer
// reads it.
//
// A command group holds the updates back: while one is open, what the map
// publishes waits, and the latest of it shows when the outermost group ends.
// A hold, which the map's owner sets apart from the groups, does the same.

// An update that a slot published.
//
// Free one with `update_destroy`.
Update :: struct {
	// Counts the updates that the slot published, this one included.
	generation: u64,
	parameters: ^Update_Parameters, // Strong.
}

update_destroy :: proc(self: ^Update) {
	support.arc_release(self.parameters)
	self^ = {}
}

@(private = "file")
State :: struct {
	generation:    u64,
	// May be nil.
	latest:        ^Update_Parameters, // Strong.
	// The latest update published while a group or the hold was open. May be
	// nil.
	held:          ^Update_Parameters, // Strong.
	// A request can outlive its update or end without publishing another. 0 for
	// none.
	pending_still: Still_Image_Id,
	group_depth:   u32,
	hold:          bool,
	closed:        bool,
}

@(private = "file")
state_destroy :: proc(self: ^State) {
	support.arc_release(self.latest)
	support.arc_release(self.held)
	self^ = {}
}

// A reader's waker, of `Shared.wakers`.
@(private = "file")
Shared_Waker :: struct {
	reader_id: u64, // The reader's id.
	waker:     ^Event_Queue_Waker, // Strong.
}

// Crosses threads.
@(private = "file")
Shared :: struct {
	using arc:    support.Arc,
	state_mutex:  sync.Mutex,
	state:        State, // guarded by state_mutex. Owned.
	wakers_mutex: sync.Mutex,
	// The readers' wakers, by reader.
	wakers:       [dynamic]Shared_Waker, // guarded by wakers_mutex. Owned.
	next_reader:  u64, // atomic
}

@(private = "file")
shared_destroy :: proc(self: ^Shared) {
	state_destroy(&self.state)
	for waker in self.wakers {
		support.arc_release(waker.waker)
	}
	delete(self.wakers)
}

@(private = "file", require_results)
shared_reader :: proc(self: ^Shared) -> Update_Reader {
	return {shared = support.arc_clone(self), id = sync.atomic_add_explicit(&self.next_reader, 1, .Relaxed)}
}

// The latest update; `ok` is false if none was published or the map is gone.
@(private = "file", require_results)
shared_latest :: proc(self: ^Shared) -> (update: Update, ok: bool) {
	sync.guard(&self.state_mutex)
	parameters := support.arc_clone(self.state.latest)
	if parameters == nil {
		return
	}
	return {generation = self.state.generation, parameters = parameters}, true
}

// Runs the wakers, with nothing locked.
@(private = "file")
shared_wake :: proc(self: ^Shared) {
	sync.mutex_lock(&self.wakers_mutex)
	wakers := make([dynamic]^Event_Queue_Waker, 0, len(self.wakers), self.arc.allocator)
	defer delete(wakers)
	for waker in self.wakers {
		append(&wakers, support.arc_clone(waker.waker))
	}
	sync.mutex_unlock(&self.wakers_mutex)
	for waker in wakers {
		waker.closure.call(waker.closure.env)
		support.arc_release(waker)
	}
}

// The writing side, which the map owns. Destroying it closes the slot: its
// readers see no update from then on. The map and a renderer on another
// thread share the slot. Crosses threads.
//
// Made by `update_slot_make`.
Update_Slot :: struct {
	shared: ^Shared, // Strong.
}

// Returns memory from `allocator`; close and free it with
// `update_slot_destroy`.
@(private, require_results)
update_slot_make :: proc(allocator := context.allocator) -> Update_Slot {
	shared := Shared {
		wakers = make([dynamic]Shared_Waker, allocator),
	}
	return {shared = support.arc_create(shared, shared_destroy, allocator)}
}

// A reader of this slot's updates; free it with `update_reader_destroy`.
@(private, require_results)
update_slot_reader :: proc(self: ^Update_Slot) -> Update_Reader {
	return shared_reader(self.shared)
}

// Sets the request that the map waits for (0 for none).
@(private)
update_slot_set_pending_still_image :: proc(self: ^Update_Slot, request: Still_Image_Id) {
	sync.guard(&self.shared.state_mutex)
	self.shared.state.pending_still = request
}

// The request that the map waits for (0 for none).
@(private)
update_slot_pending_still_image :: proc(self: ^Update_Slot) -> Still_Image_Id {
	sync.guard(&self.shared.state_mutex)
	return self.shared.state.pending_still
}

// Makes `parameters` the latest update, or, while a group or the hold is
// open, the update that shows when the last of them ends. Takes ownership of
// `parameters`, one strong reference. The update it replaces is released with
// the slot unlocked.
@(private)
update_slot_publish :: proc(self: ^Update_Slot, parameters: ^Update_Parameters) {
	sync.mutex_lock(&self.shared.state_mutex)
	state := &self.shared.state
	if state.group_depth > 0 || state.hold {
		replaced := state.held
		state.held = parameters
		sync.mutex_unlock(&self.shared.state_mutex)
		support.arc_release(replaced)
		return
	}
	replaced := update_slot_show(state, parameters)
	sync.mutex_unlock(&self.shared.state_mutex)
	support.arc_release(replaced)
	shared_wake(self.shared)
}

// Takes ownership of `parameters`. `replaced` is the reference to the update
// shown before, if any, which the caller releases once the slot is unlocked.
// Call with `state` locked.
@(private = "file", require_results)
update_slot_show :: proc(state: ^State, parameters: ^Update_Parameters) -> (replaced: ^Update_Parameters) {
	state.generation += 1
	replaced = state.latest
	state.latest = parameters
	return replaced
}

// Counts the updates that readers could see.
@(private, require_results)
update_slot_generation :: proc(self: ^Update_Slot) -> u64 {
	sync.guard(&self.shared.state_mutex)
	return self.shared.state.generation
}

// The latest update published to the slot, if any. Free it with
// `update_destroy`.
@(private, require_results)
update_slot_latest :: proc(self: ^Update_Slot) -> (update: Update, ok: bool) {
	return shared_latest(self.shared)
}

// The generation of the update that shows what was published last: the
// current one, or while a group holds an update back, the one its end shows.
@(private, require_results)
update_slot_pending_generation :: proc(self: ^Update_Slot) -> u64 {
	sync.guard(&self.shared.state_mutex)
	state := &self.shared.state
	return state.generation + u64(state.held != nil)
}

// Opens a command group. Groups nest.
@(private)
update_slot_begin_group :: proc(self: ^Update_Slot) {
	sync.guard(&self.shared.state_mutex)
	self.shared.state.group_depth += 1
}

// Closes the innermost command group. When it was the outermost, the latest
// update published inside it shows. Fails with `.Invalid_State` when no group
// is open.
@(private)
update_slot_end_group :: proc(self: ^Update_Slot) -> mln_style.Error {
	sync.mutex_lock(&self.shared.state_mutex)
	state := &self.shared.state
	if state.group_depth == 0 {
		sync.mutex_unlock(&self.shared.state_mutex)
		return mln_style.error_invalid_state("the map has no open command group")
	}
	state.group_depth -= 1
	replaced, shown := update_slot_show_held(state)
	sync.mutex_unlock(&self.shared.state_mutex)
	support.arc_release(replaced)
	if shown {
		shared_wake(self.shared)
	}
	return nil
}

// Shows the held update once neither a group nor the hold keeps it. `replaced`
// is as `update_slot_show`'s. Call with `state` locked.
@(private = "file", require_results)
update_slot_show_held :: proc(state: ^State) -> (replaced: ^Update_Parameters, shown: bool) {
	if state.group_depth > 0 || state.hold {
		return nil, false
	}
	parameters := state.held
	if parameters == nil {
		return nil, false
	}
	state.held = nil
	return update_slot_show(state, parameters), true
}

// Holds the updates back, as a group does, until `update_slot_release`. It
// doesn't nest, and it doesn't count as a group.
@(private)
update_slot_hold :: proc(self: ^Update_Slot) {
	sync.guard(&self.shared.state_mutex)
	self.shared.state.hold = true
}

// Ends the hold: the latest update published during it shows, unless a group
// still holds it.
@(private)
update_slot_release :: proc(self: ^Update_Slot) {
	sync.mutex_lock(&self.shared.state_mutex)
	self.shared.state.hold = false
	replaced, shown := update_slot_show_held(&self.shared.state)
	sync.mutex_unlock(&self.shared.state_mutex)
	support.arc_release(replaced)
	if shown {
		shared_wake(self.shared)
	}
}

// How many command groups are open.
@(private, require_results)
update_slot_group_depth :: proc(self: ^Update_Slot) -> u32 {
	sync.guard(&self.shared.state_mutex)
	return self.shared.state.group_depth
}

// Removes GPU-backed dynamic image frames from any update currently retained in
// the slot so host textures release promptly on target detach or loss, without
// bumping generation or waking readers. What it removes is released with the
// slot unlocked, as releasing a frame may run a host release hook.
@(private)
update_slot_clear_gpu_frames :: proc(self: ^Update_Slot) {
	sync.mutex_lock(&self.shared.state_mutex)
	dropped := [2]^Update_Parameters {
		strip_gpu_frames(&self.shared.state.latest),
		strip_gpu_frames(&self.shared.state.held),
	}
	sync.mutex_unlock(&self.shared.state_mutex)
	for parameters in dropped {
		support.arc_release(parameters)
	}
}

// Where the update `slot` has GPU-backed frames, puts one without them in its
// place: `replaced` is the reference to the update that had them, else nil,
// which the caller releases once the slot is unlocked. Call with the state
// locked.
@(private = "file", require_results)
strip_gpu_frames :: proc(slot: ^^Update_Parameters) -> (replaced: ^Update_Parameters) {
	parameters := slot^
	if parameters == nil {
		return nil
	}
	has_style_gpu := has_gpu_frame(parameters.image_frames)
	has_source_gpu := has_gpu_frame(parameters.image_source_frames)
	if !has_style_gpu && !has_source_gpu {
		return nil
	}
	// Copied out of `parameters` rather than releasing frames while the slot is
	// locked, since that may run a host release hook. `parameters` keeps the
	// lists that the copy lets go of.
	next := update_parameters_clone(parameters)
	if has_style_gpu {
		support.arc_release(next.image_frames)
		next.image_frames = without_gpu_frames(parameters.image_frames)
	}
	if has_source_gpu {
		support.arc_release(next.image_source_frames)
		next.image_source_frames = without_gpu_frames(parameters.image_source_frames)
	}
	slot^ = support.arc_create(next, update_parameters_destroy, parameters.arc.allocator)
	return parameters
}

@(private = "file")
has_gpu_frame :: proc(frames: ^Shared_Image_Frames) -> bool {
	if frames == nil {
		return false
	}
	for _, frame in frames.image_frames {
		if image_frame_is_gpu(&frame.image_frame) {
			return true
		}
	}
	return false
}

// The frames of `frames` that aren't GPU-backed, shared again. A strong
// reference, from the allocator of `frames`' block.
@(private = "file", require_results)
without_gpu_frames :: proc(frames: ^Shared_Image_Frames) -> ^Shared_Image_Frames {
	allocator := frames.arc.allocator
	filtered := make(Image_Frames, allocator)
	for id, frame in frames.image_frames {
		if !image_frame_is_gpu(&frame.image_frame) {
			filtered[strings.clone(id, allocator)] = support.arc_clone(frame)
		}
	}
	return shared_image_frames_create(filtered, allocator)
}

// Closes the slot, runs the readers' wakers, then releases its updates with it
// unlocked.
update_slot_destroy :: proc(self: ^Update_Slot) {
	if self.shared == nil {
		return
	}
	sync.mutex_lock(&self.shared.state_mutex)
	state := &self.shared.state
	state.closed = true
	latest, held := state.latest, state.held
	state.pending_still, state.latest, state.held = 0, nil, nil
	sync.mutex_unlock(&self.shared.state_mutex)
	shared_wake(self.shared)
	support.arc_release(held)
	support.arc_release(latest)
	support.arc_release(self.shared)
	self^ = {}
}

// The reading side of an `Update_Slot`, for the renderer that draws the map.
// Clones read the same slot, each with a waker of its own. Free it with
// `update_reader_destroy`. Crosses threads.
Update_Reader :: struct {
	shared: ^Shared, // Strong.
	id:     u64,
}

// Another reader of the same slot, without a waker.
@(require_results)
update_reader_clone :: proc(self: ^Update_Reader) -> Update_Reader {
	return shared_reader(self.shared)
}

// Removes the reader's waker too.
update_reader_destroy :: proc(self: ^Update_Reader) {
	if self.shared == nil {
		return
	}
	update_reader_set_waker(self, nil)
	support.arc_release(self.shared)
	self^ = {}
}

// The request the map is waiting for, even if its update is held back (0 for
// none).
@(require_results)
update_reader_pending_still_image :: proc(self: ^Update_Reader) -> Still_Image_Id {
	sync.guard(&self.shared.state_mutex)
	return self.shared.state.pending_still
}

// The latest update, if the map published one and is still there. Free it
// with `update_destroy`.
@(require_results)
update_reader_latest :: proc(self: ^Update_Reader) -> (update: Update, ok: bool) {
	return shared_latest(self.shared)
}

// The generation of the latest update, or 0 before the first.
@(require_results)
update_reader_generation :: proc(self: ^Update_Reader) -> u64 {
	sync.guard(&self.shared.state_mutex)
	return self.shared.state.generation
}

// Whether the map that published to the slot is gone.
@(require_results)
update_reader_is_closed :: proc(self: ^Update_Reader) -> bool {
	sync.guard(&self.shared.state_mutex)
	return self.shared.state.closed
}

// Sets the waker that runs when an update shows or the slot closes, until the
// reader is destroyed (nil removes it). It runs on the map's thread, with the
// slot unlocked, and schedules the reader's work rather than drawing there.
// Takes ownership of `waker`, one strong reference.
update_reader_set_waker :: proc(self: ^Update_Reader, waker: ^Event_Queue_Waker) {
	previous: ^Event_Queue_Waker
	sync.mutex_lock(&self.shared.wakers_mutex)
	wakers := &self.shared.wakers
	for entry, i in wakers {
		// A reader has at most one waker.
		if entry.reader_id == self.id {
			previous = entry.waker
			ordered_remove(wakers, i)
			break
		}
	}
	if waker != nil {
		append(wakers, Shared_Waker{reader_id = self.id, waker = waker})
	}
	sync.mutex_unlock(&self.shared.wakers_mutex)
	support.arc_release(previous)
}

// Whether both read the same slot.
@(require_results)
update_reader_ptr_eq :: proc(self, other: ^Update_Reader) -> bool {
	return self.shared == other.shared
}
