package mln_gfx


import "mln:support"
import "mln:sys/platform"

// How a frame is drawn into a target: the target begins the frame, the
// renderer encodes the frame's passes into the textures the target gives it,
// and the target ends the frame, submitting the work and handing the image
// off. Each step takes the backend's `Gpu`, which the caller lends to all
// three.

// The textures of the backend's `Gpu` that a frame draws into.
Frame_Image :: struct {
	// In physical pixels.
	size:                          Size,
	color:                         Texture_Id,
	depth_stencil:                 Maybe(Texture_Id),
	// Whether the host reads `depth_stencil` after the frame, so the frame
	// stores it: false where it is the target's own, which nothing reads
	// after the frame, and the frame discards.
	keeps_depth:                   bool,
	// Whether `depth_stencil` can attach to another color texture for
	// offscreen layer compositing (`false` for an OpenGL default framebuffer).
	depth_attachable_to_any_color: bool,
	// Their formats, as the frame's pipelines name them.
	targets:                       Target_Formats,
}

// A frame read back: premultiplied RGBA, in rows from the top.
Frame_Pixels :: struct {
	// In physical pixels.
	size: Size,
	// Four bytes for each pixel, `size.width * 4` bytes for each row.
	// Owned.
	data: [dynamic]u8,
}

frame_pixels_destroy :: proc(p: ^Frame_Pixels) {
	delete(p.data)
	p^ = {}
}

// How one side of a shared texture waits for the other's GPU work on it.
// derive(Debug)
Sync_Kind :: enum u8 {
	// The work has finished, so there is nothing to wait for.
	Cpu_Complete,
	// A `GLsync` in the share group of both sides.
	Open_Gl_Fence,
	// The work went to the queue that both sides submit to, so work
	// submitted to it later runs after it.
	Queue_Order,
	// A timeline `VkSemaphore` and the value it reaches.
	Vulkan_Timeline_Semaphore,
	// A sync file descriptor, which signals once.
	Sync_Fd,
	// An `MTLSharedEvent` and the value it reaches.
	Metal_Shared_Event,
	// A shared handle to an `ID3D12Fence` and the value it reaches.
	D3d12_Fence,
}

// Every kind, from the one that waits least to the one that waits most:
// queue order waits for nothing, a GPU object makes only the GPU wait,
// a sync file crosses APIs, and a finished frame makes the CPU wait.
@(private)
SYNC_KIND_BY_PREFERENCE :: [7]Sync_Kind {
	.Queue_Order,
	.Open_Gl_Fence,
	.Vulkan_Timeline_Semaphore,
	.Metal_Shared_Event,
	.D3d12_Fence,
	.Sync_Fd,
	.Cpu_Complete,
}

// Whether a sync of this kind names an object to wait on.
@(require_results)
sync_kind_names_object :: proc(kind: Sync_Kind) -> bool {
	return !(kind == .Cpu_Complete || kind == .Queue_Order)
}

Sync_Kinds :: bit_set[Sync_Kind;u8]
#assert(size_of(Sync_Kinds) == size_of(u8))

SYNC_KINDS_NONE :: Sync_Kinds{}

// The kind of `kinds`, the ones a host accepts, that `supported` has and
// that waits least. A host that names none accepts a finished frame
// where `supported` has one, and queue order otherwise.
@(require_results)
sync_kinds_pick :: proc(kinds: Sync_Kinds, supported: Sync_Kinds) -> (picked: Sync_Kind, ok: bool) {
	accepted := kinds
	if accepted == {} {
		accepted = {.Cpu_Complete} if .Cpu_Complete in supported else {.Queue_Order}
	}
	for kind in SYNC_KIND_BY_PREFERENCE {
		if kind in accepted && kind in supported {
			return kind, true
		}
	}
	return {}, false
}

// The kinds of sync that a target and a host can use for the frames of a
// texture that they share.
Sync_Plan :: struct {
	// The kinds with which the host can wait for a frame.
	producer: Sync_Kinds,
	// The kinds with which the target can wait for the host's reads.
	consumer: Sync_Kinds,
}

// A point in one side's GPU work that the other side waits for before it
// uses a shared texture: the object to wait on, as an integer, for the
// kinds that name one, and the value a timeline reaches.
//
// For a producer sync returned by a frame, the target owns the underlying
// object; do not close or destroy the raw descriptor, handle, or GPU object.
// Native GPU sync objects (`VkSemaphore`, `MTLSharedEvent`, `GLsync`) and
// GPU-side synchronization follow the acquired-frame contract: valid until the
// frame is released or discarded, or until the target is cleared, replaced,
// abandoned, or destroyed. The target releases the sync file of a `Sync_Fd`
// with the frame, or at its teardown, but the frame's `Producer_Sync` holds a
// `Shared_Fd` of it: the descriptor stays open until that reference goes too,
// also across target teardown. Duplicate it when an importing API takes
// ownership. The handle of a `D3d12_Fence` is valid until target teardown.
Gpu_Sync :: struct {
	kind:   Sync_Kind,
	handle: u64,
	value:  u64,
}

// A reference-counted Unix file descriptor shared between a target and any
// frames that reference it.
//
// Each reference keeps the descriptor open, so borrowing it stays valid even
// after the target is resized, cleared, abandoned, or destroyed. Make one with
// `shared_fd_create`; share it with `support.arc_clone`; drop a reference with
// `support.arc_release`, the last of which closes the descriptor.
Shared_Fd :: struct {
	using arc: support.Arc,
	raw:       platform.FD, // Owned.
}

@(private = "file")
shared_fd_destroy :: proc(fd: ^Shared_Fd) {
	platform.fd_close(fd.raw)
}

// Wraps an owned Unix file descriptor for shared retention. Takes ownership
// of `fd`. Returns memory from `allocator`; free with `support.arc_release`.
@(require_results)
shared_fd_create :: proc(fd: platform.FD, allocator := context.allocator) -> ^Shared_Fd {
	return support.arc_create(Shared_Fd{raw = fd}, shared_fd_destroy, allocator)
}

// Whether they are the same raw descriptor number.
shared_fd_equal :: proc(a, b: ^Shared_Fd) -> bool {
	return a.raw == b.raw
}

// A Windows NT `HANDLE`, as an integer. Its frame's target owns it; do not
// close it.
Shared_Handle :: distinct u64

// The producer synchronization object handed off with a rendered frame.
//
// For OS-backed sync kinds (`Sync_Kind.Sync_Fd` on Unix), it holds a
// `Shared_Fd`, so that `producer_sync_gpu_sync` and the typed borrowed
// accessor (`producer_sync_as_fd`) always name the same live OS object.
Producer_Sync :: union #no_nil {
	Producer_Sync_Queue_Order,
	Producer_Sync_Cpu_Complete,
	Producer_Sync_Open_Gl_Fence,
	Producer_Sync_Vulkan_Timeline,
	Producer_Sync_Metal_Shared_Event,
	Producer_Sync_D3d12_Fence,
	^Shared_Fd, // Strong.
}

// The host's queue orders its work after the frame's.
Producer_Sync_Queue_Order :: struct {}

// The frame's work had completed when it was handed over.
Producer_Sync_Cpu_Complete :: struct {}

// A `GLsync` handle.
Producer_Sync_Open_Gl_Fence :: distinct u64

// A timeline semaphore handle, and the value that the frame signals.
Producer_Sync_Vulkan_Timeline :: struct {
	handle: u64,
	value:  u64,
}

// An `MTLSharedEvent` pointer, and the value that the frame signals.
Producer_Sync_Metal_Shared_Event :: struct {
	handle: u64,
	value:  u64,
}

// A shared handle to an `ID3D12Fence`, and the value that the frame signals.
Producer_Sync_D3d12_Fence :: struct {
	handle: Shared_Handle,
	value:  u64,
}

// A sync file gains a reference. Destroy the result with
// `producer_sync_destroy`.
producer_sync_clone :: proc(s: ^Producer_Sync) -> Producer_Sync {
	if fd, ok := s.(^Shared_Fd); ok {
		return support.arc_clone(fd)
	}
	return s^
}

producer_sync_destroy :: proc(s: ^Producer_Sync) {
	if fd, ok := s.(^Shared_Fd); ok {
		support.arc_release(fd)
	}
	s^ = {}
}

// Two sync files are equal by their descriptor's number.
producer_sync_equal :: proc(a, b: ^Producer_Sync) -> bool {
	if x, ok := a.(^Shared_Fd); ok {
		y, both := b.(^Shared_Fd)
		return both && shared_fd_equal(x, y)
	}
	return a^ == b^
}

// The raw `Gpu_Sync` view of this producer sync.
@(require_results)
producer_sync_gpu_sync :: proc(s: ^Producer_Sync) -> Gpu_Sync {
	switch k in s {
	case Producer_Sync_Queue_Order:
		return Gpu_Sync{kind = .Queue_Order}
	case Producer_Sync_Cpu_Complete:
		return Gpu_Sync{kind = .Cpu_Complete}
	case Producer_Sync_Open_Gl_Fence:
		return Gpu_Sync{kind = .Open_Gl_Fence, handle = u64(k)}
	case Producer_Sync_Vulkan_Timeline:
		return Gpu_Sync{kind = .Vulkan_Timeline_Semaphore, handle = k.handle, value = k.value}
	case Producer_Sync_Metal_Shared_Event:
		return Gpu_Sync{kind = .Metal_Shared_Event, handle = k.handle, value = k.value}
	case Producer_Sync_D3d12_Fence:
		return Gpu_Sync{kind = .D3d12_Fence, handle = u64(k.handle), value = k.value}
	case ^Shared_Fd:
		// The descriptor sign-extended.
		return Gpu_Sync{kind = .Sync_Fd, handle = u64(i64(k.raw))}
	}
	return {}
}

// Borrows the retained Unix sync file descriptor when this is a
// `Sync_Kind.Sync_Fd` sync: valid while `s` lives.
@(require_results)
producer_sync_as_fd :: proc(s: ^Producer_Sync) -> (fd: platform.FD, ok: bool) {
	shared := s.(^Shared_Fd) or_return
	return shared.raw, true
}

// What the host's reads of a frame's texture end with, which a target
// waits for before it draws into the texture again. The target takes the
// sync file, or the `GLsync` that `sync` names.
Consumer_Sync :: struct {
	// The kind, and the timeline or the `GLsync` with its value. A sync
	// file's descriptor is `sync_file`.
	sync:      Gpu_Sync,
	sync_file: Maybe(platform.FD), // Owned.
}

// Closes the sync file, ignoring a failure.
consumer_sync_destroy :: proc(self: ^Consumer_Sync) {
	if fd, ok := self.sync_file.?; ok {
		platform.fd_close(fd)
	}
	self^ = {}
}

// Where a frame's image went when its frame ended.
Handoff :: union #no_nil {
	// A window or surface shows it.
	Handoff_Presented,
	// The target keeps it, for its owner to read back.
	Handoff_Read_Back,
	// The host's texture at `slot` of its ring holds it, once the host
	// waits for `sync`. The object `sync` names stays the target's until
	// the host gives the slot back.
	Handoff_Given_Back,
	// The target's own image at `slot` of its exported ring holds it, for
	// the host to acquire and read once it waits for `sync`. The image and
	// the object `sync` names stay the target's until the host gives the
	// slot back.
	Handoff_Queued,
	// Nothing took it: the target had no image to hand off.
	Handoff_Dropped,
}

Handoff_Presented :: struct {}

Handoff_Read_Back :: struct {}

Handoff_Given_Back :: struct {
	slot: int,
	sync: Producer_Sync, // Owned.
}

Handoff_Queued :: struct {
	slot: int,
	sync: Producer_Sync, // Owned.
}

Handoff_Dropped :: struct {}

handoff_destroy :: proc(h: ^Handoff) {
	switch &x in h^ {
	case Handoff_Presented, Handoff_Read_Back, Handoff_Dropped:
	case Handoff_Given_Back:
		producer_sync_destroy(&x.sync)
	case Handoff_Queued:
		producer_sync_destroy(&x.sync)
	}
	h^ = {}
}

handoff_equal :: proc(a, b: ^Handoff) -> bool {
	switch &x in a^ {
	case Handoff_Presented:
		_, ok := b^.(Handoff_Presented)
		return ok
	case Handoff_Read_Back:
		_, ok := b^.(Handoff_Read_Back)
		return ok
	case Handoff_Given_Back:
		y, ok := b^.(Handoff_Given_Back)
		return ok && x.slot == y.slot && producer_sync_equal(&x.sync, &y.sync)
	case Handoff_Queued:
		y, ok := b^.(Handoff_Queued)
		return ok && x.slot == y.slot && producer_sync_equal(&x.sync, &y.sync)
	case Handoff_Dropped:
		_, ok := b^.(Handoff_Dropped)
		return ok
	}
	return false
}

// A target that a renderer draws frames into: a window's swapchain, or an
// image of the library's that is read back. It belongs to the thread that
// built it, and each call takes the `Gpu` of the backend it was built on, whose
// textures its frames are.
Frame_Target :: struct {
	vtable: ^Frame_Target_VTable,
}

// The procs of a kind of `Frame_Target`. Call them through `frame_target_<name>`,
// which stands in for a nil slot.
Frame_Target_VTable :: struct {
	begin_frame: proc(target: ^Frame_Target, gpu: ^Gpu) -> (image: Frame_Image, ok: bool),
	end_frame:   proc(target: ^Frame_Target, gpu: ^Gpu) -> (handoff: Handoff, err: Error),
	// Optional: without it the target ignores the size.
	resize:      proc(target: ^Frame_Target, gpu: ^Gpu, size: Size),
	tear_down:   proc(target: ^Frame_Target, gpu: ^Gpu),
	// Destroys the implementation and frees it; nil for a target held by
	// value.
	destroy:     proc(target: ^Frame_Target),
}

// Begins a frame, and returns the textures of `gpu` that the renderer
// draws it into; not `ok` when the target has nothing to draw into
// now: it has no surface, or the surface is hidden or out of date. The
// caller then skips the frame. Until `frame_target_end_frame`,
// each call returns the same image, so a caller may begin a frame and
// leave it for the next one.
frame_target_begin_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (image: Frame_Image, ok: bool) {
	return target.vtable.begin_frame(target, gpu)
}

// Submits the frame's work on `gpu` and hands the frame's image off, once
// the renderer has encoded the frame's passes.
//
// Returns `Handoff_Dropped` when there is no image to hand off (for
// example, no frame was begun, or the surface is occluded or out of date),
// and an error when flushing, synchronizing, or presenting the frame fails.
frame_target_end_frame :: proc(target: ^Frame_Target, gpu: ^Gpu) -> (handoff: Handoff, err: Error) {
	return target.vtable.end_frame(target, gpu)
}

// Draws the next frames at `size` physical pixels. A target whose
// textures the host or the target's owner sizes ignores it.
frame_target_resize :: proc(target: ^Frame_Target, gpu: ^Gpu, size: Size) {
	if target.vtable.resize == nil {
		return
	}
	target.vtable.resize(target, gpu, size)
}

// Destroys the target's textures of `gpu`, after which the target
// draws no more frames. A target destroyed without it leaves them to the
// `Gpu`, which frees them when it is destroyed.
frame_target_tear_down :: proc(target: ^Frame_Target, gpu: ^Gpu) {
	target.vtable.tear_down(target, gpu)
}
