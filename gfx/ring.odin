package mln_gfx

import "base:runtime"
import "core:strings"

import "mln:support"

// Ring targets: a `Borrowed_Target` draws frames into a ring of the host's
// textures and gives each back, and an `Exported_Target` draws into a ring
// of images of its own, which it exports, through a borrowed target over
// each generation of them.
//
// A backend implements `Ring_Textures` for the host's textures,
// `Ring_Backend`, which imports them into its `Gpu` and makes the sync with
// which each side waits for the other, and `Exporter`, which allocates an
// exported ring's images. The targets here do the rest: which slot a frame
// draws into, which of the host's reads it waits for, what a texture that
// the ring has again keeps across a replacement, and the older generations
// that a resize leaves to the frames the host holds.
//
// Each of the three is a typed table: `<X>_VTable(..)`, whose `$` parameters
// are the implementing type and the types that belong to it, holds the
// methods and the destroy procs of those types, and `<X>(..)` is what the
// generic targets hold and the `<x>_<method>` procs take: a pointer to the
// implementation's `@(rodata)` table. A slot that may be nil says so.
// The table of a ring backend embeds that of its textures, and an exporter's
// that of its ring backend, so that every table is a constant.

// The host's textures of a ring: one color texture for each slot, and
// either one depth and stencil texture for each slot or none, in which
// case frames draw into one of the target's own. `T` is a backend's textures
// of a ring, and `I` one color texture as the backend's API names it.
Ring_Textures :: struct($T, $I: typeid) {
	vtable: ^Ring_Textures_VTable(T, I),
}

// The methods of `Ring_Textures`.
Ring_Textures_VTable :: struct($T, $I: typeid) {
	// The color textures, one for each slot. Borrowed: valid until
	// `textures` changes.
	images:     proc(textures: ^T) -> []I,
	// Whether `a` and `b` are the same texture of the host's.
	same_image: proc(a, b: ^I) -> bool,
	// The size of the textures, in physical pixels.
	size:       proc(textures: ^T) -> Size,
	// Whether the host gave depth and stencil textures.
	has_depth:  proc(textures: ^T) -> bool,
	// nil when `T` owns nothing.
	destroy:    proc(textures: ^T),
}

// One of the host's color textures, as the backend's API names it, one for
// each slot. Borrowed: valid until `textures` changes.
ring_textures_images :: proc(rt: Ring_Textures($T, $I), textures: ^T) -> []I {
	return rt.vtable.images(textures)
}

// Whether `a` and `b` are the same texture of the host's.
ring_textures_same_image :: proc(rt: Ring_Textures($T, $I), a, b: ^I) -> bool {
	return rt.vtable.same_image(a, b)
}

// The size of the textures, in physical pixels.
ring_textures_size :: proc(rt: Ring_Textures($T, $I), textures: ^T) -> Size {
	return rt.vtable.size(textures)
}

// Whether the host gave depth and stencil textures.
ring_textures_has_depth :: proc(rt: Ring_Textures($T, $I), textures: ^T) -> bool {
	return rt.vtable.has_depth(textures)
}

// A backend's part of a `Borrowed_Target`: the objects that its frames
// signal, and how the host's textures and syncs become textures and waits
// of its `Gpu`.
//
// `B` is the backend's ring and `T` its textures, each an `I`. The next frame
// drawn into a slot waits for a `W`: the host's reads of the slot's texture.
// An `H` is what a slot's last frame handed the host and the target keeps
// until the host gives the slot back, such as a sync file.
Ring_Backend :: struct($B, $T, $I, $W, $H: typeid) {
	vtable: ^Ring_Backend_VTable(B, T, I, W, H),
}

// The methods of `Ring_Backend`, and the destroy procs of its types. The
// `ring_backend_<method>` procs document them.
Ring_Backend_VTable :: struct($B, $T, $I, $W, $H: typeid) {
	// The table of `T`.
	textures:                    Ring_Textures_VTable(T, I),
	make:                        proc(
		backend: ^Renderer_Backend,
		textures: ^T,
		producer: Sync_Kind,
	) -> (
		ring: B,
		err: Error,
	),
	check_replacement:           proc(ring: ^B, current: ^T, next: ^T) -> Error,
	targets:                     proc(gpu: ^Gpu, textures: ^T) -> (formats: Target_Formats, err: Error),
	import_:                     proc(
		gpu: ^Gpu,
		textures: ^T,
		slot: int,
		depth: bool,
	) -> (
		texture: Texture_Id,
		err: Gpu_Error,
	) `debug:"import"`,
	// Takes ownership of `consumer`.
	wait_for:                    proc(ring: ^B, gpu: ^Gpu, consumer: Consumer_Sync) -> (wait: Maybe(W), err: Error),
	// nil waits for nothing.
	wait_before_using:           proc(gpu: ^Gpu, texture: Texture_Id, wait: ^W) -> Gpu_Error,
	// nil does nothing.
	take_waits_into_next_submit: proc(gpu: ^Gpu, texture: Texture_Id),
	// nil returns false.
	forget_waits:                proc(gpu: ^Gpu, texture: Texture_Id) -> bool,
	// Takes ownership of `wait`. nil destroys it.
	waited:                      proc(gpu: ^Gpu, wait: W),
	// `wait` is nil for none. nil returns true.
	prepare_submit:              proc(ring: ^B, gpu: ^Gpu, textures: ^T, slot: Maybe(int), wait: ^W) -> bool,
	// nil does nothing.
	signal_after_next_submit:    proc(ring: ^B, gpu: ^Gpu),
	// `ok` is false where there is no sync. nil returns false.
	producer_sync:               proc(ring: ^B, gpu: ^Gpu) -> (sync_: Producer_Sync, handed: Maybe(H), ok: bool),
	// Takes ownership of `handed`. nil destroys it.
	release_handed:              proc(gpu: ^Gpu, handed: H),
	// nil does nothing.
	tear_down:                   proc(ring: ^B, gpu: ^Gpu),
	// nil does nothing.
	wait_for_frames:             proc(ring: ^B, what: string),
	// Takes ownership of `wait`. nil destroys it.
	forget:                      proc(wait: W),
	// nil when `B` owns nothing.
	destroy:                     proc(ring: ^B),
	// nil when `W` owns nothing.
	destroy_wait:                proc(wait: ^W),
	// nil when `H` owns nothing.
	destroy_handed:              proc(handed: ^H),
}

// The ring's objects for frames drawn into `textures` on `backend` and
// handed to the host with sync of the kind `producer`, once both are
// checked: `textures` against the backend's device, and `producer`
// against the kinds with which the backend hands frames over.
ring_backend_make :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	backend: ^Renderer_Backend,
	textures: ^T,
	producer: Sync_Kind,
) -> (
	ring: B,
	err: Error,
) {
	return rb.vtable.make(backend, textures, producer)
}

// Checks that `next`, as many textures as `current`, may replace them:
// textures of their formats, with depth textures where they have them,
// and as `ring_backend_make` checks them.
ring_backend_check_replacement :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	ring: ^B,
	current: ^T,
	next: ^T,
) -> Error {
	return rb.vtable.check_replacement(ring, current, next)
}

// The formats that frames draw into `textures` in. Where the host gave
// no depth textures, the depth and stencil format is that of the
// target's own, which it names.
ring_backend_targets :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	gpu: ^Gpu,
	textures: ^T,
) -> (
	formats: Target_Formats,
	err: Error,
) {
	return rb.vtable.targets(gpu, textures)
}

// Imports the host's color texture at `slot` into `gpu`, or with
// `depth`, its depth and stencil texture.
ring_backend_import :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	gpu: ^Gpu,
	textures: ^T,
	slot: int,
	depth: bool,
) -> (
	texture: Texture_Id,
	err: Gpu_Error,
) {
	return rb.vtable.import_(gpu, textures, slot, depth)
}

// What the next frame drawn into a slot waits for, once the host gave
// the slot back with `consumer`, or nil when it waits for nothing. Takes
// ownership of `consumer`.
ring_backend_wait_for :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	ring: ^B,
	gpu: ^Gpu,
	consumer: Consumer_Sync,
) -> (
	wait: Maybe(W),
	err: Error,
) {
	return rb.vtable.wait_for(ring, gpu, consumer)
}

// Has the next submit of `gpu` that draws into `texture` wait for
// `wait`.
ring_backend_wait_before_using :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	gpu: ^Gpu,
	texture: Texture_Id,
	wait: ^W,
) -> Gpu_Error {
	if rb.vtable.wait_before_using == nil {
		return nil
	}
	return rb.vtable.wait_before_using(gpu, texture, wait)
}

// Has the next submit of `gpu` wait for what `texture` waits for,
// though nothing drew into it.
ring_backend_take_waits_into_next_submit :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	gpu: ^Gpu,
	texture: Texture_Id,
) {
	if rb.vtable.take_waits_into_next_submit != nil {
		rb.vtable.take_waits_into_next_submit(gpu, texture)
	}
}

// Drops what `texture` waits for, which no submit of `gpu` takes now.
// Returns whether it waited for something, which no pass took: false
// where a pass that drew into it took its waits into a submit.
ring_backend_forget_waits :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), gpu: ^Gpu, texture: Texture_Id) -> bool {
	if rb.vtable.forget_waits == nil {
		return false
	}
	return rb.vtable.forget_waits(gpu, texture)
}

// A submit of `gpu` took `wait`, or may have, which the ring lets go of
// once the work submitted so far and the next submit's is done. Takes
// ownership of `wait`.
ring_backend_waited :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), gpu: ^Gpu, wait: W) {
	if rb.vtable.waited != nil {
		rb.vtable.waited(gpu, wait)
		return
	}
	ring_backend_destroy_wait(rb, wait)
}

// Prepares the ring's commands for submission, before the target flushes
// and signals the producer's sync. `slot` is the slot of the frame
// ending, with any pending consumer `wait` for that slot (nil for none),
// or nil when the target is releasing or replacing its textures.
// Returning `false` drops the frame.
ring_backend_prepare_submit :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	ring: ^B,
	gpu: ^Gpu,
	textures: ^T,
	slot: Maybe(int),
	wait: ^W,
) -> bool {
	if rb.vtable.prepare_submit == nil {
		return true
	}
	return rb.vtable.prepare_submit(ring, gpu, textures, slot, wait)
}

// Has the next submit of `gpu` signal the object that the host waits
// on for a frame, for a producer kind that names one.
ring_backend_signal_after_next_submit :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), ring: ^B, gpu: ^Gpu) {
	if rb.vtable.signal_after_next_submit != nil {
		rb.vtable.signal_after_next_submit(ring, gpu)
	}
}

// The sync that the host waits for, once the frame was submitted, for
// a producer kind that names an object, and what the slot keeps of it
// until the host gives it back. `ok` false when there is none, which
// drops the frame. A frame that hands nothing to keep leaves what the slot
// kept of an earlier frame until the host gives the slot back.
ring_backend_producer_sync :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	ring: ^B,
	gpu: ^Gpu,
) -> (
	sync_: Producer_Sync,
	handed: Maybe(H),
	ok: bool,
) {
	if rb.vtable.producer_sync == nil {
		return {}, nil, false
	}
	return rb.vtable.producer_sync(ring, gpu)
}

// Releases what a frame or texture release handed the host, with `gpu`,
// when the target lets go of it before its own `borrowed_target_destroy`.
// Takes ownership of `handed`.
ring_backend_release_handed :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), gpu: ^Gpu, handed: H) {
	if rb.vtable.release_handed != nil {
		rb.vtable.release_handed(gpu, handed)
		return
	}
	ring_backend_destroy_handed(rb, handed)
}

// Lets go of the objects that the frames signal once the work
// submitted so far is done, as the target goes.
ring_backend_tear_down :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), ring: ^B, gpu: ^Gpu) {
	if rb.vtable.tear_down != nil {
		rb.vtable.tear_down(ring, gpu)
	}
}

// Blocks until the work submitted so far is done, where the backend
// must before a target destroyed without its tear-down, and so without
// the `Gpu` to defer to, lets go of what the frames used. Logs `what`
// was going on when the wait fails.
ring_backend_wait_for_frames :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), ring: ^B, what: string) {
	if rb.vtable.wait_for_frames != nil {
		rb.vtable.wait_for_frames(ring, what)
	}
}

// Lets go of `wait`, which no submit takes. Takes ownership of `wait`.
ring_backend_forget :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), wait: W) {
	if rb.vtable.forget != nil {
		rb.vtable.forget(wait)
		return
	}
	ring_backend_destroy_wait(rb, wait)
}

// The table of `rb`'s textures.
@(private = "file")
ring_backend_textures :: proc(rb: Ring_Backend($B, $T, $I, $W, $H)) -> Ring_Textures(T, I) {
	return Ring_Textures(T, I){vtable = &rb.vtable.textures}
}

@(private = "file")
ring_textures_destroy :: proc(rt: Ring_Textures($T, $I), textures: ^T) {
	if rt.vtable.destroy != nil {
		rt.vtable.destroy(textures)
	}
}

// Takes ownership of `wait`.
@(private = "file")
ring_backend_destroy_wait :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), wait: W) {
	wait := wait
	if rb.vtable.destroy_wait != nil {
		rb.vtable.destroy_wait(&wait)
	}
}

// Takes ownership of `handed`.
@(private = "file")
ring_backend_destroy_handed :: proc(rb: Ring_Backend($B, $T, $I, $W, $H), handed: H) {
	handed := handed
	if rb.vtable.destroy_handed != nil {
		rb.vtable.destroy_handed(&handed)
	}
}

// The text of `err`, in temp memory.
@(private)
gpu_error_text :: proc(err: Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	gpu_error_format(&b, err)
	return strings.to_string(b)
}

// The failure that says `prefix` and the text of `err`, in temp memory.
@(private)
gpu_failure :: proc(prefix: string, err: Gpu_Error) -> Error {
	return error_failed(strings.concatenate({prefix, gpu_error_text(err)}, context.temp_allocator))
}

// A ring's textures as textures of the backend's `Gpu`, with their depth
// and stencil textures: the host's, or one of the target's own.
Imports :: struct {
	size:      Size,
	targets:   Target_Formats,
	color:     [dynamic]Texture_Id, // Owned.
	// The host's depth and stencil textures, one for each slot.
	depth:     [dynamic]Texture_Id, // Owned.
	// The target's own depth and stencil, when the host gave none.
	own_depth: Maybe(Texture_Id),
}

// Imports `textures` into `gpu`, and makes a depth and stencil texture
// of the target's own where the host gave none.
//
// Fails as `ring_backend_targets` does, and with `Error_Kind.Failed` when
// `gpu` can't import a texture or make the depth and stencil texture. What
// it imported is then destroyed.
//
// Returns memory from `allocator`; free with `imports_destroy`.
imports_make :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	gpu: ^Gpu,
	textures: ^T,
	allocator := context.allocator,
) -> (
	imports: Imports,
	err: Error,
) {
	rt := ring_backend_textures(rb)
	size := ring_textures_size(rt, textures)
	targets := ring_backend_targets(rb, gpu, textures) or_return
	imports = Imports {
		size    = size,
		targets = targets,
		color   = make([dynamic]Texture_Id, allocator),
		depth   = make([dynamic]Texture_Id, allocator),
	}
	if err = imports_import(&imports, rb, gpu, textures); err != nil {
		imports_tear_down(&imports, gpu)
		imports_destroy(&imports)
		return {}, err
	}
	return imports, nil
}

// Frees its lists of ids, and leaves the textures they name to
// `imports_tear_down`.
imports_destroy :: proc(self: ^Imports) {
	delete(self.color)
	delete(self.depth)
	self^ = {}
}

@(private = "file")
imports_import :: proc(self: ^Imports, rb: Ring_Backend($B, $T, $I, $W, $H), gpu: ^Gpu, textures: ^T) -> Error {
	slots := len(ring_textures_images(ring_backend_textures(rb), textures))
	for slot in 0 ..< slots {
		texture, err := ring_backend_import(rb, gpu, textures, slot, false)
		if err != nil {
			return gpu_failure("Importing a borrowed texture failed: ", err)
		}
		append(&self.color, texture)
	}
	if ring_textures_has_depth(ring_backend_textures(rb), textures) {
		for slot in 0 ..< slots {
			texture, err := ring_backend_import(rb, gpu, textures, slot, true)
			if err != nil {
				return gpu_failure("Importing a borrowed texture failed: ", err)
			}
			append(&self.depth, texture)
		}
	} else {
		format, ok := self.targets.depth_stencil.?
		if !ok {
			return error_unsupported("the ring names no format of its depth and stencil")
		}
		desc := Texture_Desc {
			label = "BorrowedDepthStencil",
			size = self.size,
			format = format,
			usage = {render_target = true},
			sample_count = 1,
		}
		texture, err := gpu_create_texture(gpu, &desc)
		if err != nil {
			return gpu_failure("Making the depth and stencil texture failed: ", err)
		}
		self.own_depth = texture
	}
	return nil
}

// The textures that a frame drawn into `slot` draws into.
@(private)
imports_frame_image :: proc(self: ^Imports, slot: int) -> (image: Frame_Image, ok: bool) {
	if slot < 0 || slot >= len(self.color) {
		return {}, false
	}
	depth_stencil := self.own_depth
	if depth_stencil == nil && slot < len(self.depth) {
		depth_stencil = self.depth[slot]
	}
	image = {
		size                          = self.size,
		color                         = self.color[slot],
		depth_stencil                 = depth_stencil,
		keeps_depth                   = self.own_depth == nil,
		depth_attachable_to_any_color = true,
		targets                       = self.targets,
	}
	return image, true
}

// Destroys the imports in `gpu`, which keeps what the work submitted
// so far uses until it finishes.
@(private)
imports_tear_down :: proc(self: ^Imports, gpu: ^Gpu) {
	textures := make([dynamic]Resource_Id, 0, len(self.color) + len(self.depth) + 1, context.temp_allocator)
	for texture in self.color {
		append(&textures, texture)
	}
	clear(&self.color)
	for texture in self.depth {
		append(&textures, texture)
	}
	clear(&self.depth)
	if own_depth, ok := self.own_depth.?; ok {
		self.own_depth = nil
		append(&textures, own_depth)
	}
	destroy_unused(gpu, textures[:])
}

// What the next frame drawn into a slot waits for, and what the slot's
// last frame handed the host.
@(private = "file")
Slot :: struct($W, $H: typeid) {
	wait:     Maybe(W), // Owned.
	// The texture that has the next submit that draws into it wait for
	// `wait`, from the frame begun on the slot until it ends.
	attached: Maybe(Texture_Id),
	// The producer sync of the slot's last frame, keeping any OS handle it
	// owns open until the host gives the slot back.
	sync:     Maybe(Producer_Sync), // Owned.
	handed:   Maybe(H), // Owned.
}

// Destroys its wait, sync and handed object without the `Gpu`.
@(private = "file")
slot_destroy :: proc(self: ^Slot($W, $H), rb: Ring_Backend($B, $T, $I, W, H)) {
	if wait, ok := &self.wait.?; ok && rb.vtable.destroy_wait != nil {
		rb.vtable.destroy_wait(wait)
	}
	if sync_, ok := &self.sync.?; ok {
		producer_sync_destroy(sync_)
	}
	if handed, ok := &self.handed.?; ok && rb.vtable.destroy_handed != nil {
		rb.vtable.destroy_handed(handed)
	}
	self^ = {}
}

// Lets go of what the slot waits for, and of what the slot handed the
// host: at once, unless a pass of a frame begun on the slot took the
// wait into a submit, which the wait then outlives.
@(private = "file")
slot_forget :: proc(self: ^Slot($W, $H), rb: Ring_Backend($B, $T, $I, W, H), gpu: ^Gpu) {
	taken := slot_detach(self, rb, gpu)
	if wait, ok := self.wait.?; ok {
		self.wait = nil
		if taken {
			ring_backend_waited(rb, gpu, wait)
		} else {
			ring_backend_forget(rb, wait)
		}
	}
	if sync_, ok := &self.sync.?; ok {
		producer_sync_destroy(sync_)
	}
	self.sync = nil
	if handed, ok := self.handed.?; ok {
		self.handed = nil
		ring_backend_release_handed(rb, gpu, handed)
	}
}

// Ends the frame begun on the slot, if any, without a submit of its
// own. Returns whether a pass that drew took the slot's wait into a
// submit; otherwise the wait is the next frame's still.
@(private = "file")
slot_detach :: proc(self: ^Slot($W, $H), rb: Ring_Backend($B, $T, $I, W, H), gpu: ^Gpu) -> bool {
	texture, ok := self.attached.?
	self.attached = nil
	return ok && !ring_backend_forget_waits(rb, gpu, texture)
}

// Frames drawn into the host's textures, each given back to the host.
//
// The type parameters are `Ring_Backend`'s. It implements `Frame_Target`
// through `frame_target`, and is held by value.
Borrowed_Target :: struct($B, $T, $I, $W, $H: typeid) {
	frame_target:  Frame_Target,
	// The table of `B`.
	table:         Ring_Backend(B, T, I, W, H),
	// nil once the target let go of them.
	textures:      Maybe(T), // Owned.
	imports:       Imports, // Owned.
	// The slot the next frame draws into.
	selected:      int,
	slots:         [dynamic]Slot(W, H), // Owned.
	producer:      Sync_Kind,
	// The sync of the last release or replacement of the textures, keeping
	// any OS handle it owns open until the next one or the target goes.
	released_sync: Maybe(Producer_Sync), // Owned.
	// What the sync of the last release or replacement of the textures
	// handed the host, until the next one or the target goes.
	handed:        Maybe(H), // Owned.
	// Whether a tear-down deferred the release of what the frames use,
	// after which dropping the target needs no wait.
	torn_down:     bool,
	ring:          B, // Owned.
	allocator:     runtime.Allocator,
}

// A target on `backend` that draws into `textures` and hands each frame
// to the host with sync of the kind `producer`. Takes ownership of
// `textures`.
//
// Fails as `ring_backend_make` and `imports_make` do.
//
// Returns memory from `allocator`; free with `borrowed_target_destroy`.
borrowed_target_make :: proc(
	rb: Ring_Backend($B, $T, $I, $W, $H),
	backend: ^Renderer_Backend,
	textures: T,
	producer: Sync_Kind,
	allocator := context.allocator,
) -> (
	target: Borrowed_Target(B, T, I, W, H),
	err: Error,
) {
	textures := textures
	ring, ring_err := ring_backend_make(rb, backend, &textures, producer)
	if ring_err != nil {
		ring_textures_destroy(ring_backend_textures(rb), &textures)
		return {}, ring_err
	}
	imports: Imports
	{
		gpu := renderer_backend_gpu(backend)
		imports, err = imports_make(rb, gpu, &textures, allocator)
	}
	if err != nil {
		if rb.vtable.destroy != nil {
			rb.vtable.destroy(&ring)
		}
		ring_textures_destroy(ring_backend_textures(rb), &textures)
		return {}, err
	}
	images := ring_textures_images(ring_backend_textures(rb), &textures)
	slots := make([dynamic]Slot(W, H), len(images), allocator)
	return Borrowed_Target(B, T, I, W, H) {
			frame_target = {vtable = borrowed_target_vtable(B, T, I, W, H)},
			table = rb,
			textures = textures,
			imports = imports,
			slots = slots,
			producer = producer,
			ring = ring,
			allocator = allocator,
		},
		nil
}

// Has the next frame draw into the texture at `slot`.
borrowed_target_select :: proc(self: ^Borrowed_Target($B, $T, $I, $W, $H), slot: int) {
	self.selected = slot
}

// The host gave the texture at `slot` back: the next frame drawn into
// it waits for `consumer`, and the target lets go of what the slot's
// last frame handed over. Takes ownership of `consumer`.
//
// Fails with `Error_Kind.Invalid_Argument` for a slot the ring doesn't
// have, and as `ring_backend_wait_for` does, after which the next frame
// drawn into the slot waits for nothing.
borrowed_target_release :: proc(
	self: ^Borrowed_Target($B, $T, $I, $W, $H),
	gpu: ^Gpu,
	slot: int,
	consumer: Consumer_Sync,
) -> Error {
	if slot < 0 || slot >= len(self.slots) {
		consumer := consumer
		consumer_sync_destroy(&consumer)
		return error_invalid_argument("the ring has no such slot")
	}
	state := &self.slots[slot]
	slot_forget(state, self.table, gpu)
	state.wait = ring_backend_wait_for(self.table, &self.ring, gpu, consumer) or_return
	return nil
}

// The host gave up the texture at `slot` without saying when its reads
// end: the target lets go of what the slot's last frame handed over,
// and never draws into the texture again.
borrowed_target_discard :: proc(self: ^Borrowed_Target($B, $T, $I, $W, $H), gpu: ^Gpu, slot: int) {
	if slot >= 0 && slot < len(self.slots) {
		slot_forget(&self.slots[slot], self.table, gpu)
	}
}

// Draws into `textures` from now on, which must be as many, and which
// the backend checks as `ring_backend_check_replacement` does. A
// texture that the new ring has again keeps what its next frame waits
// for. Returns the sync after which the host may use the textures that
// the ring let go of, as `borrowed_target_release_textures` does. Takes
// ownership of `textures`.
//
// Fails with `Error_Kind.Invalid_Argument` for another number of
// textures, with `Error_Kind.Invalid_State` once the target let go of its
// textures, as the check and `imports_make` do, and as
// `borrowed_target_release_textures` does. The target then keeps its
// textures.
borrowed_target_replace :: proc(
	self: ^Borrowed_Target($B, $T, $I, $W, $H),
	gpu: ^Gpu,
	textures: T,
) -> (
	sync_: Gpu_Sync,
	err: Error,
) {
	textures := textures
	rb := self.table
	rt := ring_backend_textures(rb)
	current, has_current := &self.textures.?
	if !has_current {
		ring_textures_destroy(rt, &textures)
		return {}, error_invalid_state("the ring let go of its textures")
	}
	current_images := ring_textures_images(rt, current)
	if len(ring_textures_images(rt, &textures)) != len(current_images) {
		ring_textures_destroy(rt, &textures)
		return {}, error_invalid_argument("a ring keeps its depth")
	}
	if err = ring_backend_check_replacement(rb, &self.ring, current, &textures); err != nil {
		ring_textures_destroy(rt, &textures)
		return {}, err
	}
	imports, imports_err := imports_make(rb, gpu, &textures, self.allocator)
	if imports_err != nil {
		ring_textures_destroy(rt, &textures)
		return {}, imports_err
	}
	next_images := ring_textures_images(rt, &textures)
	kept := make([dynamic]Maybe(int), 0, len(current_images), context.temp_allocator)
	for &old in current_images {
		position: Maybe(int)
		for &image, index in next_images {
			if ring_textures_same_image(rt, &old, &image) {
				position = index
				break
			}
		}
		append(&kept, position)
	}
	// A texture that the new ring has again keeps its wait for its
	// next frame, unless a pass of the frame begun on it took it.
	for &slot, index in self.slots {
		if index >= len(kept) {
			break
		}
		if kept[index] == nil {
			continue
		}
		if slot_detach(&slot, rb, gpu) {
			if wait, ok := slot.wait.?; ok {
				slot.wait = nil
				ring_backend_waited(rb, gpu, wait)
			}
		}
	}
	sync_, err = borrowed_target_end_work(self, gpu)
	if err != nil {
		imports_tear_down(&imports, gpu)
		imports_destroy(&imports)
		ring_textures_destroy(rt, &textures)
		return {}, err
	}
	previous := self.imports
	self.imports = imports
	imports_tear_down(&previous, gpu)
	imports_destroy(&previous)
	slots := make([dynamic]Slot(W, H), len(next_images), self.allocator)
	old_slots := self.slots
	self.slots = {}
	for &slot, index in old_slots {
		if index < len(kept) {
			next: ^Slot(W, H)
			if kept_index, ok := kept[index].?; ok && kept_index < len(slots) {
				next = &slots[kept_index]
			}
			if next != nil {
				if old_wait, ok := &next.wait.?; ok && rb.vtable.destroy_wait != nil {
					rb.vtable.destroy_wait(old_wait)
				}
				next.wait = slot.wait
				slot.wait = nil
				if handed, ok := slot.handed.?; ok {
					slot.handed = nil
					ring_backend_release_handed(rb, gpu, handed)
				}
			} else {
				slot_forget(&slot, rb, gpu)
			}
		}
		slot_destroy(&slot, rb)
	}
	delete(old_slots)
	self.slots = slots
	ring_textures_destroy(rt, current)
	self.textures = textures
	return sync_, nil
}

// Lets go of the textures, and returns the sync after which the host
// may use them: the target's GPU work on them, and its waits for the
// host, end there. The target keeps the objects that the sync names
// until its next release or replacement of textures, or until it goes,
// and draws no frame until then.
//
// Fails with `Error_Kind.Invalid_State` once the target let go of its
// textures, and with `Error_Kind.Failed` when it can't submit the work or
// make the sync. It keeps its textures then.
borrowed_target_release_textures :: proc(
	self: ^Borrowed_Target($B, $T, $I, $W, $H),
	gpu: ^Gpu,
) -> (
	sync_: Gpu_Sync,
	err: Error,
) {
	if self.textures == nil {
		return {}, error_invalid_state("the ring let go of its textures")
	}
	sync_ = borrowed_target_end_work(self, gpu) or_return
	old_slots := self.slots
	self.slots = make([dynamic]Slot(W, H), self.allocator)
	for &slot in old_slots {
		slot_forget(&slot, self.table, gpu)
		slot_destroy(&slot, self.table)
	}
	delete(old_slots)
	imports_tear_down(&self.imports, gpu)
	if textures, ok := &self.textures.?; ok {
		ring_textures_destroy(ring_backend_textures(self.table), textures)
	}
	self.textures = nil
	return sync_, nil
}

// Submits the work recorded so far, with a signal of the producer's
// sync after it, and returns that sync, which ends the work on the
// textures. A frame begun and not ended lets go of what its slot waits
// for: a pass that drew took the wait into the submit, which the wait
// outlives, and a frame that drew nothing waits for no host.
@(private = "file")
borrowed_target_end_work :: proc(
	self: ^Borrowed_Target($B, $T, $I, $W, $H),
	gpu: ^Gpu,
) -> (
	sync_: Gpu_Sync,
	err: Error,
) {
	rb := self.table
	for &slot in self.slots {
		if slot.attached != nil {
			slot_forget(&slot, rb, gpu)
		}
	}
	if textures, ok := &self.textures.?; ok {
		_ = ring_backend_prepare_submit(rb, &self.ring, gpu, textures, nil, nil)
	}
	ring_backend_signal_after_next_submit(rb, &self.ring, gpu)
	wait: Wait = .Until_Done if self.producer == .Cpu_Complete else .No
	if flushed := gpu_flush(gpu, wait); flushed != nil {
		return {}, gpu_failure("Submitting a ring's frames failed: ", flushed)
	}
	produced, handed, ok := borrowed_target_producer_sync(self, gpu)
	if !ok {
		return {}, error_failed("Making the sync of a ring's frames failed")
	}
	raw := producer_sync_gpu_sync(&produced)
	if old, had := &self.released_sync.?; had {
		producer_sync_destroy(old)
	}
	self.released_sync = produced
	old_handed := self.handed
	self.handed = handed
	if old, had := old_handed.?; had {
		ring_backend_release_handed(rb, gpu, old)
	}
	return raw, nil
}

// The sync that the host waits for, once the frame was submitted, and
// what the slot keeps of it; `ok` false when there is none.
@(private = "file")
borrowed_target_producer_sync :: proc(
	self: ^Borrowed_Target($B, $T, $I, $W, $H),
	gpu: ^Gpu,
) -> (
	sync_: Producer_Sync,
	handed: Maybe(H),
	ok: bool,
) {
	switch self.producer {
	case .Queue_Order:
		return Producer_Sync_Queue_Order{}, nil, true
	case .Cpu_Complete:
		return Producer_Sync_Cpu_Complete{}, nil, true
	case .Open_Gl_Fence, .Vulkan_Timeline_Semaphore, .Sync_Fd, .Metal_Shared_Event, .D3d12_Fence:
		return ring_backend_producer_sync(self.table, &self.ring, gpu)
	}
	return {}, nil, false
}

// The vtable of a `Borrowed_Target`'s `frame_target`. `destroy` is nil: the
// target is held by value.
@(private)
borrowed_target_vtable :: proc($B, $T, $I, $W, $H: typeid) -> ^Frame_Target_VTable {
	Self :: Borrowed_Target(B, T, I, W, H)
	begin_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (image: Frame_Image, ok: bool) {
		return borrowed_target_begin_frame(container_of(target, Self, "frame_target"), gpu)
	}
	end_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (handoff: Handoff, err: Error) {
		return borrowed_target_end_frame(container_of(target, Self, "frame_target"), gpu)
	}
	tear_down :: proc(target: ^Frame_Target, gpu: ^Gpu) {
		borrowed_target_tear_down(container_of(target, Self, "frame_target"), gpu)
	}
	@(static, rodata)
	vtable := Frame_Target_VTable {
		begin_frame = begin_frame,
		end_frame   = end_frame,
		tear_down   = tear_down,
	}
	return &vtable
}

// The selected slot's texture, which the frame's first submit that
// draws into it waits for the host's reads before.
@(private)
borrowed_target_begin_frame :: proc(
	self: ^Borrowed_Target($B, $T, $I, $W, $H),
	gpu: ^Gpu,
) -> (
	image: Frame_Image,
	ok: bool,
) {
	image = imports_frame_image(&self.imports, self.selected) or_return
	// A frame begun again keeps the wait it attached.
	if self.selected >= 0 && self.selected < len(self.slots) {
		state := &self.slots[self.selected]
		attached, is_attached := state.attached.?
		if !is_attached || attached != image.color {
			if wait, has_wait := &state.wait.?; has_wait {
				if err := ring_backend_wait_before_using(self.table, gpu, image.color, wait); err != nil {
					support.log_event(
						.Error,
						LOG_TARGET_RENDER,
						"Waiting for the host's reads failed",
						{"error", gpu_error_text(err)},
					)
				}
				state.attached = image.color
			}
		}
	}
	return image, true
}

// Submits what is left of the frame, signaling the producer's sync
// after it.
@(private)
borrowed_target_end_frame :: proc(
	self: ^Borrowed_Target($B, $T, $I, $W, $H),
	gpu: ^Gpu,
) -> (
	handoff: Handoff,
	err: Error,
) {
	rb := self.table
	slot := self.selected
	if slot < 0 || slot >= len(self.imports.color) {
		return Handoff_Dropped{}, nil
	}
	color := self.imports.color[slot]
	wait: ^W
	if slot < len(self.slots) {
		if slot_wait, ok := &self.slots[slot].wait.?; ok {
			wait = slot_wait
		}
	}
	if textures, ok := &self.textures.?; ok {
		if !ring_backend_prepare_submit(rb, &self.ring, gpu, textures, slot, wait) {
			return {}, error_failed("Preparing a ring's frame for submission failed")
		}
	}
	// What no pass took yet, such as where the frame drew nothing.
	ring_backend_take_waits_into_next_submit(rb, gpu, color)
	ring_backend_signal_after_next_submit(rb, &self.ring, gpu)
	flush_wait: Wait = .Until_Done if self.producer == .Cpu_Complete else .No
	submitted := gpu_flush(gpu, flush_wait)
	// The frame's submits took what the slot waited for.
	if slot < len(self.slots) {
		state := &self.slots[slot]
		attached, is_attached := state.attached.?
		state.attached = nil
		if is_attached && attached == color {
			if taken, has_wait := state.wait.?; has_wait {
				state.wait = nil
				ring_backend_waited(rb, gpu, taken)
			}
		}
	}
	if submitted != nil {
		text := gpu_error_text(submitted)
		support.log_event(.Error, LOG_TARGET_RENDER, "Submitting a borrowed texture's frame failed", {"error", text})
		return {}, error_failed(strings.concatenate({"Submitting a borrowed texture's frame failed: ", text}, context.temp_allocator))
	}
	produced, handed, ok := borrowed_target_producer_sync(self, gpu)
	if !ok {
		return {}, error_failed("Making the sync of a ring's frame failed")
	}
	if slot < len(self.slots) {
		state := &self.slots[slot]
		if old, had := &state.sync.?; had {
			producer_sync_destroy(old)
		}
		state.sync = producer_sync_clone(&produced)
		if next, has_next := handed.?; has_next {
			old := state.handed
			state.handed = next
			if previous, had := old.?; had {
				ring_backend_release_handed(rb, gpu, previous)
			}
		}
	} else if next, has_next := handed.?; has_next {
		ring_backend_destroy_handed(rb, next)
	}
	return Handoff_Given_Back{slot = slot, sync = produced}, nil
}

// Lets go of what the slots wait for, submits the work recorded so
// far, and destroys the imports and the ring's objects once the frames
// drawn so far are done, without blocking.
@(private)
borrowed_target_tear_down :: proc(self: ^Borrowed_Target($B, $T, $I, $W, $H), gpu: ^Gpu) {
	rb := self.table
	old_slots := self.slots
	self.slots = make([dynamic]Slot(W, H), self.allocator)
	for &slot in old_slots {
		slot_forget(&slot, rb, gpu)
		slot_destroy(&slot, rb)
	}
	delete(old_slots)
	if released, ok := &self.released_sync.?; ok {
		producer_sync_destroy(released)
	}
	self.released_sync = nil
	if handed, ok := self.handed.?; ok {
		self.handed = nil
		ring_backend_release_handed(rb, gpu, handed)
	}
	if err := gpu_flush(gpu, .No); err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"Submitting the frames before a borrowed target's deletion failed",
			{"error", gpu_error_text(err)},
		)
	}
	imports_tear_down(&self.imports, gpu)
	ring_backend_tear_down(rb, &self.ring, gpu)
	self.torn_down = true
}

// Lets go of what the slots wait for, after the frames drawn so far
// where the backend must wait and no tear-down deferred it. The wait of a
// frame begun and not ended is destroyed without `ring_backend_forget`, which
// leaks what the backend made for it: a submit to come may have taken
// it, and without the `Gpu` nothing defers its release past that submit.
borrowed_target_destroy :: proc(self: ^Borrowed_Target($B, $T, $I, $W, $H)) {
	if self.table.vtable == nil {
		return
	}
	rb := self.table
	if !self.torn_down {
		ring_backend_wait_for_frames(rb, &self.ring, "borrowed target deletion")
	}
	for &slot in self.slots {
		if slot.attached == nil {
			if wait, ok := slot.wait.?; ok {
				slot.wait = nil
				ring_backend_forget(rb, wait)
			}
		}
		slot_destroy(&slot, rb)
	}
	clear(&self.slots)
	// The ring goes last, after the textures and what the frames handed over.
	if textures, ok := &self.textures.?; ok {
		ring_textures_destroy(ring_backend_textures(rb), textures)
	}
	imports_destroy(&self.imports)
	delete(self.slots)
	if released, ok := &self.released_sync.?; ok {
		producer_sync_destroy(released)
	}
	if handed, ok := self.handed.?; ok {
		ring_backend_destroy_handed(rb, handed)
	}
	if rb.vtable.destroy != nil {
		rb.vtable.destroy(&self.ring)
	}
	self^ = {}
}

// A backend's part of an `Exported_Target`: the images that it allocates
// and exports, and the host's textures over them, which a
// `Borrowed_Target` draws into.
//
// `E` is the exporter and `X` one generation's images, which go after the
// target that draws into them. `B`, `T`, `I`, `W` and `H` are the parameters
// of its `Ring_Backend`.
Exporter :: struct($E, $X, $B, $T, $I, $W, $H: typeid) {
	vtable: ^Exporter_VTable(E, X, B, T, I, W, H),
}

// The methods of `Exporter`, and the destroy procs of its types. The
// `exporter_<method>` procs document them.
Exporter_VTable :: struct($E, $X, $B, $T, $I, $W, $H: typeid) {
	// The table of `B`.
	ring:           Ring_Backend_VTable(B, T, I, W, H),
	make:           proc(
		backend: ^Renderer_Backend,
		ring: ^Exported_Ring,
		kind: Export_Kind,
		producer: Sync_Kind,
	) -> (
		exporter: E,
		err: Error,
	),
	// Returns memory from `allocator`.
	allocate:       proc(
		exporter: ^E,
		backend: ^Renderer_Backend,
		size: Size,
		allocator: runtime.Allocator,
	) -> (
		images: X,
		textures: T,
		err: Error,
	),
	// Takes ownership of `images`. nil destroys them.
	release_images: proc(gpu: ^Gpu, images: X),
	// Returns memory from `allocator`.
	frame:          proc(
		exporter: ^E,
		images: ^X,
		textures: ^T,
		slot: int,
		allocator: runtime.Allocator,
	) -> (
		frame: Exported_Frame,
		ok: bool,
	),
	// nil when `E` owns nothing.
	destroy:        proc(exporter: ^E),
	// nil when `X` owns nothing.
	destroy_images: proc(images: ^X),
}

// What allocates the images of `ring`, which the backend shares in
// `kind` and hands over with sync of the kind `producer`.
//
// Fails with `Error_Kind.Unsupported` when the backend can't export `kind`
// or hand frames over with `producer`.
exporter_make :: proc(
	ex: Exporter($E, $X, $B, $T, $I, $W, $H),
	backend: ^Renderer_Backend,
	ring: ^Exported_Ring,
	kind: Export_Kind,
	producer: Sync_Kind,
) -> (
	exporter: E,
	err: Error,
) {
	return ex.vtable.make(backend, ring, kind, producer)
}

// A generation of images of `size` pixels, and the textures over them
// that frames draw into.
//
// Returns memory from `allocator`; the destroy procs of `ex`'s table free it.
exporter_allocate :: proc(
	ex: Exporter($E, $X, $B, $T, $I, $W, $H),
	exporter: ^E,
	backend: ^Renderer_Backend,
	size: Size,
	allocator := context.allocator,
) -> (
	images: X,
	textures: T,
	err: Error,
) {
	return ex.vtable.allocate(exporter, backend, size, allocator)
}

// Lets go of `images`, which `gpu`'s frames drew into, once the work
// submitted so far is done. Takes ownership of `images`.
exporter_release_images :: proc(ex: Exporter($E, $X, $B, $T, $I, $W, $H), gpu: ^Gpu, images: X) {
	if ex.vtable.release_images != nil {
		ex.vtable.release_images(gpu, images)
		return
	}
	images := images
	if ex.vtable.destroy_images != nil {
		ex.vtable.destroy_images(&images)
	}
}

// The frame at `slot` of a generation of `images`, whose textures are
// `textures`.
//
// Returns memory from `allocator`; free with `exported_frame_destroy`.
exporter_frame :: proc(
	ex: Exporter($E, $X, $B, $T, $I, $W, $H),
	exporter: ^E,
	images: ^X,
	textures: ^T,
	slot: int,
	allocator := context.allocator,
) -> (
	frame: Exported_Frame,
	ok: bool,
) {
	return ex.vtable.frame(exporter, images, textures, slot, allocator)
}

// The table of `ex`'s ring backend.
@(private = "file")
exporter_ring :: proc(ex: Exporter($E, $X, $B, $T, $I, $W, $H)) -> Ring_Backend(B, T, I, W, H) {
	return Ring_Backend(B, T, I, W, H){vtable = &ex.vtable.ring}
}

// One generation of an exported ring's images, of one size, and the
// borrowed target that draws into them.
@(private = "file")
Generation :: struct($E, $X, $B, $T, $I, $W, $H: typeid) {
	// The table of `E`, whose destroy procs `generation_destroy` uses.
	table:  Exporter(E, X, B, T, I, W, H),
	// Goes before the images: destroying it without a tear-down waits, where
	// the backend must, for the frames that drew into them.
	target: Borrowed_Target(B, T, I, W, H), // Owned.
	// The images, until a tear-down hands them to the exporter.
	images: Maybe(X), // Owned.
}

// Returns memory from `allocator`; free with `generation_destroy`.
@(private = "file")
generation_make :: proc(
	ex: Exporter($E, $X, $B, $T, $I, $W, $H),
	exporter: ^E,
	backend: ^Renderer_Backend,
	size: Size,
	producer: Sync_Kind,
	allocator := context.allocator,
) -> (
	generation: Generation(E, X, B, T, I, W, H),
	err: Error,
) {
	images, textures := exporter_allocate(ex, exporter, backend, size, allocator) or_return
	target, made := borrowed_target_make(exporter_ring(ex), backend, textures, producer, allocator)
	if made != nil {
		gpu := renderer_backend_gpu(backend)
		exporter_release_images(ex, gpu, images)
		return {}, made
	}
	return Generation(E, X, B, T, I, W, H){table = ex, target = target, images = images}, nil
}

// Destroys the target, then the images.
@(private = "file")
generation_destroy :: proc(self: ^Generation($E, $X, $B, $T, $I, $W, $H)) {
	if self.table.vtable == nil {
		return
	}
	borrowed_target_destroy(&self.target)
	if images, ok := &self.images.?; ok && self.table.vtable.destroy_images != nil {
		self.table.vtable.destroy_images(images)
	}
	self^ = {}
}

// Tears the target down, and lets the exporter release the images
// once the frames that drew into them are done.
@(private = "file")
generation_tear_down :: proc(self: ^Generation($E, $X, $B, $T, $I, $W, $H), gpu: ^Gpu) {
	borrowed_target_tear_down(&self.target, gpu)
	if images, ok := self.images.?; ok {
		self.images = nil
		exporter_release_images(self.table, gpu, images)
	}
}

// Tears down a generation that goes, then destroys it.
@(private = "file")
generation_release :: proc(self: ^Generation($E, $X, $B, $T, $I, $W, $H), gpu: ^Gpu) {
	generation_tear_down(self, gpu)
	generation_destroy(self)
}

// Frames drawn into images of the target's own, which it exports, and
// queued for the host to acquire.
//
// The type parameters are `Exporter`'s. It implements `Frame_Target` through
// `frame_target`, and is held by value.
Exported_Target :: struct($E, $X, $B, $T, $I, $W, $H: typeid) {
	frame_target: Frame_Target,
	// The table of `E`.
	table:        Exporter(E, X, B, T, I, W, H),
	exporter:     E, // Owned.
	producer:     Sync_Kind,
	generations:  Generations(Generation(E, X, B, T, I, W, H)), // Owned.
	allocator:    runtime.Allocator,
}

// A target on `backend` that draws into `ring.depth` images of `size`
// pixels, exported as `kind`, and hands each frame over with sync of
// the kind `producer`.
//
// Fails as `exporter_make`, `exporter_allocate` and `borrowed_target_make`
// do.
//
// Returns memory from `allocator`; free with `exported_target_destroy`.
exported_target_make :: proc(
	ex: Exporter($E, $X, $B, $T, $I, $W, $H),
	backend: ^Renderer_Backend,
	ring: ^Exported_Ring,
	kind: Export_Kind,
	size: Size,
	producer: Sync_Kind,
	allocator := context.allocator,
) -> (
	target: Exported_Target(E, X, B, T, I, W, H),
	err: Error,
) {
	exporter := exporter_make(ex, backend, ring, kind, producer) or_return
	current, current_err := generation_make(ex, &exporter, backend, size, producer, allocator)
	if current_err != nil {
		if ex.vtable.destroy != nil {
			ex.vtable.destroy(&exporter)
		}
		return {}, current_err
	}
	destroy_generation :: proc(generation: ^Generation(E, X, B, T, I, W, H)) {
		generation_destroy(generation)
	}
	return Exported_Target(E, X, B, T, I, W, H) {
			frame_target = {vtable = exported_target_vtable(E, X, B, T, I, W, H)},
			table = ex,
			exporter = exporter,
			producer = producer,
			generations = generations_make(current, destroy_generation, allocator),
			allocator = allocator,
		},
		nil
}

// Destroys the exporter, then the generations.
exported_target_destroy :: proc(self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H)) {
	if self.table.vtable == nil {
		return
	}
	if self.table.vtable.destroy != nil {
		self.table.vtable.destroy(&self.exporter)
	}
	generations_destroy(&self.generations)
	self^ = {}
}

// Has the next frame draw into the image at `slot`.
exported_target_select :: proc(self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H), slot: int) {
	if current := generations_current(&self.generations); current != nil {
		borrowed_target_select(&current.target, slot)
	}
}

// The host gave the frame at `slot` back, once its reads reach
// `consumer`. A frame of an older generation lets go of its image,
// which no frame draws into again. Takes ownership of `consumer`.
//
// Fails as `borrowed_target_release` does.
exported_target_release :: proc(
	self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H),
	gpu: ^Gpu,
	slot: int,
	consumer: Consumer_Sync,
) -> Error {
	if released, retired := generations_give_back(&self.generations, slot); retired {
		if generation, gone := &released.?; gone {
			generation_release(generation, gpu)
		}
		consumer := consumer
		consumer_sync_destroy(&consumer)
		return nil
	}
	current := generations_current(&self.generations)
	if current == nil {
		consumer := consumer
		consumer_sync_destroy(&consumer)
		return nil
	}
	return borrowed_target_release(&current.target, gpu, slot, consumer)
}

// The host gave the frame at `slot` up without saying when its reads
// end.
exported_target_discard :: proc(self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H), gpu: ^Gpu, slot: int) {
	if released, retired := generations_give_back(&self.generations, slot); retired {
		if generation, gone := &released.?; gone {
			generation_release(generation, gpu)
		}
	} else if current := generations_current(&self.generations); current != nil {
		borrowed_target_discard(&current.target, gpu, slot)
	}
}

// Draws into images of `size` pixels from now on. The frames that the
// host holds, at `held` slots, keep their images. Returns whether the
// ring has new images, which it doesn't when they have `size` already.
//
// Fails as `exported_target_make` does, and the target then keeps its own
// images.
exported_target_resize :: proc(
	self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H),
	backend: ^Renderer_Backend,
	size: Size,
	held: []int,
) -> (
	renewed: bool,
	err: Error,
) {
	if current, ok := exported_target_size(self); ok && current == size {
		return false, nil
	}
	exported_target_renew(self, backend, size, held) or_return
	return true, nil
}

// Draws into new images of `size` pixels from now on, also when it has
// images of that size or none. The frames that the host holds, at
// `held` slots, keep their images.
//
// Fails as `exported_target_make` does, and the target then keeps the
// images it had.
exported_target_renew :: proc(
	self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H),
	backend: ^Renderer_Backend,
	size: Size,
	held: []int,
) -> Error {
	next := generation_make(self.table, &self.exporter, backend, size, self.producer, self.allocator) or_return
	gpu := renderer_backend_gpu(backend)
	if released, ok := generations_replace(&self.generations, next, held); ok {
		generation_release(&released, gpu)
	}
	return nil
}

// Lets go of the images that frames draw into, which the host holds no
// frame of, and frees them before it returns. Frames draw into none
// until `exported_target_renew`.
exported_target_release_images :: proc(self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H), gpu: ^Gpu) {
	if released, ok := generations_take_current(&self.generations); ok {
		generation_release(&released, gpu)
	}
	// A backend that frees images once a later submit finishes would
	// keep them until the next frame, which a released target doesn't
	// draw: a waited flush frees them now.
	if err := gpu_flush(gpu, .Until_Done); err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_RENDER,
			"Freeing an exported ring's images failed",
			{"error", gpu_error_text(err)},
		)
	}
}

// The size of the images that frames draw into; not `ok` once the target
// let go of them.
@(require_results)
exported_target_size :: proc(self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H)) -> (size: Size, ok: bool) {
	current := generations_current(&self.generations)
	if current == nil {
		return {}, false
	}
	return current.target.imports.size, true
}

// The images of the frame at `slot`: of the generation that the host
// holds it in.
//
// Returns memory from `allocator`; free with `exported_frame_destroy`.
@(require_results)
exported_target_image :: proc(
	self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H),
	slot: int,
	allocator := context.allocator,
) -> (
	frame: Exported_Frame,
	ok: bool,
) {
	generation := generations_retired(&self.generations, slot)
	if generation == nil {
		generation = generations_current(&self.generations)
	}
	if generation == nil {
		return {}, false
	}
	images := (&generation.images.?) or_return
	textures := (&generation.target.textures.?) or_return
	return exporter_frame(self.table, &self.exporter, images, textures, slot, allocator)
}

// The vtable of an `Exported_Target`'s `frame_target`. `destroy` is nil: the
// target is held by value.
@(private)
exported_target_vtable :: proc($E, $X, $B, $T, $I, $W, $H: typeid) -> ^Frame_Target_VTable {
	Self :: Exported_Target(E, X, B, T, I, W, H)
	begin_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (image: Frame_Image, ok: bool) {
		return exported_target_begin_frame(container_of(target, Self, "frame_target"), gpu)
	}
	end_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (handoff: Handoff, err: Error) {
		return exported_target_end_frame(container_of(target, Self, "frame_target"), gpu)
	}
	tear_down :: proc(target: ^Frame_Target, gpu: ^Gpu) {
		exported_target_tear_down(container_of(target, Self, "frame_target"), gpu)
	}
	@(static, rodata)
	vtable := Frame_Target_VTable {
		begin_frame = begin_frame,
		end_frame   = end_frame,
		tear_down   = tear_down,
	}
	return &vtable
}

@(private)
exported_target_begin_frame :: proc(
	self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H),
	gpu: ^Gpu,
) -> (
	image: Frame_Image,
	ok: bool,
) {
	current := generations_current(&self.generations)
	if current == nil {
		return {}, false
	}
	return borrowed_target_begin_frame(&current.target, gpu)
}

@(private)
exported_target_end_frame :: proc(
	self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H),
	gpu: ^Gpu,
) -> (
	handoff: Handoff,
	err: Error,
) {
	current := generations_current(&self.generations)
	if current == nil {
		return Handoff_Dropped{}, nil
	}
	handoff = borrowed_target_end_frame(&current.target, gpu) or_return
	if given, ok := handoff.(Handoff_Given_Back); ok {
		return Handoff_Queued{slot = given.slot, sync = given.sync}, nil
	}
	return handoff, nil
}

@(private)
exported_target_tear_down :: proc(self: ^Exported_Target($E, $X, $B, $T, $I, $W, $H), gpu: ^Gpu) {
	tear_down :: proc(generation: ^Generation(E, X, B, T, I, W, H), gpu: ^Gpu) {
		generation_tear_down(generation, gpu)
	}
	generations_clear(&self.generations, tear_down, gpu)
}
