package mln_engine

import "core:fmt"
import "core:strings"
import "core:sync"
import "mln:support"

// Where a player's frames wait for the renderers that draw them.

// The newest frame of one video source, and how its player fares.
//
// A player pushes frames through its `Frame_Sink`; each replaces the one
// before, which renderers that didn't draw it skip. Renderers read the
// newest frame, which stays in the slot, so a renderer made later still
// draws a paused video. The slot's waker runs on the player's thread for
// each frame and failure, to ask the map for a new frame.
//
// Always behind an Arc, whose `arc.allocator` what the slot holds also comes
// from, on whichever thread sends it: make one with `frame_slot_create`, share
// it with `support.arc_clone` and `support.arc_release`. Crosses threads.
Frame_Slot :: struct {
	using arc:          support.Arc,
	state_mutex:        sync.Mutex,
	state:              State, // guarded by state_mutex. Owned.
	waker_mutex:        sync.Mutex,
	waker:              ^Event_Queue_Waker, // guarded by waker_mutex. Strong; nil for none.
	gpu_frames_refused: bool, // atomic
}

@(private = "file")
State :: struct {
	frame:      ^Video_Frame, // Strong; nil for none.
	// Counts the frames pushed.
	generation: u64,
	failure:    Maybe(string), // Owned.
	// What runs once a renderer refuses the GPU frames.
	on_refused: [dynamic]Refusal_Callback, // Owned.
}

// A call takes ownership of the sink.
@(private = "file")
Refusal_Callback :: support.Task(Frame_Sink)

// `allocator` is the slot's, which the failure came from.
@(private = "file")
state_destroy :: proc(self: ^State, allocator := context.allocator) {
	support.arc_release(self.frame)
	if failure, ok := self.failure.?; ok {
		delete(failure, allocator)
	}
	for &run in self.on_refused {
		support.task_discard(&run)
	}
	delete(self.on_refused)
	self^ = {}
}

frame_slot_destroy :: proc(self: ^Frame_Slot) {
	state_destroy(&self.state, self.allocator)
	support.arc_release(self.waker)
}

// Writes `FrameSlot { generation: 2, failure: None, .. }`.
frame_slot_debug_format :: proc(b: ^strings.Builder, self: ^Frame_Slot) {
	sync.guard(&self.state_mutex)
	fmt.sbprintf(b, "FrameSlot {{ generation: %d, failure: ", self.state.generation)
	support.write_rust_debug_maybe(b, self.state.failure, support.write_rust_debug_str)
	strings.write_string(b, ", .. }")
}

// The newest frame of a slot, and the count of frames before and with it.
//
// Free one with `newest_destroy`.
Newest :: struct {
	frame:      ^Video_Frame, // Strong.
	generation: u64,
}

newest_destroy :: proc(self: ^Newest) {
	support.arc_release(self.frame)
	self^ = {}
}

// Returns a strong reference to an empty slot from `allocator`, which any
// thread that sends a frame also uses; release it with `support.arc_release`.
@(require_results)
frame_slot_create :: proc(allocator := context.allocator) -> ^Frame_Slot {
	slot := Frame_Slot {
		state = {on_refused = make([dynamic]Refusal_Callback, allocator)},
	}
	return support.arc_create(slot, frame_slot_destroy, allocator)
}

// Sets what runs when a frame or a failure arrives; nil clears it. Clearing the
// waker also discards the callbacks that wait for a refusal. Takes ownership of
// `waker`, one strong reference.
frame_slot_set_waker :: proc(self: ^Frame_Slot, waker: ^Event_Queue_Waker) {
	if waker == nil {
		dropped := frame_slot_take_on_refused(self)
		for &run in dropped {
			support.task_discard(&run)
		}
		delete(dropped)
	}
	sync.mutex_lock(&self.waker_mutex)
	previous := self.waker
	self.waker = waker
	sync.mutex_unlock(&self.waker_mutex)
	support.arc_release(previous)
}

// Takes out the callbacks that wait for a refusal, which the caller discards
// without the lock.
@(private = "file", require_results)
frame_slot_take_on_refused :: proc(self: ^Frame_Slot) -> [dynamic]Refusal_Callback {
	sync.guard(&self.state_mutex)
	return take_all(&self.state.on_refused)
}

// The newest frame, if it isn't the one of `seen`, a generation that
// `frame_slot_newest` returned before. Free it with `newest_destroy`.
@(require_results)
frame_slot_newer_than :: proc(self: ^Frame_Slot, seen: u64) -> (newest: Newest, ok: bool) {
	sync.guard(&self.state_mutex)
	if self.state.frame == nil || self.state.generation == seen {
		return
	}
	return {frame = support.arc_clone(self.state.frame), generation = self.state.generation}, true
}

// Takes the frame and the player's status under one lock. Free `newest` with
// `newest_destroy`; `err`, why the player failed, is a copy in temp memory.
@(private, require_results)
frame_slot_current :: proc(self: ^Frame_Slot) -> (newest: Newest, ok: bool, err: Maybe(string)) {
	sync.guard(&self.state_mutex)
	if reason, failed := self.state.failure.?; failed {
		return {}, false, strings.clone(reason, context.temp_allocator)
	}
	if self.state.frame == nil {
		return {}, false, nil
	}
	return {frame = support.arc_clone(self.state.frame), generation = self.state.generation}, true, nil
}

// The newest frame, if a frame came. Free it with `newest_destroy`.
@(require_results)
frame_slot_newest :: proc(self: ^Frame_Slot) -> (newest: Newest, ok: bool) {
	return frame_slot_newer_than(self, 0)
}

// Why the video doesn't play, once its player failed. Returns memory from
// `allocator`.
@(require_results)
frame_slot_failure :: proc(self: ^Frame_Slot, allocator := context.allocator) -> Maybe(string) {
	sync.guard(&self.state_mutex)
	if failure, ok := self.state.failure.?; ok {
		return strings.clone(failure, allocator)
	}
	return nil
}

// Whether a frame that renderers draw, or a failure, came: a still
// render waits until then. A GPU frame after renderers refused GPU
// frames doesn't count: the frame in memory that replaces it does.
@(require_results)
frame_slot_is_settled :: proc(self: ^Frame_Slot) -> bool {
	sync.guard(&self.state_mutex)
	frame := self.state.frame
	drawable := frame != nil && !(video_pixels_on_gpu(&frame.pixels) && frame_slot_gpu_frames_refused(self))
	return drawable || self.state.failure != nil
}

@(private = "file")
frame_slot_refuse_inner :: proc(self: ^Frame_Slot, require_fallback: bool) -> (first: bool, ok: bool) {
	dropped: ^Video_Frame
	on_refused: [dynamic]Refusal_Callback
	{
		sync.guard(&self.state_mutex)
		if sync.atomic_load_explicit(&self.gpu_frames_refused, .Acquire) {
			return false, true
		}
		if require_fallback && len(self.state.on_refused) == 0 {
			return
		}
		sync.atomic_store_explicit(&self.gpu_frames_refused, true, .Release)
		if frame := self.state.frame; frame != nil && video_pixels_on_gpu(&frame.pixels) {
			dropped = frame
			self.state.frame = nil
		}
		on_refused = self.state.on_refused
		self.state.on_refused = make([dynamic]Refusal_Callback, self.allocator)
	}
	// Release the decoder buffer lease before notifying the player so a
	// player waiting on its buffer pool can switch to CPU output at once.
	support.arc_release(dropped)
	for &run in on_refused {
		support.task_run(&run, Frame_Sink{slot = support.arc_clone(self)})
	}
	delete(on_refused)
	frame_slot_wake(self)
	return true, true
}

// Tells the player to send frames in memory from now on: a renderer
// couldn't import one of its GPU frames.
frame_slot_refuse_gpu_frames :: proc(self: ^Frame_Slot) {
	frame_slot_refuse_inner(self, false)
}

// Refuses GPU frames when a fallback callback is registered (or GPU frames
// were already refused). `first` is true on the first refusal, false if already
// refused; `ok` is false when no fallback exists.
@(private)
frame_slot_try_refuse_gpu_frames :: proc(self: ^Frame_Slot) -> (first: bool, ok: bool) {
	return frame_slot_refuse_inner(self, true)
}

// Whether a renderer refused the player's GPU frames.
@(require_results)
frame_slot_gpu_frames_refused :: proc(self: ^Frame_Slot) -> bool {
	return sync.atomic_load_explicit(&self.gpu_frames_refused, .Acquire)
}

// Takes ownership of `run`.
@(private = "file")
frame_slot_on_gpu_frames_refused :: proc(self: ^Frame_Slot, run: Refusal_Callback) {
	run := run
	{
		sync.guard(&self.state_mutex)
		if !frame_slot_gpu_frames_refused(self) {
			append(&self.state.on_refused, run)
			return
		}
	}
	support.task_run(&run, Frame_Sink{slot = support.arc_clone(self)})
}

// Takes ownership of `frame`, which moves into a block from the slot's
// allocator.
@(private = "file")
frame_slot_push :: proc(self: ^Frame_Slot, frame: Video_Frame) {
	frame := frame
	sync.mutex_lock(&self.state_mutex)
	// Reject in-flight GPU frames once renderers refused GPU frames so
	// they can never overwrite a CPU replacement and unsettle the slot.
	if video_pixels_on_gpu(&frame.pixels) && frame_slot_gpu_frames_refused(self) {
		sync.mutex_unlock(&self.state_mutex)
		video_frame_destroy(&frame)
		return
	}
	self.state.generation += 1
	previous := self.state.frame
	self.state.frame = support.arc_create(frame, video_frame_destroy, self.allocator)
	sync.mutex_unlock(&self.state_mutex)
	// Releasing a decoder buffer can call back into the player.
	support.arc_release(previous)
	frame_slot_wake(self)
}

// Copies `message`.
@(private = "file")
frame_slot_fail :: proc(self: ^Frame_Slot, message: string) {
	{
		sync.guard(&self.state_mutex)
		if self.state.failure != nil {
			return
		}
		self.state.failure = strings.clone(message, self.allocator)
	}
	support.log_event(.Warn, LOG_TARGET_STYLE, "A video source failed", {"reason", message})
	frame_slot_wake(self)
}

// Releases any retained device-bound host texture outside the slot lock (for
// example on target detach or context loss) so host release callbacks fire
// promptly. Portable decoder buffers and CPU frames stay intact.
frame_slot_clear_gpu_frames :: proc(self: ^Frame_Slot) {
	sync.mutex_lock(&self.state_mutex)
	dropped: ^Video_Frame
	if frame := self.state.frame; frame != nil && video_pixels_is_device_bound(&frame.pixels) {
		dropped = frame
		self.state.frame = nil
	}
	sync.mutex_unlock(&self.state_mutex)
	support.arc_release(dropped)
}

@(private = "file")
frame_slot_wake :: proc(self: ^Frame_Slot) {
	sync.mutex_lock(&self.waker_mutex)
	waker := support.arc_clone(self.waker)
	sync.mutex_unlock(&self.waker_mutex)
	if waker != nil {
		waker.closure.call(waker.closure.env)
		support.arc_release(waker)
	}
}

// A player's handle on its source's `Frame_Slot`.
//
// Free one with `frame_sink_destroy`. Crosses threads.
Frame_Sink :: struct {
	slot: ^Frame_Slot, // Strong.
}

// Another handle on the same slot.
@(require_results)
frame_sink_clone :: proc(self: ^Frame_Sink) -> Frame_Sink {
	return {slot = support.arc_clone(self.slot)}
}

frame_sink_destroy :: proc(self: ^Frame_Sink) {
	support.arc_release(self.slot)
	self^ = {}
}

// Hands the map the frame that the video shows now. Takes ownership of
// `frame`.
frame_sink_push :: proc(self: ^Frame_Sink, frame: Video_Frame) {
	frame_slot_push(self.slot, frame)
}

// Tells the map that the video can't play, and why: none of its URLs
// plays, or the player broke. Any frame already uploaded stays drawn,
// and only the first failure counts. Copies `message`.
frame_sink_fail :: proc(self: ^Frame_Sink, message: string) {
	frame_slot_fail(self.slot, message)
}

// Whether the player should send frames in memory: a renderer couldn't
// import its GPU frames.
@(require_results)
frame_sink_gpu_frames_refused :: proc(self: ^Frame_Sink) -> bool {
	return frame_slot_gpu_frames_refused(self.slot)
}

// Runs `run` with a `Frame_Sink`, which it owns, once a renderer refuses the
// player's GPU frames, on the thread that refuses them, or at once if one did:
// a player that decodes no frame for a while, such as a paused one, sends its
// frame in memory then without capturing the sink in a reference cycle. Takes
// ownership of `run`, which is discarded when the slot's waker is cleared or
// the slot goes first.
frame_sink_on_gpu_frames_refused :: proc(self: ^Frame_Sink, run: support.Task(Frame_Sink)) {
	frame_slot_on_gpu_frames_refused(self.slot, run)
}
