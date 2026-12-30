#+build !js
package mln_backends_gl

import "base:runtime"
import "core:fmt"
import mln_gfx "mln:gfx"
import "mln:support"

// A ring of images that the target allocates and renders into for the host to import
// elsewhere: dmabufs on Linux (exported_memory_linux.odin), and hardware buffers on Android
// (exported_memory_android.odin).
//
// GL renders into memory that it imports rather than exports: the target allocates each
// buffer, imports it as an `EGLImage`, renders frames into a generation's canvas texture,
// and blits upside down into the slot's buffer at the frame's end: GL's rows start at the
// bottom of the image, and a buffer's readers take its first row as the top. The ring target
// (`mln_gfx`'s ring.odin) keeps the generations that a resize leaves to the frames the host
// holds.

// What renders into a display's shared images: the functions that import them, what
// allocates them, and the sync files that hand their frames over. A device probes its own once (`device_exporter`). Crosses threads.
@(private)
Exporter :: struct {
	images: Egl_Images,
	source: Memory_Source, // Owned.
	fences: Maybe(Native_Fences), // nil where the display has none
}

@(private)
exporter_destroy :: proc(self: ^Exporter) {
	memory_source_destroy(&self.source)
	self^ = {}
}

// The exporter of `display`, once an image of it imports; not `ok` where the display or the
// system can't. Free it with `exporter_destroy`.
@(private)
@(require_results)
exporter_probe :: proc(egl: ^Egl, display: Egl_Display) -> (exporter: Exporter, ok: bool) {
	exporter.images = egl_images_load(egl, display) or_return
	exporter.source = memory_source_load(&exporter.images) or_return
	exporter.fences = native_fences_load(egl, display)
	defer if !ok {
		exporter_destroy(&exporter)
	}
	layout := memory_source_probe_layout(&exporter.source, &exporter.images, context.temp_allocator) or_return
	memory, image, err := memory_source_allocate(
		&exporter.source,
		&exporter.images,
		{1, 1},
		&layout,
		context.temp_allocator,
	)
	if err != nil {
		support.log_event(
			.Info,
			LOG_TARGET_GRAPHICS_BACKEND,
			"The EGL display imports no memory of this kind",
			{"kind", mln_gfx.export_kind_debug_names[EXPORT_KIND]},
			{"error", err.message},
		)
		return {}, false
	}
	exported_memory_destroy(&memory)
	egl_images_destroy(&exporter.images, image)
	return exporter, true
}

// The kinds of exported ring that sessions on `device` share their images in: dmabufs on
// Linux and hardware buffers on Android, where the device can import and render into one.
@(require_results)
export_kinds :: proc(device: ^Device) -> mln_gfx.Export_Kinds {
	return {EXPORT_KIND} if device_exporter(device) != nil else {}
}

// The kind of `ring` that a session on `device` shares its images in.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` when the host takes no image of the kind the
// device exports, or the device can't render into the ring's layout.
plan :: proc(device: ^Device, ring: ^mln_gfx.Exported_Ring) -> (kind: mln_gfx.Export_Kind, err: mln_gfx.Error) {
	name := mln_gfx.export_kind_debug_names[EXPORT_KIND]
	if EXPORT_KIND not_in ring.kinds {
		return {}, mln_gfx.error_unsupportedf("an OpenGL device here exports only %s", name)
	}
	exporter := device_exporter(device)
	if exporter == nil {
		return {}, mln_gfx.error_unsupportedf("this OpenGL device can't render into %s", name)
	}
	_ = exporter_layout(exporter, ring, context.temp_allocator) or_return
	return EXPORT_KIND, nil
}

// The layout of `ring`'s buffers. Returns memory from `allocator`; free with
// `export_layout_destroy`.
@(private = "file")
exporter_layout :: proc(
	self: ^Exporter,
	ring: ^mln_gfx.Exported_Ring,
	allocator: runtime.Allocator,
) -> (
	layout: Export_Layout,
	err: mln_gfx.Error,
) {
	found: bool
	if layout, found = memory_source_layout(&self.source, &self.images, ring, allocator); !found {
		return {}, mln_gfx.error_unsupportedf("the EGL display can render into no %s of the ring", mln_gfx.export_kind_debug_names[EXPORT_KIND])
	}
	return layout, nil
}

// The kinds of sync with which the host waits for a frame, and the target for the host's
// reads: a finished frame, since the host reads outside the share group, and on Android a
// sync file, where the display has them.
@(require_results)
sync_kinds :: proc(device: ^Device) -> mln_gfx.Sync_Plan {
	kinds := mln_gfx.Sync_Kinds{.Cpu_Complete}
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if exporter := device_exporter(device); exporter != nil && exporter.fences != nil {
			kinds += {.Sync_Fd}
		}
	}
	return {producer = kinds, consumer = kinds}
}

// A slot's buffer, the `EGLImage` of it, and the texture over that with the framebuffer that
// a frame's blit draws into.
@(private = "file")
Export_Slot :: struct {
	memory:      Exported_Memory, // Owned.
	image:       Egl_Image, // Owned.
	texture:     u32, // Owned.
	framebuffer: u32, // Owned.
	// The texture that the blit copies the frame's depth and stencil into, which the
	// framebuffer attaches; 0 when the ring keeps no depth.
	depth:       u32, // Owned.
}

// A generation's GL objects and buffers. A generation destroyed without
// `exported_objects_delete` frees its buffers, which needs no context, and leaves its GL
// objects to the context.
@(private)
Exported_Objects :: struct {
	device:       Device, // Owned, so that its display's images outlive the slots'.
	slots:        [dynamic]Export_Slot, // Owned.
	// The texture that frames render into, and the framebuffer that their blits read.
	canvas:       u32, // Owned.
	read:         u32, // Owned.
	// The canvas's depth texture, which frames draw their depth into and blits read beside
	// the canvas; 0 when the ring keeps no depth.
	canvas_depth: u32, // Owned.
}

@(private = "file")
exported_objects_destroy :: proc(self: ^Exported_Objects) {
	if exporter := device_exporter(&self.device); exporter != nil {
		for slot in self.slots {
			egl_images_destroy(&exporter.images, slot.image)
		}
	}
	for &slot in self.slots {
		exported_memory_destroy(&slot.memory)
	}
	delete(self.slots)
	device_destroy(&self.device)
	self^ = {}
}

// Deletes the GL objects, of `gl`'s context, which is current, with the state `state`. GL
// keeps them while the commands submitted so far use them.
@(private = "file")
exported_objects_delete :: proc(self: ^Exported_Objects, gl: ^Gl, state: ^State) {
	delete_framebuffer(gl, state, &self.read)
	delete_texture_object(gl, state, &self.canvas)
	delete_texture_object(gl, state, &self.canvas_depth)
	for &slot in self.slots {
		delete_framebuffer(gl, state, &slot.framebuffer)
		delete_texture_object(gl, state, &slot.texture)
		delete_texture_object(gl, state, &slot.depth)
	}
}

// Deletes `texture`, unless it is 0, which it is after.
@(private)
delete_texture_object :: proc(gl: ^Gl, state: ^State, texture: ^u32) {
	if texture^ != 0 {
		state_forget_texture(state, texture^)
		gl_delete(gl.DeleteTextures, texture^)
		texture^ = 0
	}
}

// Deletes `framebuffer`, unless it is 0, which it is after.
@(private = "file")
delete_framebuffer :: proc(gl: ^Gl, state: ^State, framebuffer: ^u32) {
	if framebuffer^ != 0 {
		state_forget_framebuffer(state, framebuffer^)
		gl_delete(gl.DeleteFramebuffers, framebuffer^)
		framebuffer^ = 0
	}
}

// Attaches `texture` to `framebuffer`, and says whether that is complete.
@(private = "file")
attach_texture :: proc(gl: ^Gl, state: ^State, framebuffer, attachment, texture: u32, what: string) -> mln_gfx.Error {
	state_bind_framebuffer(state, gl, framebuffer)
	gl.FramebufferTexture2D(GL_FRAMEBUFFER, attachment, GL_TEXTURE_2D, texture, 0)
	status := gl.CheckFramebufferStatus(GL_FRAMEBUFFER)
	state_bind_framebuffer(state, gl, 0)
	if status != GL_FRAMEBUFFER_COMPLETE {
		return mln_gfx.error_failedf("%s makes no complete framebuffer: status %#x", what, status)
	}
	return nil
}

// The texture `texture`, new, with storage of `size` texels of `format` and no filter, which
// a sampler of the host's may set.
@(private = "file")
texture_allocate :: proc(
	gl: ^Gl,
	state: ^State,
	texture: ^u32,
	format: mln_gfx.Texture_Format,
	size: mln_gfx.Size,
) -> mln_gfx.Error {
	texture^ = gl_generate(gl.GenTextures)
	if texture^ == 0 {
		return mln_gfx.error_failed("OpenGL made no texture")
	}
	internal, layout, kind, _ := texture_format(format)
	log_gl_errors(gl, "OpenGL error before allocating an exported ring's texture")
	state_activate_texture(state, gl, 0, texture^)
	gl.TexImage2D(GL_TEXTURE_2D, 0, i32(internal), i32(size.width), i32(size.height), 0, layout, kind, nil)
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, 0)
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST)
	gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST)
	if err := texture_error(take_errors(gl)); err != nil {
		return mln_gfx.error_failedf("Allocating an exported ring's texture failed: %s", gpu_error_text(err))
	}
	return nil
}

// A new framebuffer, or an error.
@(private = "file")
framebuffer_make :: proc(gl: ^Gl) -> (framebuffer: u32, err: mln_gfx.Error) {
	framebuffer = gl_generate(gl.GenFramebuffers)
	if framebuffer == 0 {
		return 0, mln_gfx.error_failed("OpenGL made no framebuffer")
	}
	return framebuffer, nil
}

// Makes `depth` slots of buffers of `size` pixels of `layout`, the textures and framebuffers
// over them, and the canvas, with depth textures where the ring keeps depth, on `gl`'s
// context, which is current, with the state `state`. What fails leaves what was made, for
// `exported_objects_delete` and `exported_objects_destroy`.
@(private = "file")
exported_objects_make :: proc(
	self: ^Exported_Objects,
	exporter: ^Exporter,
	gl: ^Gl,
	state: ^State,
	layout: ^Export_Layout,
	depth: int,
	size: mln_gfx.Size,
	keep_depth: bool,
	allocator: runtime.Allocator,
) -> mln_gfx.Error {
	name := fmt.tprintf("a %s", mln_gfx.export_kind_debug_names[EXPORT_KIND])
	for _ in 0 ..< depth {
		memory, image := memory_source_allocate(&exporter.source, &exporter.images, size, layout, allocator) or_return
		// Appended first, so that the slot's objects go with the generation when a later one
		// fails.
		append(&self.slots, Export_Slot{memory = memory, image = image})
		slot := &self.slots[len(self.slots) - 1]
		slot.texture = gl_generate(gl.GenTextures)
		if slot.texture == 0 {
			return mln_gfx.error_failed("OpenGL made no texture")
		}
		state_activate_texture(state, gl, 0, slot.texture)
		exporter.images.image_target_texture(GL_TEXTURE_2D, image)
		gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST)
		slot.framebuffer = framebuffer_make(gl) or_return
		attach_texture(gl, state, slot.framebuffer, GL_COLOR_ATTACHMENT0, slot.texture, name) or_return
		if keep_depth {
			texture_allocate(gl, state, &slot.depth, FRAME_DEPTH_STENCIL, size) or_return
			attach_texture(
				gl,
				state,
				slot.framebuffer,
				GL_DEPTH_STENCIL_ATTACHMENT,
				slot.depth,
				"a depth texture",
			) or_return
		}
	}
	texture_allocate(gl, state, &self.canvas, FRAME_COLOR, size) or_return
	self.read = framebuffer_make(gl) or_return
	attach_texture(gl, state, self.read, GL_COLOR_ATTACHMENT0, self.canvas, "a canvas") or_return
	if keep_depth {
		texture_allocate(gl, state, &self.canvas_depth, FRAME_DEPTH_STENCIL, size) or_return
		attach_texture(
			gl,
			state,
			self.read,
			GL_DEPTH_STENCIL_ATTACHMENT,
			self.canvas_depth,
			"a depth texture",
		) or_return
	}
	return nil
}

// The GL objects of one slot's buffer, for blitting frames into it: the generation's.
@(private)
Exported_Slot :: struct {
	texture:     u32,
	framebuffer: u32,
}

// A generation's canvas and slot framebuffers, which `Exported_Gl_Ring` draws into and blits
// upside down into the selected slot's buffer. The GL objects are the generation's
// (`Exported_Objects`).
@(private)
Exported_Gl_Textures :: struct {
	slots:        [dynamic]Exported_Slot, // Owned.
	canvas:       u32,
	read:         u32,
	// 0 when the ring keeps no depth.
	canvas_depth: u32,
	size:         mln_gfx.Size,
}

@(private = "file")
exported_gl_textures_destroy :: proc(self: ^Exported_Gl_Textures) {
	delete(self.slots)
	self^ = {}
}

// Copies the canvas into the buffer of `slot`, upside down, with its depth and stencil when
// the ring keeps them, on `gl`'s context, which is current, with the state `state`.
@(private = "file")
exported_gl_textures_blit :: proc(self: ^Exported_Gl_Textures, gl: ^Gl, state: ^State, slot: int) -> bool {
	if slot < 0 || slot >= len(self.slots) {
		return false
	}
	width, height := i32(self.size.width), i32(self.size.height)
	state_bind_framebuffer(state, gl, self.slots[slot].framebuffer)
	state_set_scissor(state, gl, nil)
	gl.BindFramebuffer(GL_READ_FRAMEBUFFER, self.read)
	mask := u32(GL_COLOR_BUFFER_BIT)
	if self.canvas_depth != 0 {
		mask |= GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT
	}
	gl.BlitFramebuffer(0, 0, width, height, 0, height, width, 0, mask, GL_NEAREST)
	// The read binding is again what the state's cache holds for both.
	gl.BindFramebuffer(GL_READ_FRAMEBUFFER, self.slots[slot].framebuffer)
	return true
}

// The ring of an `Exported_Target` on OpenGL: it renders into the generation's canvas, blits
// upside down into the slot's exported buffer at the frame's end, and hands frames over
// finished or with a sync file.
@(private)
Exported_Gl_Ring :: struct {
	fences:    Maybe(Native_Fences),
	producer:  mln_gfx.Sync_Kind,
	consumers: mln_gfx.Sync_Kinds,
}

// The host's sync file, which the next blit into the slot waits for: before it, the slot
// holds up no other's frame.
@(private)
Exported_Ring_Wait :: distinct Native_Sync

// A sync file is the frame's, so no value of this is ever made.
@(private)
Exported_Ring_Handed :: struct {}

// Frames drawn into buffers of the target's own, and queued for the host to acquire. Make one
// with `mln_gfx.exported_target_make(gl_exporter_type, ..)`; free it with
// `mln_gfx.exported_target_destroy`, after `mln_gfx.frame_target_tear_down`, which deletes
// its GL objects.
Exported_Target :: mln_gfx.Exported_Target(
	Gl_Exporter,
	Exported_Objects,
	Exported_Gl_Ring,
	Exported_Gl_Textures,
	Exported_Slot,
	Exported_Ring_Wait,
	Exported_Ring_Handed,
)

// An `Exported_Target`'s part on OpenGL: it allocates each generation's buffers, the images
// and textures over them, and the canvas.
@(private)
Gl_Exporter :: struct {
	layout:     Export_Layout, // Owned.
	depth:      int,
	keep_depth: bool,
}

@(private = "file", rodata)
gl_exporter_table := mln_gfx.Exporter_VTable(
	Gl_Exporter,
	Exported_Objects,
	Exported_Gl_Ring,
	Exported_Gl_Textures,
	Exported_Slot,
	Exported_Ring_Wait,
	Exported_Ring_Handed,
) {
	ring = {textures = {images = proc(textures: ^Exported_Gl_Textures) -> []Exported_Slot {
				return textures.slots[:]
			}, same_image = proc(a, b: ^Exported_Slot) -> bool {
				return a.texture == b.texture
			}, size = proc(textures: ^Exported_Gl_Textures) -> mln_gfx.Size {
				return textures.size
			}, has_depth = proc(textures: ^Exported_Gl_Textures) -> bool {
				return textures.canvas_depth != 0
			}, destroy = exported_gl_textures_destroy}, make = exported_gl_ring_make, check_replacement = proc(ring: ^Exported_Gl_Ring, current, next: ^Exported_Gl_Textures) -> mln_gfx.Error {
			return mln_gfx.error_unsupported("an exported ring's textures are resized, not replaced")
		}, targets = proc(
			gpu: ^mln_gfx.Gpu,
			textures: ^Exported_Gl_Textures,
		) -> (
			formats: mln_gfx.Target_Formats,
			err: mln_gfx.Error,
		) {
			return {color = FRAME_COLOR, depth_stencil = FRAME_DEPTH_STENCIL}, nil
		}, import_ = exported_gl_ring_import, wait_for = exported_gl_ring_wait_for, prepare_submit = exported_gl_ring_prepare_submit, producer_sync = exported_gl_ring_producer_sync, destroy_wait = proc(wait: ^Exported_Ring_Wait) {
			native_sync_destroy((^Native_Sync)(wait))
		}},
	make = gl_exporter_make,
	allocate = gl_exporter_allocate,
	release_images = gl_exporter_release_images,
	frame = gl_exporter_frame,
	destroy = proc(self: ^Gl_Exporter) {
		export_layout_destroy(&self.layout)
	},
	destroy_images = exported_objects_destroy,
}

// The `mln_gfx.Exporter` of `Gl_Exporter`, which `mln_gfx.exported_target_make` takes. Not
// written after start.
gl_exporter_type := mln_gfx.Exporter(
	Gl_Exporter,
	Exported_Objects,
	Exported_Gl_Ring,
	Exported_Gl_Textures,
	Exported_Slot,
	Exported_Ring_Wait,
	Exported_Ring_Handed,
) {
	vtable = &gl_exporter_table,
}

@(private = "file")
check_producer :: proc(device: ^Device, producer: mln_gfx.Sync_Kind) -> mln_gfx.Error {
	if producer not_in sync_kinds(device).producer {
		return mln_gfx.error_unsupportedf(
			"an exported %s hands no frame over with %s",
			mln_gfx.export_kind_debug_names[EXPORT_KIND],
			mln_gfx.sync_kind_debug_names[producer],
		)
	}
	return nil
}

@(private = "file")
exported_gl_ring_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	textures: ^Exported_Gl_Textures,
	producer: mln_gfx.Sync_Kind,
) -> (
	ring: Exported_Gl_Ring,
	err: mln_gfx.Error,
) {
	device := renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend"))
	check_producer(device, producer) or_return
	exporter := device_exporter(device)
	if exporter == nil {
		return {}, mln_gfx.error_unsupportedf("this OpenGL device can't render into %s", mln_gfx.export_kind_debug_names[EXPORT_KIND])
	}
	return {fences = exporter.fences, producer = producer, consumers = sync_kinds(device).consumer}, nil
}

// The canvas, or with `depth` its depth texture, which every slot's frames draw into.
@(private = "file")
exported_gl_ring_import :: proc(
	gpu: ^mln_gfx.Gpu,
	textures: ^Exported_Gl_Textures,
	slot: int,
	depth: bool,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	if depth && textures.canvas_depth == 0 {
		return {}, mln_gfx.Gpu_Error_Invalid("the ring has no depth texture")
	}
	desc := mln_gfx.Texture_Desc {
		label = "exported canvas depth" if depth else "exported canvas",
		size = textures.size,
		format = FRAME_DEPTH_STENCIL if depth else FRAME_COLOR,
		usage = {render_target = true},
		sample_count = 1,
	}
	name := textures.canvas_depth if depth else textures.canvas
	return gl_gpu_import_texture(container_of(gpu, Gl_Gpu, "gpu"), name, &desc), nil
}

@(private = "file")
exported_gl_ring_wait_for :: proc(
	ring: ^Exported_Gl_Ring,
	gpu: ^mln_gfx.Gpu,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	wait: Maybe(Exported_Ring_Wait),
	err: mln_gfx.Error,
) {
	consumer := consumer
	defer mln_gfx.consumer_sync_destroy(&consumer)
	if consumer.sync.kind not_in ring.consumers {
		return nil, mln_gfx.error_unsupportedf(
			"an exported ring waits for no %s",
			mln_gfx.sync_kind_debug_names[consumer.sync.kind],
		)
	}
	if consumer.sync.kind != .Sync_Fd {
		return nil, nil
	}
	file, has_file := consumer.sync_file.?
	if !has_file {
		return nil, mln_gfx.error_invalid_argument("a sync file release names no file")
	}
	fences, has_fences := &ring.fences.?
	if !has_fences {
		return nil, mln_gfx.error_unsupported("the EGL display waits for no sync files")
	}
	gl_gpu_enter(container_of(gpu, Gl_Gpu, "gpu"))
	sync := native_fences_import(fences, file) or_return
	// The sync closes the file.
	consumer.sync_file = nil
	return Exported_Ring_Wait(sync), nil
}

@(private = "file")
exported_gl_ring_prepare_submit :: proc(
	ring: ^Exported_Gl_Ring,
	gpu: ^mln_gfx.Gpu,
	textures: ^Exported_Gl_Textures,
	slot: Maybe(int),
	wait: ^Exported_Ring_Wait,
) -> bool {
	slot := slot.? or_else -1
	if slot < 0 {
		return true
	}
	self := container_of(gpu, Gl_Gpu, "gpu")
	gl_gpu_enter(self)
	if fences, has_fences := &ring.fences.?; has_fences && wait != nil {
		if err := native_fences_wait(fences, (^Native_Sync)(wait)); err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Waiting for the host's sync file failed",
				{"error", err.message},
			)
			return false
		}
	}
	exported_gl_textures_blit(textures, &self.gl_context.gl, &self.gl_context.state, slot) or_return
	if textures.canvas_depth != 0 {
		leave_host_depth(self)
	}
	return true
}

@(private = "file")
exported_gl_ring_producer_sync :: proc(
	ring: ^Exported_Gl_Ring,
	gpu: ^mln_gfx.Gpu,
) -> (
	sync_: mln_gfx.Producer_Sync,
	handed: Maybe(Exported_Ring_Handed),
	ok: bool,
) {
	fences, has_fences := &ring.fences.?
	if ring.producer != .Sync_Fd || !has_fences {
		return {}, nil, false
	}
	self := container_of(gpu, Gl_Gpu, "gpu")
	gl_gpu_enter(self)
	file, err := native_fences_signal(fences, &self.gl_context.gl)
	if err != nil {
		support.log_event(.Error, LOG_TARGET_RENDER, "Handing an exported frame over failed", {"error", err.message})
		return {}, nil, false
	}
	return mln_gfx.shared_fd_create(file, support.process_allocator()), nil, true
}

// Fails with `mln_gfx.Error_Kind.Unsupported` when the device can't export `kind`, the ring's
// layout or `producer`.
@(private = "file")
gl_exporter_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	ring: ^mln_gfx.Exported_Ring,
	kind: mln_gfx.Export_Kind,
	producer: mln_gfx.Sync_Kind,
) -> (
	exporter: Gl_Exporter,
	err: mln_gfx.Error,
) {
	name := mln_gfx.export_kind_debug_names[kind]
	if kind != EXPORT_KIND {
		return {}, mln_gfx.error_unsupportedf("an OpenGL device here exports no %s", name)
	}
	device := renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend"))
	if device.shared == nil {
		return {}, mln_gfx.error_unsupported("an exported ring needs an OpenGL device")
	}
	check_producer(device, producer) or_return
	images := device_exporter(device)
	if images == nil {
		return {}, mln_gfx.error_unsupportedf("this OpenGL device can't render into %s", name)
	}
	layout := exporter_layout(images, ring, context.allocator) or_return
	return {layout = layout, depth = ring.depth, keep_depth = ring.keep_depth}, nil
}

// Fails with `mln_gfx.Error_Kind.Failed` when a buffer or its GL objects can't be made.
// Returns memory from `allocator`; free with `exported_objects_destroy` and
// `exported_gl_textures_destroy`.
@(private = "file")
gl_exporter_allocate :: proc(
	self: ^Gl_Exporter,
	backend: ^mln_gfx.Renderer_Backend,
	size: mln_gfx.Size,
	allocator: runtime.Allocator,
) -> (
	objects: Exported_Objects,
	textures: Exported_Gl_Textures,
	err: mln_gfx.Error,
) {
	gpu := container_of(mln_gfx.renderer_backend_gpu(backend), Gl_Gpu, "gpu")
	exporter := device_exporter(&gpu.device)
	if exporter == nil {
		return {}, {}, mln_gfx.error_unsupported("an exported ring needs an OpenGL device")
	}
	gl, state := &gpu.gl_context.gl, &gpu.gl_context.state
	objects = {
		device = device_clone(&gpu.device),
		slots  = make([dynamic]Export_Slot, 0, self.depth, allocator),
	}
	if err = exported_objects_make(
		&objects,
		exporter,
		gl,
		state,
		&self.layout,
		self.depth,
		size,
		self.keep_depth,
		allocator,
	); err != nil {
		exported_objects_delete(&objects, gl, state)
		exported_objects_destroy(&objects)
		return {}, {}, err
	}
	textures = {
		slots        = make([dynamic]Exported_Slot, 0, self.depth, allocator),
		canvas       = objects.canvas,
		read         = objects.read,
		canvas_depth = objects.canvas_depth,
		size         = size,
	}
	for slot in objects.slots {
		append(&textures.slots, Exported_Slot{slot.texture, slot.framebuffer})
	}
	return objects, textures, nil
}

@(private = "file")
gl_exporter_release_images :: proc(gpu: ^mln_gfx.Gpu, objects: Exported_Objects) {
	objects := objects
	self := container_of(gpu, Gl_Gpu, "gpu")
	gl_gpu_enter(self)
	exported_objects_delete(&objects, &self.gl_context.gl, &self.gl_context.state)
	exported_objects_destroy(&objects)
}

// The buffer of the frame at `slot`, its GL texture, and its depth texture when the ring
// keeps depth: upside down from OpenGL's rows, as the buffer's readers take them. The depth
// stays on the device: neither a dmabuf nor a hardware buffer holds a depth format. Returns memory from `allocator`.
@(private = "file")
gl_exporter_frame :: proc(
	self: ^Gl_Exporter,
	objects: ^Exported_Objects,
	textures: ^Exported_Gl_Textures,
	slot: int,
	allocator: runtime.Allocator,
) -> (
	frame: mln_gfx.Exported_Frame,
	ok: bool,
) {
	if slot < 0 || slot >= len(objects.slots) {
		return {}, false
	}
	exported := &objects.slots[slot]
	frame = {
		size = textures.size,
		image = exported_memory_image(&exported.memory, &self.layout, allocator),
		texture = mln_gfx.Native_Texture_Open_Gl{texture = exported.texture, target = GL_TEXTURE_2D},
	}
	if exported.depth != 0 {
		frame.depth = mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Open_Gl {
				texture = exported.depth,
				target = GL_TEXTURE_2D,
				internal_format = GL_DEPTH24_STENCIL8,
			},
		}
	}
	return frame, true
}
