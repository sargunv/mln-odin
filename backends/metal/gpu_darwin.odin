package mln_backends_metal

// The `mln_gfx.Gpu` interface on Metal.

import "base:intrinsics"
import "base:runtime"
import "core:container/queue"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import "mln:support"
import MTL "vendor:darwin/Metal"

// The entries of a stage's buffer argument table.
@(private)
MAX_BUFFERS :: 31

// The alignment Metal asks of a constant buffer's offset on a Mac with an
// Intel or AMD GPU, which Apple GPUs' 4 bytes divide.
@(private)
BUFFER_OFFSET_ALIGNMENT :: u32(256)

// The flushes whose uniform and storage buffers' windows may be in
// flight: those of the drawables of a `CAMetalLayer`.
@(private)
WINDOWS :: 3

// Size of each shared-memory page suballocated to small uniform and
// storage buffers (covering all `WINDOWS` copies).
@(private = "file")
SHARED_PAGE :: 256 << 10

// Size of each private-memory page suballocated to small vertex and index
// buffers.
@(private = "file")
PRIVATE_PAGE :: 1 << 20

// Which page pool a suballocated buffer belongs to.
@(private = "file")
Page_Kind :: enum {
	Shared,
	Private,
}

// A buffer, and what the checks read of it. Free it with `buffer_destroy`.
@(private)
Buffer :: struct {
	buffer:  ^MTL.Buffer, // Strong (+1).
	// Where this buffer starts in `buffer` (0 for dedicated allocations).
	offset:  int,
	usage:   mln_gfx.Buffer_Usage,
	// The size asked for, rounded up to a multiple of 4.
	size:    u64,
	// The windows of a uniform or storage buffer, which is in shared
	// memory; other buffers are private. Owned.
	windows: Maybe(mln_gfx.Buffer_Windows),
	// The page pool and slot when suballocated out of a shared page.
	slot:    Maybe(Buffer_Slot),
}

// A slot of a page pool.
@(private = "file")
Buffer_Slot :: struct {
	kind:      Page_Kind,
	page_slot: mln_gfx.Page_Slot,
}

@(private)
buffer_destroy :: proc(self: ^Buffer) {
	self.buffer->release()
	if windows, ok := &self.windows.?; ok {
		mln_gfx.buffer_windows_destroy(windows)
	}
	self^ = {}
}

// Copies `bytes_` into the shared `buffer` at `offset`.
@(private = "file")
copy_shared :: proc(buffer: ^MTL.Buffer, offset: int, bytes_: []u8) {
	assert(offset + len(bytes_) <= int(buffer->length()))
	// The buffer is shared and holds the range, which no command buffer in
	// flight reads (`metal_gpu_open_window`, `metal_gpu_stage`).
	mem.copy_non_overlapping(rawptr(uintptr(buffer->contents()) + uintptr(offset)), raw_data(bytes_), len(bytes_))
}

@(private)
Texture :: struct {
	texture:    ^MTL.Texture, // Strong (+1).
	format:     mln_gfx.Texture_Format,
	copy_src:   bool,
	mipmapped:  bool,
	transient:  bool,
	// The events that the next flush whose passes draw into it, or that
	// reads it back, waits for: of `metal_gpu_wait_before_using`. Owned.
	waits:      [dynamic]Texture_Wait,
	// What an imported plane holds until the GPU no longer reads it.
	keep_alive: ^mln_gfx.Gpu_Image, // Strong; nil for none.
}

// An event, and the value to wait for.
@(private = "file")
Texture_Wait :: struct {
	event: ^MTL.Event, // Strong (+1).
	value: u64,
}

@(private)
texture_destroy :: proc(self: ^Texture) {
	self.texture->release()
	for wait in self.waits {
		wait.event->release()
	}
	delete(self.waits)
	support.arc_release(self.keep_alive)
	self^ = {}
}

// A program's library functions, and what they read.
@(private)
Shader :: struct {
	program:           ^mln_gfx.Program, // Borrowed: static.
	vertex:            ^MTL.Function, // Strong (+1).
	// The attribute indexes that `vertex` reads, by bit.
	active_attributes: u32,
	fragment:          ^MTL.Function, // Strong (+1); nil for none.
	table:             Shader_Table,
}

@(private)
shader_destroy :: proc(self: ^Shader) {
	self.vertex->release()
	self.fragment->release()
	shader_table_destroy(&self.table)
	self^ = {}
}

// Where a shader's functions read what they read, and what the checks
// read of it. Free it with `shader_table_destroy`.
@(private)
Shader_Table :: struct {
	bindings: [dynamic]Shader_Table_Binding, // Owned.
	reads:    [dynamic]mln_gfx.Shader_Binding, // Owned.
}

// What a shader reads, and where.
@(private)
Shader_Table_Binding :: struct {
	resource: Resource,
	slot:     Slot,
}

@(private)
shader_table_destroy :: proc(self: ^Shader_Table) {
	delete(self.bindings)
	delete(self.reads)
	self^ = {}
}

// What a shader reads from its bindings.
@(private)
Resource :: union #no_nil {
	// `globalIndex`, set with `setVertexBytes`.
	Resource_Global_Index,
	// The buffer at a uniform or storage buffer id.
	Resource_Buffer,
	// The texture at a slot of the program.
	Resource_Texture,
	// The sampler of the texture at a slot of the program.
	Resource_Sampler,
}
@(private)
Resource_Global_Index :: struct {}
@(private)
Resource_Buffer :: distinct mln_gfx.Buffer_Binding
@(private)
Resource_Texture :: distinct mln_gfx.Texture_Slot
@(private)
Resource_Sampler :: distinct mln_gfx.Texture_Slot

@(private)
Pipeline :: struct {
	state:         ^MTL.RenderPipelineState, // Strong (+1).
	depth_stencil: ^MTL.DepthStencilState, // Strong (+1).
	primitive:     MTL.PrimitiveType,
	cull:          MTL.CullMode,
	winding:       MTL.Winding,
	tags:          mln_gfx.Pipeline_Tags,
}

@(private)
pipeline_destroy :: proc(self: ^Pipeline) {
	self.state->release()
	self.depth_stencil->release()
	self^ = {}
}

// Where a stage's argument table takes a resource.
@(private)
Slot :: struct {
	index:    int,
	vertex:   bool,
	fragment: bool,
}

// What a shader's draws bind, at the indexes its functions read them. Free
// it with `bindings_destroy`.
@(private)
Bindings :: struct {
	// The buffers, their offsets, and the bytes between their windows, 0
	// for a buffer without. Owned.
	buffers:      [dynamic]Bindings_Buffer,
	textures:     [dynamic]Bindings_Texture, // Owned.
	samplers:     [dynamic]Bindings_Sampler, // Owned.
	// Where the functions read `globalIndex`.
	global_index: Maybe(Slot),
	tags:         mln_gfx.Bindings_Tags,
}

// A buffer bound at a slot: `offset` bytes in, with a further `stride` for each
// window.
@(private = "file")
Bindings_Buffer :: struct {
	slot:   Slot,
	buffer: ^MTL.Buffer, // Strong (+1).
	offset: int,
	stride: int,
}

@(private = "file")
Bindings_Texture :: struct {
	slot:    Slot,
	texture: ^MTL.Texture, // Strong (+1).
}

@(private = "file")
Bindings_Sampler :: struct {
	slot:    Slot,
	sampler: ^MTL.SamplerState, // Strong (+1).
}

@(private)
bindings_destroy :: proc(self: ^Bindings) {
	for buffer in self.buffers {
		buffer.buffer->release()
	}
	delete(self.buffers)
	for texture in self.textures {
		texture.texture->release()
	}
	delete(self.textures)
	for sampler in self.samplers {
		sampler.sampler->release()
	}
	delete(self.samplers)
	self^ = {}
}

// One vertex or instance buffer bound by a `Geometry`.
@(private)
Vertex_Buffer :: struct {
	index:  int,
	buffer: ^MTL.Buffer, // Strong (+1).
	// Where the logical buffer starts in `buffer`.
	base:   int,
	// Where the vertex slice starts in the logical buffer.
	offset: int,
	stride: int,
	step:   mln_gfx.Vertex_Step,
}

@(private)
vertex_buffer_destroy :: proc(self: ^Vertex_Buffer) {
	self.buffer->release()
	self^ = {}
}

// The byte offset at which a vertex or instance buffer starts when
// emulating `base_vertex` / `first_instance` on devices without hardware
// support.
@(private = "file")
shifted_offset :: proc(vb: ^Vertex_Buffer, offsets: mln_gfx.Draw_Offsets) -> (offset: int, err: mln_gfx.Gpu_Error) {
	first := int(offsets.base_vertex) if vb.step == .Vertex else int(offsets.first_instance)
	if first == 0 {
		return vb.base + vb.offset, nil
	}
	shifted, shifted_overflow := intrinsics.overflow_mul(vb.stride, first)
	start, start_overflow := intrinsics.overflow_add(shifted, vb.offset)
	total, total_overflow := intrinsics.overflow_add(start, vb.base)
	if shifted_overflow || start_overflow || total_overflow || start < 0 {
		return 0, mln_gfx.Gpu_Error_Unsupported("a draw from a base vertex or instance")
	}
	return total, nil
}

// The vertex buffers, at their buffer indexes and from their offsets, and
// the index buffer, of draws. Free it with `geometry_destroy`.
@(private)
Geometry :: struct {
	vertex_buffers: [dynamic]Vertex_Buffer, // Owned.
	index_buffer:   ^MTL.Buffer, // Strong (+1).
	index_offset:   int,
	tags:           mln_gfx.Geometry_Tags,
}

@(private)
geometry_destroy :: proc(self: ^Geometry) {
	support.destroy_list(&self.vertex_buffers, vertex_buffer_destroy)
	self.index_buffer->release()
	self^ = {}
}

// A texture's texels, copied into shared memory.
@(private)
Readback :: struct {
	buffer: ^MTL.Buffer, // Strong (+1).
	// The bytes of the texels, at the start of `buffer`.
	len:    int,
	// The number of the command buffer that copies them.
	number: u64,
}

@(private)
readback_destroy :: proc(self: ^Readback) {
	self.buffer->release()
	self^ = {}
}

// The open pass's encoder, and what the draws in it set so far.
//
// The geometry key includes, when emulating base vertex/instance offsets
// on devices without `base_vertex_instance`, the `mln_gfx.Draw_Offsets`
// whose offsets are currently bound.
@(private)
Open_Pass :: struct {
	encoder:      ^MTL.RenderCommandEncoder, // Strong (+1).
	state:        mln_gfx.Pass_State(Open_Pass_Geometry),
	bound:        Bound,
	formats:      Attachment_Formats,
	sample_count: int,
}

// The geometry that the pass's last draw bound, and the offsets it bound it at.
@(private = "file")
Open_Pass_Geometry :: struct {
	geometry: mln_gfx.Geometry_Id,
	offsets:  mln_gfx.Draw_Offsets,
}

@(private)
open_pass_destroy :: proc(self: ^Open_Pass) {
	self.encoder->release()
	bound_destroy(&self.bound)
	self^ = {}
}

// What the encoder holds of what the pass's draws set, so a draw sets only
// what differs: nil where unknown, as when the encoder begins or after a
// custom layer used it.
@(private)
Bound :: struct {
	vertex:        Stage_Bound,
	fragment:      Stage_Bound,
	depth_stencil: ^MTL.DepthStencilState, // Strong (+1); nil where unknown.
	cull:          Maybe(MTL.CullMode),
	winding:       Maybe(MTL.Winding),
}

@(private)
bound_destroy :: proc(self: ^Bound) {
	stage_bound_destroy(&self.vertex)
	stage_bound_destroy(&self.fragment)
	self.depth_stencil->release()
	self^ = {}
}

// What currently occupies one entry of a stage's buffer argument table:
// nil where unknown.
@(private)
Bound_Buffer :: union {
	Bound_Buffer_Buffer,
	u32,
}
@(private)
Bound_Buffer_Buffer :: struct {
	buffer: ^MTL.Buffer, // Strong (+1).
	offset: int,
}

@(private)
bound_buffer_destroy :: proc(self: ^Bound_Buffer) {
	if buffer, ok := self.(Bound_Buffer_Buffer); ok {
		buffer.buffer->release()
	}
	self^ = nil
}

// How a requested buffer binding compares with the slot's current binding.
@(private)
Buffer_Bind :: enum {
	Same,
	Offset_Only,
	Changed,
}

// A stage's argument tables, by index. Metal's tables hold at least as
// many textures and samplers; an index past these is never recorded, so
// it's set every time.
@(private)
Stage_Bound :: struct {
	buffers:  [MAX_BUFFERS]Bound_Buffer,
	textures: [31]^MTL.Texture, // each Strong (+1); nil where unknown
	samplers: [16]^MTL.SamplerState, // each Strong (+1); nil where unknown
}

@(private)
stage_bound_destroy :: proc(self: ^Stage_Bound) {
	support.destroy_all(self.buffers[:], bound_buffer_destroy)
	for texture in self.textures {
		texture->release()
	}
	for sampler in self.samplers {
		sampler->release()
	}
	self^ = {}
}

// Records `buffer` at `offset` in `index` of `table` and reports whether
// the encoder needs a full bind, an offset-only update, or nothing.
@(private)
record_buffer :: proc(table: ^[MAX_BUFFERS]Bound_Buffer, index: int, buffer: ^MTL.Buffer, offset: int) -> Buffer_Bind {
	if index < 0 || index >= len(table) {
		return .Changed
	}
	entry := &table[index]
	if held, ok := &entry.(Bound_Buffer_Buffer); ok && held.buffer == buffer {
		if held.offset == offset {
			return .Same
		}
		held.offset = offset
		return .Offset_Only
	}
	bound_buffer_destroy(entry)
	entry^ = Bound_Buffer_Buffer{buffer->retain(), offset}
	return .Changed
}

// Records `global_index` bytes in `index` of `table`, returning whether the
// slot held something else.
@(private)
record_global_index :: proc(table: ^[MAX_BUFFERS]Bound_Buffer, index: int, global_index: u32) -> bool {
	if index < 0 || index >= len(table) {
		return true
	}
	entry := &table[index]
	if held, ok := entry.(u32); ok && held == global_index {
		return false
	}
	bound_buffer_destroy(entry)
	entry^ = global_index
	return true
}

// Records `object` in `index` of `table`, returning whether the table held
// something else there. The table's entries are each Strong (+1).
@(private)
record_object :: proc(table: []^$O, index: int, object: ^O) -> bool {
	if index < 0 || index >= len(table) {
		return true
	}
	entry := &table[index]
	if entry^ != nil && entry^ == object {
		return false
	}
	(^NS.Object)(entry^)->release()
	entry^ = (^O)((^NS.Object)(object)->retain())
	return true
}

// A copy out of staging memory, from offset `from` in `staging`. Free it
// with `upload_destroy`.
@(private = "file")
Upload :: union #no_nil {
	Upload_Buffer,
	Upload_Texture,
}
@(private = "file")
Upload_Buffer :: struct {
	staging: ^MTL.Buffer, // Strong (+1).
	from:    int,
	to:      ^MTL.Buffer, // Strong (+1).
	offset:  int,
	size:    int,
}
@(private = "file")
Upload_Texture :: struct {
	staging:       ^MTL.Buffer, // Strong (+1).
	from:          int,
	to:            ^MTL.Texture, // Strong (+1).
	region:        mln_gfx.Texture_Region,
	bytes_per_row: int,
}

@(private = "file")
upload_destroy :: proc(self: ^Upload) {
	switch &upload in self {
	case Upload_Buffer:
		upload.staging->release()
		upload.to->release()
		upload = {}
	case Upload_Texture:
		upload.staging->release()
		upload.to->release()
		upload = {}
	}
}

// Encodes `copies` into `command_buffer`.
@(private = "file")
encode_uploads :: proc(command_buffer: ^MTL.CommandBuffer, copies: []Upload) {
	blit := command_buffer->blitCommandEncoder()
	if blit == nil {
		return
	}
	for upload in copies {
		// The write checked each copy's range against its destination, and
		// `metal_gpu_stage` put its data at `from`.
		switch copy_ in upload {
		case Upload_Buffer:
			blit->copyFromBuffer(
				copy_.staging,
				NS.UInteger(copy_.from),
				copy_.to,
				NS.UInteger(copy_.offset),
				NS.UInteger(copy_.size),
			)
		case Upload_Texture:
			width, height := NS.UInteger(copy_.region.size.width), NS.UInteger(copy_.region.size.height)
			blit->copyFromBuffer(
				copy_.staging,
				NS.UInteger(copy_.from),
				NS.UInteger(copy_.bytes_per_row),
				NS.UInteger(copy_.bytes_per_row) * height,
				MTL.Size{width = width, height = height, depth = 1},
				copy_.to,
				0,
				0,
				MTL.Origin{x = NS.UInteger(copy_.region.x), y = NS.UInteger(copy_.region.y), z = 0},
			)
		}
	}
	blit->endEncoding()
}

// Whether `error` is a command buffer's failure that leaves the device
// unusable or missing uploaded state: Metal rejected it, which it does to one
// committed while an iOS app is in the background, the GPU was removed or
// access to it revoked, or the command buffer faulted on its memory.
@(private, require_results)
is_device_loss :: proc(error: ^NS.Error) -> bool {
	if !error->domain()->isEqualToString(MTL.CommandBufferErrorDomain) {
		return false
	}
	code, fits := support.try_int_cast(uint, error->code())
	if !fits {
		return false
	}
	#partial switch MTL.CommandBufferError(code) {
	case .NotPermitted, .PageFault, .AccessRevoked, .DeviceRemoved:
		return true
	}
	return false
}

// Whether a committed command buffer has finished, which its completed
// handler sets.
//
// The handler, not the command buffer's `status`, says when what the
// command buffer uses may be freed: the status reads `Completed` before
// the handlers run, and Metal's API validation counts the command
// buffer's unretained references until it runs its own handler, so a
// resource freed on the status alone can fail validation.
@(private)
Completion_State :: union #no_nil {
	Completion_State_Pending,
	Completion_State_Done,
}
@(private)
Completion_State_Pending :: struct {}
// Completed, with the GPU error message when the status is `.Error`. Owned, by
// the completion's allocator.
@(private)
Completion_State_Done :: distinct Maybe(string)

// Frees the message of a `Done` state, leaving `Pending`.
@(private)
completion_state_destroy :: proc(self: ^Completion_State, allocator: runtime.Allocator) {
	if done, ok := self.(Completion_State_Done); ok {
		if message, has := Maybe(string)(done).?; has {
			delete(message, allocator)
		}
	}
	self^ = Completion_State_Pending{}
}

// Shared by a `Metal_Gpu` and its command buffer's completed handler, which
// runs on Metal's thread. Make one with
// `support.arc_create(Completion{}, completion_destroy, allocator)`. Crosses
// threads.
@(private)
Completion :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	state:     Completion_State, // guarded by mutex
	changed:   sync.Cond,
}

@(private)
completion_destroy :: proc(self: ^Completion) {
	completion_state_destroy(&self.state, self.allocator)
}

@(private)
completion_is_done :: proc(self: ^Completion) -> bool {
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	_, done := self.state.(Completion_State_Done)
	return done
}

// Blocks until the completed handler has run.
@(private)
completion_wait :: proc(self: ^Completion) {
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	for {
		_ = self.state.(Completion_State_Pending) or_break
		sync.cond_wait(&self.changed, &self.mutex)
	}
}

// Marks the command buffer finished, with `error`'s message, which it
// copies.
@(private)
completion_set :: proc(self: ^Completion, error: Maybe(string)) {
	message: Maybe(string)
	if text, ok := error.?; ok {
		message = strings.clone(text, self.allocator)
	}
	sync.mutex_lock(&self.mutex)
	previous := self.state
	self.state = Completion_State_Done(message)
	sync.mutex_unlock(&self.mutex)
	completion_state_destroy(&previous, self.allocator)
	sync.cond_broadcast(&self.changed)
}

// Takes the error message, once. Returns memory from `allocator`.
@(private)
completion_take_error :: proc(self: ^Completion, allocator := context.allocator) -> Maybe(string) {
	sync.mutex_lock(&self.mutex)
	taken: Maybe(string)
	if done, ok := &self.state.(Completion_State_Done); ok {
		taken = Maybe(string)(done^)
		done^ = nil
	}
	sync.mutex_unlock(&self.mutex)
	message, ok := taken.?
	if !ok {
		return nil
	}
	copied := strings.clone(message, allocator)
	delete(message, self.allocator)
	return copied
}

when ODIN_TEST {
	// A test's hook into each command buffer before it's committed.
	@(private)
	Before_Commit :: support.Closure(proc(env: rawptr, command_buffer: ^MTL.CommandBuffer))
	// A nil `call` is none.
	@(private = "file")
	Metal_Gpu_Before_Commit :: Before_Commit
} else {
	@(private = "file")
	Metal_Gpu_Before_Commit :: struct {}
}

when FEATURE_BENCH {
	@(private = "file")
	Metal_Gpu_Timer :: Maybe(Timer)
} else {
	@(private = "file")
	Metal_Gpu_Timer :: struct {}
}

// A `mln_gfx.Gpu` on a Metal `Device`.
//
// Draws encode into a render encoder of the frame's command buffer at
// once. Uniform and storage buffers are in shared memory, with a window
// for each of the last three flushes, which writes reach at once. Other
// writes go into staging pages, which the frame's command buffer copies
// in ahead of the next work encoded outside a pass. Command buffers keep
// what they use alive, so a destroyed resource goes once the command
// buffers that use it do. Each call that encodes commands or compiles a
// pipeline drains an autorelease pool of its own.
//
// Make it with `metal_gpu_make`, use it through `gpu`, and free it with
// `metal_gpu_destroy`. It must not move while `gpu` is in use.
Metal_Gpu :: struct {
	gpu:                  mln_gfx.Gpu,
	device:               Device, // Owned.
	caps:                 mln_gfx.Caps,
	// Whether draws may offset their base vertex and instance, by the
	// device's GPU family.
	base_vertex_instance: bool,
	// Whether a transient texture lives in tile memory alone
	// (`.Memoryless`).
	supports_memoryless:  bool,
	buffers:              mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer), // Owned.
	textures:             mln_gfx.Slot_Map(mln_gfx.Texture_Id, Texture), // Owned.
	samplers:             mln_gfx.Slot_Map(mln_gfx.Sampler_Id, Metal_Gpu_Sampler), // Owned.
	shaders:              mln_gfx.Slot_Map(mln_gfx.Shader_Id, Shader), // Owned.
	// The functions of each key whose compile `prepare_shader` started,
	// until `create_shader` takes them, one for each key. Owned.
	prepared:             [dynamic]Metal_Gpu_Prepared,
	layout_tags:          mln_gfx.Layout_Tags, // Owned.
	// One for each depth and stencil state and kind of attachment. Owned.
	depth_stencil_states: [dynamic]Metal_Gpu_Depth_Stencil_State,
	pipelines:            mln_gfx.Slot_Map(mln_gfx.Pipeline_Id, Pipeline), // Owned.
	bindings:             mln_gfx.Slot_Map(mln_gfx.Bindings_Id, Bindings), // Owned.
	geometries:           mln_gfx.Slot_Map(mln_gfx.Geometry_Id, Geometry), // Owned.
	dependents:           mln_gfx.Dependents, // Owned.
	// The copies of the writes that the frame's command buffer doesn't
	// make yet. Owned.
	uploads:              [dynamic]Upload,
	// The memory that `uploads` copy from, by the number of the command
	// buffer that copies. Each Strong (+1).
	staging:              mln_gfx.Staging_Pages(^MTL.Buffer),
	// Shared-memory pages suballocated to small uniform and storage
	// buffers. Each Strong (+1).
	shared_pages:         mln_gfx.Pages(^MTL.Buffer),
	// Private-memory pages suballocated to small vertex and index buffers.
	// Each Strong (+1).
	private_pages:        mln_gfx.Pages(^MTL.Buffer),
	// The windows of uniform and storage buffers across flushes.
	windows:              mln_gfx.Window_Ring, // Owned.
	// The command buffer of the passes since the last flush.
	frame:                ^MTL.CommandBuffer, // Strong (+1); nil for none.
	// Producer textures copied into this frame, dropped once its command
	// buffer finishes. Owned.
	frame_leases:         [dynamic]^mln_gfx.Gpu_Image,
	pass:                 Maybe(Open_Pass),
	// The number of command buffers committed so far, one for each flush
	// that had work.
	submitted:            u64,
	// The committed command buffers whose completed handlers may not have
	// run, by their number, oldest first. Owned.
	in_flight:            queue.Queue(Metal_Gpu_In_Flight),
	// The first GPU fault reported by a retired command buffer, drained on
	// the next flush or readback. Owned.
	pending_error:        Maybe(string),
	readbacks:            mln_gfx.Slot_Map(mln_gfx.Readback_Id, Readback), // Owned.
	// The events the frame's command buffer waits for, once made, with
	// their values: those of the textures it uses. Owned.
	waits:                [dynamic]Metal_Gpu_Wait,
	// The events the next flush signals, with their values. Owned.
	signals:              [dynamic]Metal_Gpu_Signal,
	// The drawables the next flush presents. Each Strong (+1).
	presents:             [dynamic]^MTL.Drawable,
	// What destroyed imported planes held while already-submitted command
	// buffers (up to the recorded serial) may still read them. Planes
	// destroyed while a command buffer is open attach to `frame_leases` so
	// the command buffer's completion handler drops them immediately.
	// Owned.
	keep_alives:          [dynamic]Metal_Gpu_Keep_Alive,
	// Called with each command buffer just before it's committed (tests).
	before_commit:        Metal_Gpu_Before_Commit,
	// The timestamps of each pass, where the device samples them (bench).
	timer:                Metal_Gpu_Timer,
	allocator:            runtime.Allocator,
}

// A sampler, and whether it compares.
@(private = "file")
Metal_Gpu_Sampler :: struct {
	sampler:  ^MTL.SamplerState, // Strong (+1).
	compares: bool,
}

@(private = "file")
metal_gpu_sampler_destroy :: proc(self: ^Metal_Gpu_Sampler) {
	self.sampler->release()
	self^ = {}
}

// A shader that is compiling ahead of its first draw.
@(private = "file")
Metal_Gpu_Prepared :: struct {
	key:       mln_gfx.Shader_Key, // Owned.
	functions: mln_gfx.Prepared(Functions_Result), // Owned.
}

// A depth-stencil state, and what it was made for: `has_stencil` says whether the
// attachment has a stencil part, nil without an attachment.
@(private = "file")
Metal_Gpu_Depth_Stencil_State :: struct {
	depth:       mln_gfx.Depth_State,
	stencil:     mln_gfx.Stencil_State,
	has_stencil: Maybe(bool),
	state:       ^MTL.DepthStencilState, // Strong (+1).
}

// A submission that has not been seen to finish.
@(private)
Metal_Gpu_In_Flight :: struct {
	number:     u64,
	completion: ^Completion, // Strong.
}

// An event, and the value that the next command buffer waits for.
@(private = "file")
Metal_Gpu_Wait :: struct {
	event: ^MTL.Event, // Strong (+1).
	value: u64,
}

// An event, and the value that the next command buffer signals.
@(private = "file")
Metal_Gpu_Signal :: struct {
	event: ^MTL.Event, // Strong (+1).
	value: u64,
}

// An image that is held until a submission finishes.
@(private = "file")
Metal_Gpu_Keep_Alive :: struct {
	number: u64,
	image:  ^mln_gfx.Gpu_Image, // Owned.
}

// The `Gpu` vtable of `Metal_Gpu`.
@(private = "file", rodata)
metal_gpu_vtable := mln_gfx.Gpu_VTable {
	caps                  = metal_gpu_caps,
	create_buffer         = metal_gpu_create_buffer,
	write_buffer          = metal_gpu_write_buffer,
	create_texture        = metal_gpu_create_texture,
	write_texture         = metal_gpu_write_texture,
	copy_texture          = metal_gpu_copy_texture,
	generate_mipmaps      = metal_gpu_generate_mipmaps,
	create_sampler        = metal_gpu_create_sampler,
	create_shader         = metal_gpu_create_shader,
	prepare_shader        = metal_gpu_prepare_shader,
	prepares_shaders      = metal_gpu_prepares_shaders,
	create_pipeline       = metal_gpu_create_pipeline,
	create_bindings       = metal_gpu_create_bindings,
	create_geometry       = metal_gpu_create_geometry,
	import_sampled_planes = metal_gpu_import_sampled_planes,
	destroy               = metal_gpu_gpu_destroy,
	begin_pass            = metal_gpu_begin_pass,
	draw                  = metal_gpu_draw,
	lend                  = metal_gpu_lend,
	end_pass              = metal_gpu_end_pass,
	flush                 = metal_gpu_flush,
	read_texture          = metal_gpu_read_texture,
	take_readback         = metal_gpu_take_readback,
}

// The `Gpu` of `device`, which it clones. Returns memory from `allocator`;
// free with `metal_gpu_destroy`.
@(require_results)
metal_gpu_make :: proc(device: ^Device, allocator := context.allocator) -> Metal_Gpu {
	mtl_device := device.device
	modern := mtl_device->supportsFamily(.Apple3) || mtl_device->supportsFamily(.Mac2)
	sample_counts := mln_gfx.Sample_Counts{.One}
	for count in ([?]mln_gfx.Sample_Count{.Two, .Four, .Eight}) {
		if mtl_device->supportsTextureSampleCount(1 << NS.UInteger(count)) {
			sample_counts += {count}
		}
	}
	caps := mln_gfx.Caps {
		buffer_offset_alignment   = BUFFER_OFFSET_ALIGNMENT,
		max_texture_size          = modern ? 16384 : 8192,
		half_float_render_targets = true,
		clip_depth                = .Zero_To_One,
		framebuffer_origin        = .Top_Left,
		stencil_clear             = .Draw,
		cpu_rasterizer            = false,
		max_line_width            = 1.0,
		// The pulled quads draw in segments of their index buffer, past the
		// first from a first instance, which older GPUs don't take.
		binds_vertex_buffers      = modern,
		shader_tile_clip          = false,
		sample_counts             = sample_counts,
	}
	release_buffer :: proc(buffer: ^^MTL.Buffer) {
		buffer^->release()
	}
	in_flight: queue.Queue(Metal_Gpu_In_Flight)
	queue.init(&in_flight, allocator = allocator)
	when FEATURE_BENCH {
		timer: Metal_Gpu_Timer = timer_make(mtl_device, allocator)
	} else {
		timer: Metal_Gpu_Timer
	}
	return Metal_Gpu {
		gpu = mln_gfx.Gpu{vtable = &metal_gpu_vtable},
		device = device_clone(device),
		caps = caps,
		base_vertex_instance = modern,
		supports_memoryless = mtl_device->supportsFamily(.Apple1),
		buffers = mln_gfx.slot_map_make(mln_gfx.Buffer_Id, Buffer, buffer_destroy, allocator),
		textures = mln_gfx.slot_map_make(mln_gfx.Texture_Id, Texture, texture_destroy, allocator),
		samplers = mln_gfx.slot_map_make(mln_gfx.Sampler_Id, Metal_Gpu_Sampler, metal_gpu_sampler_destroy, allocator),
		shaders = mln_gfx.slot_map_make(mln_gfx.Shader_Id, Shader, shader_destroy, allocator),
		prepared = make([dynamic]Metal_Gpu_Prepared, allocator),
		layout_tags = mln_gfx.layout_tags_make(allocator),
		depth_stencil_states = make([dynamic]Metal_Gpu_Depth_Stencil_State, allocator),
		pipelines = mln_gfx.slot_map_make(mln_gfx.Pipeline_Id, Pipeline, pipeline_destroy, allocator),
		bindings = mln_gfx.slot_map_make(mln_gfx.Bindings_Id, Bindings, bindings_destroy, allocator),
		geometries = mln_gfx.slot_map_make(mln_gfx.Geometry_Id, Geometry, geometry_destroy, allocator),
		dependents = mln_gfx.dependents_make(allocator),
		uploads = make([dynamic]Upload, allocator),
		staging = mln_gfx.staging_pages_make(^MTL.Buffer, allocator),
		shared_pages = mln_gfx.pages_make(^MTL.Buffer, SHARED_PAGE, release_buffer, allocator),
		private_pages = mln_gfx.pages_make(^MTL.Buffer, PRIVATE_PAGE, release_buffer, allocator),
		windows = mln_gfx.window_ring_make(WINDOWS, allocator),
		frame_leases = make([dynamic]^mln_gfx.Gpu_Image, allocator),
		in_flight = in_flight,
		readbacks = mln_gfx.slot_map_make(mln_gfx.Readback_Id, Readback, readback_destroy, allocator),
		waits = make([dynamic]Metal_Gpu_Wait, allocator),
		signals = make([dynamic]Metal_Gpu_Signal, allocator),
		presents = make([dynamic]^MTL.Drawable, allocator),
		keep_alives = make([dynamic]Metal_Gpu_Keep_Alive, allocator),
		timer = timer,
		allocator = allocator,
	}
}

// Takes a texture made elsewhere, such as a drawable's or a host's, as a
// texture of this backend, of `format`, whose pixel format it has (a
// `Depth32Float_Stencil8` texture is of either depth and stencil format).
// Its usage is what its `MTLTextureUsage` allows. Destroying it drops this
// backend's reference.
//
// Fails with `Gpu_Error_Invalid` for a texture of another pixel format.
metal_gpu_import_texture :: proc(
	self: ^Metal_Gpu,
	texture: ^MTL.Texture,
	format: mln_gfx.Texture_Format,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	if texture->pixelFormat() != pixel_format(format) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("a texture of MTLPixelFormat(%d) imported as %s", uint(texture->pixelFormat()), mln_gfx.texture_format_debug_names[format]))
	}
	return mln_gfx.slot_map_insert(
			&self.textures,
			Texture {
				texture = texture->retain(),
				format = format,
				copy_src = true,
				waits = make([dynamic]Texture_Wait, self.allocator),
			},
		),
		nil
}

// Has the next pass that draws into `texture`, or the next readback of
// it, wait for `event` to reach `value` before its commands run. The
// flushes before it don't wait.
metal_gpu_wait_before_using :: proc(
	self: ^Metal_Gpu,
	texture: mln_gfx.Texture_Id,
	event: ^MTL.Event,
	value: u64,
) -> mln_gfx.Gpu_Error {
	entry := mln_gfx.slot_map_get(&self.textures, texture)
	if entry == nil {
		return mln_gfx.Gpu_Error_Unknown_Id("texture")
	}
	append(&entry.waits, Texture_Wait{event->retain(), value})
	return nil
}

// Has the frame's command buffer wait for what `textures` wait for.
@(private = "file")
metal_gpu_take_waits :: proc(self: ^Metal_Gpu, textures: []mln_gfx.Texture_Id) {
	for id in textures {
		if texture := mln_gfx.slot_map_get(&self.textures, id); texture != nil {
			for wait in texture.waits {
				append(&self.waits, Metal_Gpu_Wait{wait.event, wait.value})
			}
			clear(&texture.waits)
		}
	}
	if self.frame != nil {
		for wait in self.waits {
			self.frame->encodeWaitForEvent(wait.event, wait.value)
			wait.event->release()
		}
		clear(&self.waits)
	}
}

// Whether the next flush has events to wait for or signal, or drawables to
// present.
@(private = "file")
metal_gpu_has_sync :: proc(self: ^Metal_Gpu) -> bool {
	return len(self.waits) > 0 || len(self.signals) > 0 || len(self.presents) > 0
}

// Forgets the command buffers whose completed handlers have run, records
// any GPU fault they reported, and frees the staging and page memory they
// leave that later flushes don't reuse.
@(private)
metal_gpu_retire :: proc(self: ^Metal_Gpu) {
	metal_gpu_retire_with(self, true)
}

@(private = "file")
staging_release :: proc(memory: ^MTL.Buffer) {
	memory->release()
}

@(private = "file")
metal_gpu_retire_with :: proc(self: ^Metal_Gpu, drop_idle: bool) {
	for queue.len(self.in_flight) > 0 && completion_is_done(queue.front(&self.in_flight).completion) {
		entry := queue.pop_front(&self.in_flight)
		if error, ok := completion_take_error(entry.completion, self.allocator).?; ok {
			support.log_event(.Error, LOG_TARGET_RENDER, "Metal command buffer failed", {"error", error})
			if self.pending_error == nil {
				self.pending_error = error
			} else {
				delete(error, self.allocator)
			}
		}
		support.arc_release(entry.completion)
	}
	finished := metal_gpu_finished(self)
	mln_gfx.staging_pages_trim(&self.staging, finished, staging_release)
	mln_gfx.pages_release(&self.shared_pages, finished, drop_idle)
	mln_gfx.pages_release(&self.private_pages, finished, drop_idle)
	kept := 0
	for &keep_alive in self.keep_alives {
		if keep_alive.number > finished {
			self.keep_alives[kept] = keep_alive
			kept += 1
		} else {
			support.arc_release(keep_alive.image)
		}
	}
	resize(&self.keep_alives, kept)
	when FEATURE_BENCH {
		if timer, ok := &self.timer.?; ok {
			timer_finished(timer, finished)
		}
	}
}

// Has the next flush signal `event` with `value` once its commands are
// done. A flush without passes signals it too.
metal_gpu_signal_after_next_submit :: proc(self: ^Metal_Gpu, event: ^MTL.Event, value: u64) {
	append(&self.signals, Metal_Gpu_Signal{event->retain(), value})
}

// Has the next flush present `drawable` once its commands are done.
metal_gpu_present_after_next_submit :: proc(self: ^Metal_Gpu, drawable: ^MTL.Drawable) {
	append(&self.presents, drawable->retain())
}

// The GPU fault that a retired command buffer reported, once, or nil. Its text
// is in temp memory.
@(private = "file")
metal_gpu_take_pending_error :: proc(self: ^Metal_Gpu) -> mln_gfx.Gpu_Error {
	error, ok := self.pending_error.?
	if !ok {
		return nil
	}
	defer delete(error, self.allocator)
	self.pending_error = nil
	return mln_gfx.Gpu_Error_Invalid(strings.clone(error, context.temp_allocator))
}

// The number of the last command buffer known to have finished, as every
// one before it has (see `Completion`).
@(private = "file")
metal_gpu_finished :: proc(self: ^Metal_Gpu) -> u64 {
	if queue.len(self.in_flight) == 0 {
		return self.submitted
	}
	return queue.front(&self.in_flight).number - 1
}

// Blocks until the command buffers up to number `number` finish.
@(private = "file")
metal_gpu_wait_for :: proc(self: ^Metal_Gpu, number: u64) {
	for i in 0 ..< queue.len(self.in_flight) {
		entry := queue.get(&self.in_flight, i)
		if entry.number > number {
			break
		}
		completion_wait(entry.completion)
	}
}

// Copies `data` into staging memory that the next flush's copies read, at
// an offset that every texel size divides: the memory, Strong (+1), and
// the offset.
@(private = "file")
metal_gpu_stage :: proc(self: ^Metal_Gpu, data: []u8) -> (staging: ^MTL.Buffer, from: int, err: mln_gfx.Gpu_Error) {
	device := self.device.device
	new_staging :: proc(size: u64, device: ^MTL.Device) -> (memory: ^MTL.Buffer, err: mln_gfx.Gpu_Error) {
		memory = device->newBufferWithLength(NS.UInteger(size), {})
		if memory == nil {
			return nil, mln_gfx.Gpu_Error_Invalid("Metal made no staging buffer")
		}
		return memory, nil
	}
	// The next flush's command buffer copies it.
	memory, offset := mln_gfx.staging_pages_take(
		&self.staging,
		self.submitted + 1,
		metal_gpu_finished(self),
		u64(len(data)),
		16,
		new_staging,
		device,
	) or_return
	copy_shared(memory^, int(offset), data)
	return memory^->retain(), int(offset), nil
}

// The window of uniform and storage buffers that the flush being recorded
// reads. Its first call in a flush waits for the flushes that read the
// window before, then brings the window up to date.
@(private = "file")
metal_gpu_open_window :: proc(self: ^Metal_Gpu) -> int {
	serial := self.submitted + 1
	if window, ok := mln_gfx.window_ring_opened(&self.windows, serial); ok {
		return window
	}
	metal_gpu_wait_for(self, intrinsics.saturating_sub(serial, u64(WINDOWS)))
	visit :: proc(
		id: mln_gfx.Buffer_Id,
		sync_: ^mln_gfx.Window_Sync,
		buffers: ^mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer),
	) {
		entry := mln_gfx.slot_map_get(buffers, id)
		if entry == nil {
			return
		}
		if windows, ok := &entry.windows.?; ok {
			if at, bytes_, stale := mln_gfx.window_sync_sync(sync_, windows); stale {
				copy_shared(entry.buffer, entry.offset + at, bytes_)
			}
		}
	}
	return mln_gfx.window_ring_activate(&self.windows, serial, visit, &self.buffers)
}

// The command buffer of the work since the last flush, which waits for
// the events the textures it uses wait for. Outside a pass, it first makes
// the copies of the writes it doesn't make yet, so that the work encoded
// next reads them. Strong (+1): the caller releases it.
@(private = "file")
metal_gpu_frame :: proc(self: ^Metal_Gpu) -> (frame: ^MTL.CommandBuffer, err: mln_gfx.Gpu_Error) {
	if self.frame != nil {
		frame = self.frame->retain()
	} else {
		frame = metal_gpu_command_buffer(self, "frame") or_return
		for wait in self.waits {
			frame->encodeWaitForEvent(wait.event, wait.value)
			wait.event->release()
		}
		clear(&self.waits)
		self.frame = frame->retain()
	}
	if self.pass == nil && len(self.uploads) > 0 {
		encode_uploads(frame, self.uploads[:])
		support.destroy_all(self.uploads[:], upload_destroy)
		clear(&self.uploads)
	}
	return frame, nil
}

// A command buffer of the queue, labelled `label`. Strong (+1): the caller
// releases it.
@(private = "file")
metal_gpu_command_buffer :: proc(
	self: ^Metal_Gpu,
	label: string,
) -> (
	command_buffer: ^MTL.CommandBuffer,
	err: mln_gfx.Gpu_Error,
) {
	command_buffer = self.device.queue->commandBuffer()
	if command_buffer == nil {
		return nil, mln_gfx.Gpu_Error_Invalid("the command queue gave no command buffer")
	}
	command_buffer->retain()
	label_ := NS.to_ns_string(label)
	defer label_->release()
	command_buffer->setLabel(label_)
	return command_buffer, nil
}

// The captures of a command buffer's completed handler, which frees them.
@(private = "file")
Commit_Env :: struct {
	completion: ^Completion, // Strong.
	leases:     [dynamic]^mln_gfx.Gpu_Image, // Owned.
	loss:       ^Device_Lost, // Strong.
	// The allocator of this struct and of the completion: the process's,
	// as Metal's thread frees them after any owner may be gone.
	allocator:  runtime.Allocator,
}

// Commits `command_buffer`, which a completed handler marks finished.
@(private = "file")
metal_gpu_commit :: proc(self: ^Metal_Gpu, command_buffer: ^MTL.CommandBuffer) {
	when ODIN_TEST {
		if self.before_commit.call != nil {
			self.before_commit.call(self.before_commit.env, command_buffer)
		}
	}
	allocator := support.process_allocator()
	completion := support.arc_create(Completion{}, completion_destroy, allocator)
	env := new_clone(
		Commit_Env {
			completion = support.arc_clone(completion),
			leases = self.frame_leases,
			loss = device_loss(&self.device),
			allocator = allocator,
		},
		allocator,
	)
	self.frame_leases = make([dynamic]^mln_gfx.Gpu_Image, self.allocator)
	handler := intrinsics.objc_block(
		env,
		proc "c" (cb: ^MTL.CommandBuffer, env: ^Commit_Env) {
			context = support.thread_context(env.allocator)
			support.autorelease_scope()
			// Metal's thread frees nothing of the default temp allocator when it
			// ends.
			temp := runtime.Arena {
				backing_allocator  = env.allocator,
				minimum_block_size = 4096,
			}
			defer runtime.arena_destroy(&temp)
			context.temp_allocator = runtime.arena_allocator(&temp)
			for lease in env.leases {
				support.arc_release(lease)
			}
			delete(env.leases)
			error: Maybe(string)
			if cb->status() == .Error {
				ns_error := cb->error()
				message := "Metal command buffer failed"
				if ns_error != nil {
					message = strings.clone(ns_error->localizedDescription()->odinString(), context.temp_allocator)
				}
				// A rejected or faulted command buffer leaves the device
				// unusable or its objects without what it would have uploaded.
				if ns_error != nil && is_device_loss(ns_error) {
					_ = device_lost_set(env.loss, fmt.tprintf("Metal command buffer device loss: %s", message))
				}
				error = message
			}
			support.arc_release(env.loss)
			completion := env.completion
			free(env, env.allocator)
			completion_set(completion, error)
			support.arc_release(completion)
		},
	)
	command_buffer->addCompletedHandler(handler)
	command_buffer->commit()
	self.submitted += 1
	queue.push_back(&self.in_flight, Metal_Gpu_In_Flight{self.submitted, completion})
}

// Commits the frame's command buffer, which makes the copies of the writes
// made so far and signals and presents what the next flush does. Call it
// in an autorelease pool, outside a pass.
@(private = "file")
metal_gpu_commit_frame :: proc(self: ^Metal_Gpu) -> mln_gfx.Gpu_Error {
	metal_gpu_retire(self)
	if self.frame == nil && len(self.uploads) == 0 && !metal_gpu_has_sync(self) {
		return nil
	}
	frame := metal_gpu_frame(self) or_return
	defer frame->release()
	self.frame->release()
	self.frame = nil
	for signal in self.signals {
		frame->encodeSignalEvent(signal.event, signal.value)
		signal.event->release()
	}
	clear(&self.signals)
	for drawable in self.presents {
		frame->presentDrawable(drawable)
		drawable->release()
	}
	clear(&self.presents)
	metal_gpu_commit(self, frame)
	when FEATURE_BENCH {
		if timer, ok := &self.timer.?; ok {
			timer_committed(timer, self.submitted)
		}
	}
	return nil
}

// The frame's command buffer, to encode native commands such as an
// overlay's into after the work recorded so far; nothing is committed yet.
// Fails while a pass is open. Strong (+1): the caller releases it.
@(private)
metal_gpu_native_commands :: proc(self: ^Metal_Gpu) -> (command_buffer: ^MTL.CommandBuffer, err: mln_gfx.Gpu_Error) {
	if self.pass != nil {
		return nil, mln_gfx.open_pass("a flush")
	}
	support.autorelease_scope()
	return metal_gpu_frame(self)
}

// Drops what `texture` still waits for, which no flush takes now. Returns
// whether it waited for something, which no pass took.
@(private)
metal_gpu_forget_waits :: proc(self: ^Metal_Gpu, texture: mln_gfx.Texture_Id) -> bool {
	entry := mln_gfx.slot_map_get(&self.textures, texture)
	if entry == nil {
		return false
	}
	waited := len(entry.waits) != 0
	for wait in entry.waits {
		wait.event->release()
	}
	clear(&entry.waits)
	return waited
}

// Has the next flush wait for what `texture` still waits for
// (`metal_gpu_wait_before_using`), as when nothing of a frame used it.
@(private)
metal_gpu_take_waits_into_next_submit :: proc(self: ^Metal_Gpu, texture: mln_gfx.Texture_Id) {
	metal_gpu_take_waits(self, {texture})
}

// The texture of `id`. Borrowed: valid until the textures change.
@(private)
metal_gpu_texture :: proc(self: ^Metal_Gpu, id: mln_gfx.Texture_Id) -> (texture: ^Texture, err: mln_gfx.Gpu_Error) {
	texture = mln_gfx.slot_map_get(&self.textures, id)
	if texture == nil {
		return nil, mln_gfx.Gpu_Error_Unknown_Id("texture")
	}
	return texture, nil
}

// The depth-stencil state of `depth` and `stencil`, for attachments of
// `format`, made on first use. Metal rejects a depth or stencil test
// without the attachment, so a state for one without them tests nothing.
// Strong (+1): the caller releases it.
@(private = "file")
metal_gpu_depth_stencil_state :: proc(
	self: ^Metal_Gpu,
	depth: mln_gfx.Depth_State,
	stencil: mln_gfx.Stencil_State,
	format: Maybe(mln_gfx.Texture_Format),
) -> (
	state: ^MTL.DepthStencilState,
	err: mln_gfx.Gpu_Error,
) {
	stencil_key: Maybe(bool)
	if f, ok := format.?; ok {
		stencil_key = mln_gfx.texture_format_has_stencil(f)
	}
	for entry in self.depth_stencil_states {
		if entry.depth == depth && entry.stencil == stencil && entry.has_stencil == stencil_key {
			return entry.state->retain(), nil
		}
	}
	descriptor := MTL.DepthStencilDescriptor.alloc()->init()
	defer descriptor->release()
	if has_stencil, ok := stencil_key.?; ok {
		descriptor->setDepthCompareFunction(map_compare_func(depth.compare))
		descriptor->setDepthWriteEnabled(depth.write)
		if has_stencil {
			face := MTL.StencilDescriptor.alloc()->init()
			defer face->release()
			face->setStencilCompareFunction(map_compare_func(mln_gfx.test_func(stencil.test)))
			face->setReadMask(mln_gfx.test_masked(stencil.test) or_else max(u32))
			face->setWriteMask(stencil.write_mask)
			face->setStencilFailureOperation(map_operation(stencil.fail))
			face->setDepthFailureOperation(map_operation(stencil.depth_fail))
			face->setDepthStencilPassOperation(map_operation(stencil.pass))
			descriptor->setFrontFaceStencil(face)
			descriptor->setBackFaceStencil(face)
		}
	}
	state = self.device.device->newDepthStencilStateWithDescriptor(descriptor)
	if state == nil {
		return nil, mln_gfx.Gpu_Error_Invalid("Metal made no depth-stencil state")
	}
	append(&self.depth_stencil_states, Metal_Gpu_Depth_Stencil_State{depth, stencil, stencil_key, state})
	return state->retain(), nil
}

// The pipeline of `desc`. Free it with `pipeline_destroy`.
@(private = "file")
metal_gpu_make_pipeline :: proc(
	self: ^Metal_Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	made: Pipeline,
	err: mln_gfx.Gpu_Error,
) {
	state := &desc.state
	primitive, known := primitive_type(state.primitive)
	if !known {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s primitives", mln_gfx.draw_mode_type_debug_names[state.primitive]))
	}
	depth_stencil := metal_gpu_depth_stencil_state(
		self,
		state.depth,
		state.stencil,
		desc.targets.depth_stencil,
	) or_return
	defer if err != nil {
		depth_stencil->release()
	}
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	name := shader.program.name
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for &layout, i in desc.vertex_buffers {
		layouts[i] = &layout
	}
	vertex_descriptor_, _ := vertex_descriptor(
		shader.program,
		shader.active_attributes,
		layouts,
		context.temp_allocator,
	) or_return
	defer vertex_descriptor_->release()

	descriptor := MTL.RenderPipelineDescriptor.alloc()->init()
	defer descriptor->release()
	label := NS.to_ns_string(name)
	defer label->release()
	descriptor->setLabel(label)
	descriptor->setVertexFunction(shader.vertex)
	descriptor->setFragmentFunction(shader.fragment)
	descriptor->setVertexDescriptor(vertex_descriptor_)
	sample_count := max(desc.targets.sample_count, 1)
	if !mln_gfx.sample_counts_contains(self.caps.sample_counts, sample_count) {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s: sample count %d not supported", name, sample_count))
	}
	descriptor->setRasterSampleCount(NS.UInteger(sample_count))
	// A pipeline without a color target leaves the attachment's format
	// invalid, and Metal discards what the fragment function writes.
	if format, ok := desc.targets.color.?; ok {
		set_color_target(descriptor, pixel_format(format), state.blend, state.color_mask)
	}
	if format, ok := desc.targets.depth_stencil.?; ok {
		descriptor->setDepthAttachmentPixelFormat(pixel_format(format))
		if mln_gfx.texture_format_has_stencil(format) {
			descriptor->setStencilAttachmentPixelFormat(pixel_format(format))
		}
	}
	pipeline_state, pipeline_err := self.device.device->newRenderPipelineStateWithDescriptor(descriptor)
	if pipeline_state == nil {
		description := "" if pipeline_err == nil else pipeline_err->localizedDescription()->odinString()
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", name, description))
	}

	cull := state.cull
	tags := mln_gfx.Pipeline_Tags {
		shader  = desc.shader,
		layout  = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		targets = desc.targets,
	}
	return Pipeline {
			state = pipeline_state,
			depth_stencil = depth_stencil,
			primitive = primitive,
			cull = cull.enabled ? map_cull_mode(cull.side) : .None,
			winding = map_winding_mode(cull.winding),
			tags = tags,
		},
		nil
}

// Begins `pass` in `command_buffer`, and returns its encoder, Strong (+1).
@(private = "file")
metal_gpu_begin_render_pass :: proc(
	self: ^Metal_Gpu,
	command_buffer: ^MTL.CommandBuffer,
	pass: ^mln_gfx.Pass_Desc,
) -> (
	encoder: ^MTL.RenderCommandEncoder,
	err: mln_gfx.Gpu_Error,
) {
	descriptor := MTL.RenderPassDescriptor.alloc()->init()
	defer descriptor->release()
	if attachment, ok := pass.color.?; ok {
		texture := (metal_gpu_texture(self, attachment.texture) or_return).texture
		color := descriptor->colorAttachments()->objectAtIndexedSubscript(0)
		color->setTexture(texture)
		switch value in attachment.load {
		case mln_gfx.Load_Op_Load:
			color->setLoadAction(.Load)
		case mln_gfx.Rgba:
			color->setLoadAction(.Clear)
			color->setClearColor(
				MTL.ClearColor{red = f64(value.r), green = f64(value.g), blue = f64(value.b), alpha = f64(value.a)},
			)
		}
		resolve_target, resolves := attachment.resolve_target.?
		if resolves {
			color->setResolveTexture((metal_gpu_texture(self, resolve_target) or_return).texture)
		}
		color->setStoreAction(color_store_action(attachment.store, resolves))
	}
	if attachment, ok := pass.depth_stencil.?; ok {
		texture := (metal_gpu_texture(self, attachment.texture) or_return).texture
		depth := descriptor->depthAttachment()
		depth->setTexture(texture)
		switch value in attachment.depth {
		case mln_gfx.Load_Op_Load:
			depth->setLoadAction(.Load)
		case f32:
			depth->setLoadAction(.Clear)
			depth->setClearDepth(f64(value))
		}
		depth->setStoreAction(store_action(attachment.depth_store))
		if has_stencil(texture->pixelFormat()) {
			stencil := descriptor->stencilAttachment()
			stencil->setTexture(texture)
			switch value in attachment.stencil {
			case mln_gfx.Load_Op_Load:
				stencil->setLoadAction(.Load)
			case u32:
				stencil->setLoadAction(.Clear)
				stencil->setClearStencil(value)
			}
			stencil->setStoreAction(store_action(attachment.stencil_store))
		}
	}
	when FEATURE_BENCH {
		if timer, ok := &self.timer.?; ok {
			timer_time(timer, descriptor)
		}
	}
	encoder = command_buffer->renderCommandEncoderWithDescriptor(descriptor)
	if encoder == nil {
		return nil, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: Metal made no render encoder", pass.label))
	}
	encoder->retain()
	label := NS.to_ns_string(pass.label)
	defer label->release()
	encoder->setLabel(label)
	return encoder, nil
}

@(private = "file")
metal_gpu_caps :: proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
	self := container_of(gpu, Metal_Gpu, "gpu")
	return &self.caps
}

@(private = "file")
metal_gpu_create_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Buffer_Desc,
) -> (
	id: mln_gfx.Buffer_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	too_large :: proc(desc: ^mln_gfx.Buffer_Desc) -> mln_gfx.Gpu_Error {
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: buffer of %d bytes is too large", desc.label, desc.size))
	}
	// Not `ok` where the multiple is past a u64.
	next_multiple_of :: proc(x: u64, alignment: u64) -> (u64, bool) {
		rem := x % alignment
		if rem == 0 {
			return x, true
		}
		sum, overflow := intrinsics.overflow_add(x, alignment - rem)
		return sum, !overflow
	}
	size, size_fits := next_multiple_of(max(desc.size, 4), 4)
	if !size_fits {
		return {}, too_large(desc)
	}
	device := self.device.device
	max_length := u64(device->maxBufferLength())
	label := NS.to_ns_string(desc.label)
	defer label->release()
	buffer: ^MTL.Buffer
	offset: int
	windows: Maybe(mln_gfx.Buffer_Windows)
	slot: Maybe(Buffer_Slot)
	if desc.usage == .Uniform || desc.usage == .Storage {
		stride, stride_fits := next_multiple_of(size, u64(BUFFER_OFFSET_ALIGNMENT))
		if !stride_fits {
			return {}, too_large(desc)
		}
		total, overflow := intrinsics.overflow_mul(stride, WINDOWS)
		if overflow || total > max_length {
			return {}, too_large(desc)
		}
		length := int(total)
		buffer_windows := mln_gfx.window_ring_make_buffer(
			&self.windows,
			size,
			u64(BUFFER_OFFSET_ALIGNMENT),
			self.allocator,
		)
		defer if err != nil {
			mln_gfx.buffer_windows_destroy(&buffer_windows)
		}
		if length <= SHARED_PAGE / 4 {
			if mln_gfx.pages_has_retired(&self.shared_pages) {
				metal_gpu_retire_with(self, false)
			}
			make_page :: proc(page_size: int, device: ^MTL.Device) -> (buffer: ^MTL.Buffer, err: mln_gfx.Gpu_Error) {
				buffer = device->newBufferWithLength(NS.UInteger(page_size), {})
				if buffer == nil {
					return nil, mln_gfx.Gpu_Error_Invalid(
						fmt.tprintf("Metal made no shared buffer page of %d bytes", page_size),
					)
				}
				page_label := NS.to_ns_string("shared buffer page")
				defer page_label->release()
				buffer->setLabel(page_label)
				return buffer, nil
			}
			page, page_slot := mln_gfx.pages_allocate(
				&self.shared_pages,
				length,
				int(BUFFER_OFFSET_ALIGNMENT),
				make_page,
				device,
			) or_return
			buffer = page->retain()
			offset = page_slot.range.start
			slot = Buffer_Slot{.Shared, page_slot}
		} else {
			buffer = device->newBufferWithLength(NS.UInteger(length), {})
			if buffer == nil {
				return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: Metal made no buffer of %d bytes", desc.label, length))
			}
			buffer->setLabel(label)
		}
		// The windows start out holding their zeroed contents. The buffer is
		// shared and `[offset..offset + length]` is exclusively owned by this
		// allocation (no command buffer in flight reads it).
		mem.zero(rawptr(uintptr(buffer->contents()) + uintptr(offset)), length)
		windows = buffer_windows
	} else {
		if size > max_length {
			return {}, too_large(desc)
		}
		length := int(size)
		if length <= PRIVATE_PAGE / 4 {
			if mln_gfx.pages_has_retired(&self.private_pages) {
				metal_gpu_retire_with(self, false)
			}
			// A vertex buffer may also bind as a storage buffer for pulled
			// quads.
			alignment := desc.usage == .Vertex ? int(BUFFER_OFFSET_ALIGNMENT) : 4
			make_page :: proc(page_size: int, device: ^MTL.Device) -> (buffer: ^MTL.Buffer, err: mln_gfx.Gpu_Error) {
				buffer = device->newBufferWithLength(NS.UInteger(page_size), {.StorageModePrivate})
				if buffer == nil {
					return nil, mln_gfx.Gpu_Error_Invalid(
						fmt.tprintf("Metal made no private buffer page of %d bytes", page_size),
					)
				}
				page_label := NS.to_ns_string("private buffer page")
				defer page_label->release()
				buffer->setLabel(page_label)
				return buffer, nil
			}
			page, page_slot := mln_gfx.pages_allocate(
				&self.private_pages,
				length,
				alignment,
				make_page,
				device,
			) or_return
			buffer = page->retain()
			offset = page_slot.range.start
			slot = Buffer_Slot{.Private, page_slot}
		} else {
			buffer = device->newBufferWithLength(NS.UInteger(length), {.StorageModePrivate})
			if buffer == nil {
				return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: Metal made no buffer of %d bytes", desc.label, length))
			}
			buffer->setLabel(label)
		}
	}
	return mln_gfx.slot_map_insert(
			&self.buffers,
			Buffer{buffer = buffer, offset = offset, usage = desc.usage, size = size, windows = windows, slot = slot},
		),
		nil
}

@(private = "file")
metal_gpu_write_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	buffer: mln_gfx.Buffer_Id,
	offset: u64,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
	mln_gfx.check_write(offset, len(data), entry.size) or_return
	offset_, size := int(offset), len(data)
	if windows, ok := &entry.windows.?; ok {
		if !mln_gfx.buffer_windows_matches(windows, offset_, data) {
			window := metal_gpu_open_window(self)
			at, bytes_ := mln_gfx.window_ring_write(&self.windows, buffer, windows, window, offset_, data)
			copy_shared(entry.buffer, entry.offset + at, bytes_)
		}
	} else if size > 0 {
		staging, from := metal_gpu_stage(self, data) or_return
		append(
			&self.uploads,
			Upload_Buffer {
				staging = staging,
				from = from,
				to = entry.buffer->retain(),
				offset = entry.offset + offset_,
				size = size,
			},
		)
	}
	return nil
}

@(private = "file")
metal_gpu_create_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Texture_Desc,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	width, height := desc.size.width, desc.size.height
	max_size := self.caps.max_texture_size
	if !(1 <= width && width <= max_size) || !(1 <= height && height <= max_size) {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s: a %dx%d texture", desc.label, width, height))
	}
	sample_count := mln_gfx.check_samples(desc, self.caps.sample_counts) or_return
	mip_levels := mln_gfx.check_mips(desc) or_return
	descriptor := texture_descriptor(pixel_format(desc.format), desc.size)
	defer descriptor->release()
	if sample_count > 1 {
		descriptor->setTextureType(._2DMultisample)
		descriptor->setSampleCount(NS.UInteger(sample_count))
	}
	// The count is the full chain's for the size, or 1.
	descriptor->setMipmapLevelCount(NS.UInteger(mip_levels))
	usage: MTL.TextureUsage
	if desc.usage.sampled {
		usage += {.ShaderRead}
	}
	if desc.usage.render_target {
		usage += {.RenderTarget}
	}
	descriptor->setUsage(usage)
	descriptor->setStorageMode(.Memoryless if self.supports_memoryless && desc.usage.transient else .Private)
	texture := self.device.device->newTextureWithDescriptor(descriptor)
	if texture == nil {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: Metal made no texture", desc.label))
	}
	label := NS.to_ns_string(desc.label)
	defer label->release()
	texture->setLabel(label)
	return mln_gfx.slot_map_insert(
			&self.textures,
			Texture {
				texture = texture,
				format = desc.format,
				copy_src = desc.usage.copy_src,
				mipmapped = desc.mipmapped,
				transient = desc.usage.transient,
				waits = make([dynamic]Texture_Wait, self.allocator),
			},
		),
		nil
}

@(private = "file")
metal_gpu_write_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	region := region
	entry := metal_gpu_texture(self, texture) or_return
	if entry.keep_alive != nil {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	native := entry.texture
	if .ShaderRead not_in native->usage() {
		return mln_gfx.Gpu_Error_Invalid("a write to a texture that isn't sampled")
	}
	format := entry.format
	size := mln_gfx.Size {
		width  = u32(native->width()),
		height = u32(native->height()),
	}
	bytes_per_row := mln_gfx.texture_region_write_bytes_per_row(&region, size, format, data) or_return
	if len(data) != 0 {
		staging, from := metal_gpu_stage(self, data) or_return
		append(
			&self.uploads,
			Upload_Texture {
				staging = staging,
				from = from,
				to = native->retain(),
				region = region,
				bytes_per_row = bytes_per_row,
			},
		)
	}
	return nil
}

@(private = "file")
metal_gpu_copy_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	source: mln_gfx.Copy_Source,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("copying an image")
	}
	src: ^MTL.Texture // Strong (+1).
	ready_event: ^MTL.Event // Strong (+1); nil for none.
	ready_value: u64
	external, is_external := source.(^mln_gfx.Gpu_Image)
	if id, is_own := source.(mln_gfx.Texture_Id); is_own {
		from := metal_gpu_texture(self, id) or_return
		if !from.copy_src || from.format != .Rgba8_Unorm || from.texture->sampleCount() != 1 {
			return mln_gfx.Gpu_Error_Invalid("incompatible Metal source")
		}
		src = from.texture->retain()
	} else if image, is_image := as_metal_image(external); is_image {
		src = image.texture->retain()
		if ready, ok := image.ready.?; ok {
			ready_event, ready_value = ready.event->retain(), ready.value
		}
	} else if io, is_io := as_io_surface_image(external); is_io {
		descriptor := texture_descriptor(.RGBA8Unorm, io.size)
		defer descriptor->release()
		descriptor->setUsage({.ShaderRead})
		src = self.device.device->newTextureWithDescriptor(descriptor, io.surface, 0)
		if src == nil {
			return mln_gfx.Gpu_Error_Invalid("Metal could not wrap IOSurface")
		}
		if ready, ok := io.ready.?; ok {
			ready_event, ready_value = ready.event->retain(), ready.value
		}
	} else {
		return mln_gfx.Gpu_Error_Unsupported("expected a Metal image or IOSurface")
	}
	defer src->release()
	defer if ready_event != nil {
		ready_event->release()
	}
	entry := metal_gpu_texture(self, texture) or_return
	if entry.keep_alive != nil {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	dst := entry.texture->retain()
	defer dst->release()
	if src->device() != self.device.device ||
	   dst->pixelFormat() != .RGBA8Unorm ||
	   .ShaderRead not_in dst->usage() ||
	   src == dst {
		return mln_gfx.Gpu_Error_Invalid("incompatible Metal image or destination")
	}
	size :: proc(t: ^MTL.Texture) -> mln_gfx.Size {
		return {u32(t->width()), u32(t->height())}
	}
	for &copy_ in regions {
		mln_gfx.texture_copy_validate(&copy_, size(src), size(dst)) or_return
	}
	if len(regions) == 0 {
		return nil
	}
	support.autorelease_scope()
	frame := metal_gpu_frame(self) or_return
	defer frame->release()
	if ready_event != nil {
		frame->encodeWaitForEvent(ready_event, ready_value)
	}
	blit := frame->blitCommandEncoder()
	if blit == nil {
		return mln_gfx.Gpu_Error_Invalid("Metal gave no image blit encoder")
	}
	origin :: proc(x, y: u32) -> MTL.Origin {
		return MTL.Origin{x = NS.UInteger(x), y = NS.UInteger(y), z = 0}
	}
	for copy_ in regions {
		r := copy_.source
		// Distinct 2D textures on this device, matching format and samples,
		// with both rectangles checked above.
		blit->copyFromTexture(
			src,
			0,
			0,
			origin(r.x, r.y),
			MTL.Size{width = NS.UInteger(r.size.width), height = NS.UInteger(r.size.height), depth = 1},
			dst,
			0,
			0,
			origin(copy_.x, copy_.y),
		)
	}
	blit->endEncoding()
	if is_external {
		append(&self.frame_leases, support.arc_clone(external))
	}
	return nil
}

// Encodes Metal's blit that makes the mips, in the frame's command buffer.
@(private = "file")
metal_gpu_generate_mipmaps :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("generating mips")
	}
	entry := metal_gpu_texture(self, texture) or_return
	if !entry.mipmapped {
		return mln_gfx.Gpu_Error_Invalid("generating the mips of a texture without them")
	}
	native := entry.texture->retain()
	defer native->release()
	// Metal rejects a texture of one level, which a 1x1 texture's chain is.
	if native->mipmapLevelCount() == 1 {
		return nil
	}
	support.autorelease_scope()
	frame := metal_gpu_frame(self) or_return
	defer frame->release()
	blit := frame->blitCommandEncoder()
	if blit == nil {
		return mln_gfx.Gpu_Error_Invalid("the command buffer gave no blit encoder")
	}
	blit->generateMipmapsForTexture(native)
	blit->endEncoding()
	return nil
}

@(private = "file")
metal_gpu_create_sampler :: proc(
	gpu: ^mln_gfx.Gpu,
	state: mln_gfx.Sampler_State,
) -> (
	id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	descriptor := MTL.SamplerDescriptor.alloc()->init()
	defer descriptor->release()
	filter: MTL.SamplerMinMagFilter = .Linear if state.filter == .Linear else .Nearest
	address_mode :: proc(wrap: mln_gfx.Texture_Wrap_Type) -> MTL.SamplerAddressMode {
		switch wrap {
		case .Repeat:
			return .Repeat
		case .Clamp:
			return .ClampToEdge
		}
		return .ClampToEdge
	}
	descriptor->setMinFilter(filter)
	descriptor->setMagFilter(filter)
	descriptor->setMipFilter(mln_gfx.sampler_state_uses_mipmaps(state) ? .Linear : .NotMipmapped)
	descriptor->setSAddressMode(address_mode(state.wrap_u))
	descriptor->setTAddressMode(address_mode(state.wrap_v))
	// Metal takes 1 to 16.
	descriptor->setMaxAnisotropy(NS.UInteger(min(mln_gfx.sampler_state_anisotropy(state), 16)))
	if compare, ok := state.compare.?; ok {
		descriptor->setCompareFunction(map_compare_func(compare))
	}
	sampler := self.device.device->newSamplerStateWithDescriptor(descriptor)
	if sampler == nil {
		return {}, mln_gfx.Gpu_Error_Invalid("Metal made no sampler")
	}
	return mln_gfx.slot_map_insert(&self.samplers, Metal_Gpu_Sampler{sampler, state.compare != nil}), nil
}

@(private = "file")
metal_gpu_create_shader :: proc(
	gpu: ^mln_gfx.Gpu,
	key: ^mln_gfx.Shader_Key,
) -> (
	id: mln_gfx.Shader_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	functions: Functions
	taken: bool
	for &entry, index in self.prepared {
		if !mln_gfx.shader_key_equal(&entry.key, key) {
			continue
		}
		removed := entry
		ordered_remove(&self.prepared, index)
		mln_gfx.shader_key_destroy(&removed.key)
		if result, ok := mln_gfx.prepared_take(removed.functions); ok {
			taken = true
			if result.err != nil {
				failed := mln_gfx.gpu_error_clone(result.err, context.temp_allocator)
				functions_result_destroy(&result)
				return {}, failed
			}
			functions = result.value
		}
		break
	}
	if !taken {
		functions = compile_shader(self.device.device, key) or_return
	}
	return mln_gfx.slot_map_insert(
			&self.shaders,
			Shader {
				program = key.program,
				vertex = functions.vertex,
				active_attributes = active_attributes(functions.vertex),
				fragment = functions.fragment,
				table = shader_table(key, functions.fragment != nil, self.allocator),
			},
		),
		nil
}

@(private = "file")
metal_gpu_prepares_shaders :: proc(gpu: ^mln_gfx.Gpu) -> bool {
	return true
}

// Compiles the MSL of `key` on the job's thread: Metal's compiler compiles
// libraries of several threads at once. A compile of `key` that was
// prepared before and not taken gives way to this one: one whose job was
// dropped would never finish.
@(private = "file")
metal_gpu_prepare_shader :: proc(gpu: ^mln_gfx.Gpu, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
	self := container_of(gpu, Metal_Gpu, "gpu")
	// The job's captures.
	Compile_Work :: struct {
		device:    ^MTL.Device, // Strong (+1).
		key:       mln_gfx.Shader_Key, // Owned.
		allocator: runtime.Allocator,
	}
	run :: proc(work: ^Compile_Work, out: ^Functions_Result) {
		functions, err := compile_shader(work.device, &work.key)
		out^ = Functions_Result {
			value     = functions,
			err       = mln_gfx.gpu_error_clone(err, work.allocator),
			allocator = work.allocator,
		}
	}
	release :: proc(work: ^Compile_Work) {
		work.device->release()
		mln_gfx.shader_key_destroy(&work.key)
	}
	work := support.task_make(
		Compile_Work{self.device.device->retain(), mln_gfx.shader_key_clone(key), self.allocator},
		run,
		release,
		self.allocator,
	)
	prepared, job := mln_gfx.prepared_make(work, functions_result_destroy, self.allocator)
	for &entry in self.prepared {
		if mln_gfx.shader_key_equal(&entry.key, key) {
			mln_gfx.prepared_destroy(&entry.functions)
			entry.functions = prepared
			return job
		}
	}
	append(&self.prepared, Metal_Gpu_Prepared{mln_gfx.shader_key_clone(key), prepared})
	return job
}

@(private = "file")
metal_gpu_create_pipeline :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	id: mln_gfx.Pipeline_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	support.autorelease_scope()
	pipeline := metal_gpu_make_pipeline(self, desc) or_return
	return mln_gfx.dependents_insert_pipeline(&self.dependents, &self.pipelines, desc.shader, pipeline), nil
}

@(private = "file")
metal_gpu_create_bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Bindings_Desc,
) -> (
	id: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	name := shader.program.name
	table := &shader.table
	lookup := mln_gfx.Lookup {
		buffer  = metal_gpu_buffer_info,
		texture = metal_gpu_texture_info,
		sampler = metal_gpu_sampler_info,
		data    = self,
	}
	elements := mln_gfx.check_bindings(
		desc,
		table.reads[:],
		self.caps.buffer_offset_alignment,
		self.caps.binds_vertex_buffers,
		&lookup,
	) or_return
	unbound :: proc(name: string, resource: Resource) -> mln_gfx.Gpu_Error {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, name)
		#partial switch read in resource {
		case Resource_Buffer:
			strings.write_string(&b, " reads buffer ")
			mln_gfx.buffer_binding_format(&b, mln_gfx.Buffer_Binding(read))
		case Resource_Texture:
			strings.write_string(&b, " reads texture ")
			mln_gfx.texture_slot_format(&b, mln_gfx.Texture_Slot(read))
		case Resource_Sampler:
			strings.write_string(&b, " reads texture ")
			mln_gfx.texture_slot_format(&b, mln_gfx.Texture_Slot(read))
		}
		strings.write_string(&b, ", which no entry binds")
		return mln_gfx.Gpu_Error_Invalid(strings.to_string(b))
	}
	bindings := Bindings {
		buffers = make([dynamic]Bindings_Buffer, self.allocator),
		textures = make([dynamic]Bindings_Texture, self.allocator),
		samplers = make([dynamic]Bindings_Sampler, self.allocator),
		tags = mln_gfx.Bindings_Tags{shader = desc.shader, elements = elements},
	}
	defer if err != nil {
		bindings_destroy(&bindings)
	}
	for binding in table.bindings {
		slot := binding.slot
		switch resource in binding.resource {
		case Resource_Global_Index:
			bindings.global_index = slot
		case Resource_Buffer:
			range, bound := mln_gfx.bindings_desc_buffer(desc, mln_gfx.Buffer_Binding(resource))
			if !bound {
				return {}, unbound(name, resource)
			}
			entry := mln_gfx.slot_map_require(&self.buffers, range.buffer) or_return
			stride: u64
			if windows, ok := &entry.windows.?; ok {
				stride = windows.stride
			}
			append(
				&bindings.buffers,
				Bindings_Buffer{slot, entry.buffer->retain(), entry.offset + int(range.offset), int(stride)},
			)
		case Resource_Texture:
			texture, _, bound := mln_gfx.bindings_desc_texture(desc, mln_gfx.Texture_Slot(resource))
			if !bound {
				return {}, unbound(name, resource)
			}
			entry := metal_gpu_texture(self, texture) or_return
			append(&bindings.textures, Bindings_Texture{slot, entry.texture->retain()})
		case Resource_Sampler:
			_, sampler, bound := mln_gfx.bindings_desc_texture(desc, mln_gfx.Texture_Slot(resource))
			if !bound {
				return {}, unbound(name, resource)
			}
			entry := mln_gfx.slot_map_require(&self.samplers, sampler) or_return
			append(&bindings.samplers, Bindings_Sampler{slot, entry.sampler->retain()})
		}
	}
	return mln_gfx.dependents_insert_bindings(&self.dependents, &self.bindings, desc, bindings), nil
}

@(private = "file")
metal_gpu_create_geometry :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Geometry_Desc,
) -> (
	id: mln_gfx.Geometry_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	program, active := shader.program, shader.active_attributes
	ranges := mln_gfx.check_geometry(desc, metal_gpu_buffer_info, rawptr(self)) or_return
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for binding, i in desc.vertex_buffers {
		layouts[i] = binding.layout
	}
	descriptor, indices := vertex_descriptor(program, active, layouts, context.temp_allocator) or_return
	descriptor->release()
	vertex_buffers := make([dynamic]Vertex_Buffer, 0, len(desc.vertex_buffers), self.allocator)
	defer if err != nil {
		support.destroy_list(&vertex_buffers, vertex_buffer_destroy)
	}
	for binding, i in desc.vertex_buffers {
		index := indices[i].? or_continue
		vb := mln_gfx.slot_map_require(&self.buffers, binding.slice.buffer) or_return
		append(
			&vertex_buffers,
			Vertex_Buffer {
				index = index,
				buffer = vb.buffer->retain(),
				base = vb.offset,
				offset = int(binding.slice.offset),
				stride = int(binding.layout.stride),
				step = binding.layout.step,
			},
		)
	}
	index_buffer := mln_gfx.slot_map_require(&self.buffers, desc.index_buffer) or_return
	tags := mln_gfx.Geometry_Tags {
		layout = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		ranges = ranges,
	}
	return mln_gfx.dependents_insert_geometry(
			&self.dependents,
			&self.geometries,
			desc,
			Geometry {
				vertex_buffers = vertex_buffers,
				index_buffer = index_buffer.buffer->retain(),
				index_offset = index_buffer.offset,
				tags = tags,
			},
		),
		nil
}

@(private = "file")
metal_gpu_import_sampled_planes :: proc(
	gpu: ^mln_gfx.Gpu,
	source: ^mln_gfx.Gpu_Image,
	allocator: runtime.Allocator,
) -> (
	planes: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	frame := mln_gfx.gpu_image_downcast(source, mln_gfx.Gpu_Frame)
	if frame == nil {
		return {}, mln_gfx.Gpu_Error_Unsupported("importing external planes on Metal")
	}
	switch &f in frame {
	case mln_gfx.Gpu_Frame_Cv_Pixel_Buffer:
		return metal_gpu_import_pixel_buffer(self, &f.buffer, f.color, source, allocator)
	case mln_gfx.Gpu_Frame_Dma_Buf, mln_gfx.Gpu_Frame_Dxgi_Shared_Handle:
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("importing %s video frames", mln_gfx.gpu_frame_kind(frame)))
	}
	return {}, nil
}

// Drops this backend's reference: the command buffers that use a resource
// keep it, and a video frame's plane keeps what holds the frame until they
// finish.
@(private = "file")
metal_gpu_gpu_destroy :: proc(gpu: ^mln_gfx.Gpu, resource: mln_gfx.Resource_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	mln_gfx.dependents_remove(&self.dependents, resource) or_return
	switch id in resource {
	case mln_gfx.Buffer_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.buffers, id); ok {
			if slot, has_slot := removed.slot.?; has_slot {
				after := self.submitted + u64(self.frame != nil || len(self.uploads) != 0)
				switch slot.kind {
				case .Shared:
					mln_gfx.pages_retire(&self.shared_pages, slot.page_slot, after)
				case .Private:
					mln_gfx.pages_retire(&self.private_pages, slot.page_slot, after)
				}
			}
			buffer_destroy(&removed)
		}
	case mln_gfx.Texture_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.textures, id); ok {
			keep_alive := removed.keep_alive
			removed.keep_alive = nil
			texture_destroy(&removed)
			if keep_alive != nil {
				if self.frame != nil {
					// Attach to the uncommitted command buffer's completion
					// handler so it releases as soon as the GPU finishes.
					append(&self.frame_leases, keep_alive)
				} else if self.submitted > metal_gpu_finished(self) {
					append(&self.keep_alives, Metal_Gpu_Keep_Alive{self.submitted, keep_alive})
				} else {
					support.arc_release(keep_alive)
				}
			}
		}
	case mln_gfx.Sampler_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.samplers, id); ok {
			metal_gpu_sampler_destroy(&removed)
		}
	case mln_gfx.Shader_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.shaders, id); ok {
			shader_destroy(&removed)
		}
	case mln_gfx.Pipeline_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.pipelines, id); ok {
			pipeline_destroy(&removed)
		}
	case mln_gfx.Bindings_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.bindings, id); ok {
			bindings_destroy(&removed)
		}
	case mln_gfx.Geometry_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.geometries, id); ok {
			geometry_destroy(&removed)
		}
	case mln_gfx.Readback_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.readbacks, id); ok {
			readback_destroy(&removed)
		}
	}
	return nil
}

@(private = "file")
metal_gpu_begin_pass :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a pass")
	}
	target := mln_gfx.check_pass(desc, metal_gpu_texture_info, rawptr(self)) or_return
	attachments := make([dynamic]mln_gfx.Texture_Id, 0, 3, context.temp_allocator)
	formats := Attachment_Formats {
		color = .Invalid,
	}
	if color, ok := desc.color.?; ok {
		append(&attachments, color.texture)
		if resolve_target, resolves := color.resolve_target.?; resolves {
			append(&attachments, resolve_target)
		}
		entry := metal_gpu_texture(self, color.texture) or_return
		formats.color = entry.texture->pixelFormat()
	}
	if depth, ok := desc.depth_stencil.?; ok {
		append(&attachments, depth.texture)
		entry := metal_gpu_texture(self, depth.texture) or_return
		format := entry.texture->pixelFormat()
		formats.depth = format
		if has_stencil(format) {
			formats.stencil = format
		}
	}
	metal_gpu_open_window(self)
	support.autorelease_scope()
	frame := metal_gpu_frame(self) or_return
	defer frame->release()
	metal_gpu_take_waits(self, attachments[:])
	encoder := metal_gpu_begin_render_pass(self, frame, desc) or_return
	targets, known := target.targets.?
	self.pass = Open_Pass {
		encoder = encoder,
		state = mln_gfx.Pass_State(Open_Pass_Geometry){target = target},
		formats = formats,
		sample_count = int(targets.sample_count) if known else 1,
	}
	return nil
}

@(private = "file")
metal_gpu_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	window := self.windows.open.window
	open, has_pass := &self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("a draw")
	}
	pipeline := mln_gfx.slot_map_require(&self.pipelines, draw.pipeline) or_return
	bindings := mln_gfx.slot_map_require(&self.bindings, draw.bindings) or_return
	geometry := mln_gfx.slot_map_require(&self.geometries, draw.geometry) or_return
	mln_gfx.check_draw(draw, open.state.target.targets, &pipeline.tags, &bindings.tags, &geometry.tags) or_return
	bind_offsets := self.base_vertex_instance ? mln_gfx.Draw_Offsets{} : mln_gfx.draw_offsets(draw)
	if !self.base_vertex_instance {
		has_step :: proc(geometry: ^Geometry, step: mln_gfx.Vertex_Step) -> bool {
			for vb in geometry.vertex_buffers {
				if vb.step == step {
					return true
				}
			}
			return false
		}
		if (draw.base_vertex != 0 && !has_step(geometry, .Vertex)) ||
		   (draw.first_instance != 0 && !has_step(geometry, .Instance)) {
			return mln_gfx.Gpu_Error_Unsupported("a draw from a base vertex or instance")
		}
		for &vb in geometry.vertex_buffers {
			_ = shifted_offset(&vb, bind_offsets) or_return
		}
	}
	if draw.index_count == 0 || draw.instance_count == 0 {
		return nil
	}
	encoder, bound := open.encoder, &open.bound
	if mln_gfx.pass_state_set_pipeline(&open.state, draw.pipeline) {
		encoder->setRenderPipelineState(pipeline.state)
		if bound.depth_stencil == nil || bound.depth_stencil != pipeline.depth_stencil {
			encoder->setDepthStencilState(pipeline.depth_stencil)
			bound.depth_stencil->release()
			bound.depth_stencil = pipeline.depth_stencil->retain()
		}
		previous_cull := bound.cull
		bound.cull = pipeline.cull
		if previous_cull != pipeline.cull {
			encoder->setCullMode(pipeline.cull)
		}
		previous_winding := bound.winding
		bound.winding = pipeline.winding
		if previous_winding != pipeline.winding {
			encoder->setFrontFacingWinding(pipeline.winding)
		}
	}
	// Each set: the bindings and geometry keep what they bind alive, and the
	// command buffer keeps what it uses.
	bindings_changed := mln_gfx.pass_state_set_bindings(&open.state, draw.bindings)
	if bindings_changed {
		for entry in bindings.buffers {
			slot, buffer, stride := entry.slot, entry.buffer, entry.stride
			offset := entry.offset + window * stride
			index := NS.UInteger(slot.index)
			if slot.vertex {
				switch record_buffer(&bound.vertex.buffers, slot.index, buffer, offset) {
				case .Same:
				case .Offset_Only:
					encoder->setVertexBufferOffset(NS.UInteger(offset), index)
				case .Changed:
					encoder->setVertexBuffer(buffer, NS.UInteger(offset), index)
				}
			}
			if slot.fragment {
				switch record_buffer(&bound.fragment.buffers, slot.index, buffer, offset) {
				case .Same:
				case .Offset_Only:
					encoder->setFragmentBufferOffset(NS.UInteger(offset), index)
				case .Changed:
					encoder->setFragmentBuffer(buffer, NS.UInteger(offset), index)
				}
			}
		}
		for entry in bindings.textures {
			slot, texture := entry.slot, entry.texture
			if slot.vertex && record_object(bound.vertex.textures[:], slot.index, texture) {
				encoder->setVertexTexture(texture, NS.UInteger(slot.index))
			}
			if slot.fragment && record_object(bound.fragment.textures[:], slot.index, texture) {
				encoder->setFragmentTexture(texture, NS.UInteger(slot.index))
			}
		}
		for entry in bindings.samplers {
			slot, sampler := entry.slot, entry.sampler
			if slot.vertex && record_object(bound.vertex.samplers[:], slot.index, sampler) {
				encoder->setVertexSamplerState(sampler, NS.UInteger(slot.index))
			}
			if slot.fragment && record_object(bound.fragment.samplers[:], slot.index, sampler) {
				encoder->setFragmentSamplerState(sampler, NS.UInteger(slot.index))
			}
		}
	}
	global_changed := mln_gfx.pass_state_set_global_index(&open.state, draw.global_index)
	if slot, has_global := bindings.global_index.?; (bindings_changed || global_changed) && has_global {
		global_index := draw.global_index
		bytes_ := rawptr(&global_index)
		length := NS.UInteger(size_of(u32))
		// `bytes_` points at `length` bytes, which Metal copies.
		if slot.vertex && record_global_index(&bound.vertex.buffers, slot.index, draw.global_index) {
			encoder->setVertexBytes(bytes_, length, NS.UInteger(slot.index))
		}
		if slot.fragment && record_global_index(&bound.fragment.buffers, slot.index, draw.global_index) {
			encoder->setFragmentBytes(bytes_, length, NS.UInteger(slot.index))
		}
	}
	if mln_gfx.pass_state_set_geometry(&open.state, Open_Pass_Geometry{draw.geometry, bind_offsets}) {
		for &vb in geometry.vertex_buffers {
			offset := shifted_offset(&vb, bind_offsets) or_return
			switch record_buffer(&bound.vertex.buffers, vb.index, vb.buffer, offset) {
			case .Same:
			case .Offset_Only:
				encoder->setVertexBufferOffset(NS.UInteger(offset), NS.UInteger(vb.index))
			case .Changed:
				encoder->setVertexBuffer(vb.buffer, NS.UInteger(offset), NS.UInteger(vb.index))
			}
		}
	}
	changes := mln_gfx.pass_state_update_dynamic(&open.state, draw.dynamic_)
	width, height := f64(open.state.target.size.width), f64(open.state.target.size.height)
	if depth_range, ok := changes.depth_range.?; ok {
		encoder->setViewport(
			MTL.Viewport {
				originX = 0.0,
				originY = 0.0,
				width = width,
				height = height,
				znear = f64(depth_range.near),
				zfar = f64(depth_range.far),
			},
		)
	}
	if scissor, ok := changes.scissor.?; ok {
		// Metal rejects a scissor past the attachments.
		encoder->setScissorRect(
			MTL.ScissorRect {
				x = NS.UInteger(scissor.x),
				y = NS.UInteger(scissor.y),
				width = NS.UInteger(scissor.width),
				height = NS.UInteger(scissor.height),
			},
		)
	}
	if reference, ok := changes.stencil_reference.?; ok {
		encoder->setStencilReferenceValue(u32(reference))
	}
	if color, ok := changes.blend_constant.?; ok {
		encoder->setBlendColorRed(color.r, color.g, color.b, color.a)
	}
	// Metal draws no wide lines. The draw's checks passed.
	index_offset := NS.UInteger(geometry.index_offset + int(draw.first_index) * size_of(u16))
	if self.base_vertex_instance {
		encoder->drawIndexedPrimitives(
			pipeline.primitive,
			NS.UInteger(draw.index_count),
			.UInt16,
			geometry.index_buffer,
			index_offset,
			NS.UInteger(draw.instance_count),
			NS.Integer(draw.base_vertex),
			NS.UInteger(draw.first_instance),
		)
	} else {
		encoder->drawIndexedPrimitives(
			pipeline.primitive,
			NS.UInteger(draw.index_count),
			.UInt16,
			geometry.index_buffer,
			index_offset,
			NS.UInteger(draw.instance_count),
		)
	}
	return nil
}

// Lends the frame's command buffer, with the open pass's render encoder
// inside one.
@(private = "file")
metal_gpu_lend :: proc(gpu: ^mln_gfx.Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	support.autorelease_scope()
	command_buffer := metal_gpu_frame(self) or_return
	open, has_pass := &self.pass.?
	if !has_pass {
		lent := Custom_Layer_Encoder{command_buffer}
		f.call(f.env, lent)
		custom_layer_encoder_destroy(&lent)
		return nil
	}
	mln_gfx.pass_state_forget(&open.state)
	bound_destroy(&open.bound)
	lent := Custom_Layer_Pass {
		encoder        = open.encoder->retain(),
		command_buffer = command_buffer,
		formats        = open.formats,
		sample_count   = open.sample_count,
	}
	f.call(f.env, lent)
	custom_layer_pass_destroy(&lent)
	return nil
}

@(private = "file")
metal_gpu_end_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	open, has_pass := self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("the end of a pass")
	}
	self.pass = nil
	open.encoder->endEncoding()
	open_pass_destroy(&open)
	return nil
}

@(private = "file")
metal_gpu_flush :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Metal_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a flush")
	}
	commit: {
		support.autorelease_scope()
		metal_gpu_commit_frame(self) or_return
	}
	if wait == .Until_Done {
		metal_gpu_wait_for(self, self.submitted)
		metal_gpu_retire(self)
	}
	return metal_gpu_take_pending_error(self)
}

// Blits into shared memory, after the passes so far, and flushes.
@(private = "file")
metal_gpu_read_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
) -> (
	readback_id: mln_gfx.Readback_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	if self.pass != nil {
		return {}, mln_gfx.open_pass("a readback")
	}
	info: Maybe(mln_gfx.Texture_Info)
	if entry := mln_gfx.slot_map_get(&self.textures, texture); entry != nil {
		info = texture_info(entry)
	}
	readback := mln_gfx.check_readback(info, region) or_return
	source := (metal_gpu_texture(self, texture) or_return).texture->retain()
	defer source->release()
	support.autorelease_scope()
	length := mln_gfx.readback_len(&readback)
	buffer := self.device.device->newBufferWithLength(NS.UInteger(length), {})
	if buffer == nil {
		return {}, mln_gfx.Gpu_Error_Invalid("Metal made no readback buffer")
	}
	defer if err != nil {
		buffer->release()
	}
	frame := metal_gpu_frame(self) or_return
	defer frame->release()
	metal_gpu_take_waits(self, {texture})
	if !encode_region_copy(frame, source, region, readback.bytes_per_row, buffer) {
		return {}, mln_gfx.Gpu_Error_Invalid("the command buffer gave no blit encoder")
	}
	metal_gpu_commit_frame(self) or_return
	return mln_gfx.slot_map_insert(&self.readbacks, Readback{buffer = buffer, len = length, number = self.submitted}),
		nil
}

@(private = "file")
metal_gpu_take_readback :: proc(
	gpu: ^mln_gfx.Gpu,
	readback: mln_gfx.Readback_Id,
	wait: mln_gfx.Wait,
	allocator: runtime.Allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Metal_Gpu, "gpu")
	entry := mln_gfx.slot_map_get(&self.readbacks, readback)
	if entry == nil {
		return nil, mln_gfx.Gpu_Error_Unknown_Id("readback")
	}
	number := entry.number
	if wait == .Until_Done {
		metal_gpu_wait_for(self, number)
	}
	metal_gpu_retire(self)
	if number > metal_gpu_finished(self) {
		return nil, nil
	}
	removed, found := mln_gfx.slot_map_remove(&self.readbacks, readback)
	if !found {
		return nil, mln_gfx.Gpu_Error_Unknown_Id("readback")
	}
	defer readback_destroy(&removed)
	metal_gpu_take_pending_error(self) or_return
	bytes_ := buffer_bytes(removed.buffer, removed.len)
	out := make([dynamic]u8, len(bytes_), allocator)
	copy(out[:], bytes_)
	return out, nil
}

// What the checks read of `texture`.
@(private = "file")
texture_info :: proc(texture: ^Texture) -> mln_gfx.Texture_Info {
	usage := texture.texture->usage()
	return mln_gfx.Texture_Info {
		format = texture.format,
		size = mln_gfx.Size{width = u32(texture.texture->width()), height = u32(texture.texture->height())},
		usage = mln_gfx.Texture_Usage {
			sampled = .ShaderRead in usage,
			render_target = .RenderTarget in usage,
			copy_src = texture.copy_src,
			transient = texture.transient,
		},
		sample_count = u8(texture.texture->sampleCount()),
	}
}

// What the checks read of the resource of `id`, of the `Metal_Gpu` that `data`
// points to; not `ok` for an id of none.
@(private = "file")
metal_gpu_buffer_info :: proc(id: mln_gfx.Buffer_Id, data: rawptr) -> (info: mln_gfx.Buffer_Info, ok: bool) {
	self := (^Metal_Gpu)(data)
	entry := mln_gfx.slot_map_get(&self.buffers, id)
	if entry == nil {
		return {}, false
	}
	return {usage = entry.usage, size = entry.size}, true
}

@(private = "file")
metal_gpu_texture_info :: proc(id: mln_gfx.Texture_Id, data: rawptr) -> (info: mln_gfx.Texture_Info, ok: bool) {
	self := (^Metal_Gpu)(data)
	entry := mln_gfx.slot_map_get(&self.textures, id)
	if entry == nil {
		return {}, false
	}
	return texture_info(entry), true
}

@(private = "file")
metal_gpu_sampler_info :: proc(id: mln_gfx.Sampler_Id, data: rawptr) -> (info: mln_gfx.Sampler_Info, ok: bool) {
	self := (^Metal_Gpu)(data)
	entry := mln_gfx.slot_map_get(&self.samplers, id)
	if entry == nil {
		return {}, false
	}
	return {compare = entry.compares}, true
}

// Ends the open pass, and waits for the command buffers committed so far
// before it frees what they use.
metal_gpu_destroy :: proc(self: ^Metal_Gpu) {
	if self.gpu.vtable == nil {
		return
	}
	if open, ok := self.pass.?; ok {
		self.pass = nil
		open.encoder->endEncoding()
		open_pass_destroy(&open)
	}
	metal_gpu_wait_for(self, self.submitted)

	device_destroy(&self.device)
	mln_gfx.slot_map_destroy(&self.buffers)
	mln_gfx.slot_map_destroy(&self.textures)
	mln_gfx.slot_map_destroy(&self.samplers)
	mln_gfx.slot_map_destroy(&self.shaders)
	for &entry in self.prepared {
		mln_gfx.shader_key_destroy(&entry.key)
		mln_gfx.prepared_destroy(&entry.functions)
	}
	delete(self.prepared)
	mln_gfx.layout_tags_destroy(&self.layout_tags)
	for entry in self.depth_stencil_states {
		entry.state->release()
	}
	delete(self.depth_stencil_states)
	mln_gfx.slot_map_destroy(&self.pipelines)
	mln_gfx.slot_map_destroy(&self.bindings)
	mln_gfx.slot_map_destroy(&self.geometries)
	mln_gfx.dependents_destroy(&self.dependents)
	support.destroy_list(&self.uploads, upload_destroy)
	mln_gfx.staging_pages_free(&self.staging, staging_release)
	mln_gfx.staging_pages_destroy(&self.staging)
	mln_gfx.pages_destroy(&self.shared_pages)
	mln_gfx.pages_destroy(&self.private_pages)
	mln_gfx.window_ring_destroy(&self.windows)
	self.frame->release()
	for lease in self.frame_leases {
		support.arc_release(lease)
	}
	delete(self.frame_leases)
	for queue.len(self.in_flight) > 0 {
		entry := queue.pop_front(&self.in_flight)
		support.arc_release(entry.completion)
	}
	queue.destroy(&self.in_flight)
	if error, ok := self.pending_error.?; ok {
		delete(error, self.allocator)
	}
	mln_gfx.slot_map_destroy(&self.readbacks)
	for wait in self.waits {
		wait.event->release()
	}
	delete(self.waits)
	for signal in self.signals {
		signal.event->release()
	}
	delete(self.signals)
	for drawable in self.presents {
		drawable->release()
	}
	delete(self.presents)
	for keep_alive in self.keep_alives {
		support.arc_release(keep_alive.image)
	}
	delete(self.keep_alives)
	when ODIN_TEST {
		support.closure_destroy(&self.before_commit)
	}
	when FEATURE_BENCH {
		if timer, ok := &self.timer.?; ok {
			timer_destroy(timer)
		}
	}
	self^ = {}
}
