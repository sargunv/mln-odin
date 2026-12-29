package mln_engine

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// Borrowed and exported texture-ring slot bookkeeping and acquired frames.

// A frame rendered into a borrowed or exported texture ring that the host has
// acquired from `map_acquire_frame`.
//
// It is plain owned data, so a host can pass it to another thread (for example
// a UI or compositor thread) to sample its texture and pass it back to
// `map_release_frame` or `map_discard_frame` on the map's thread. Crosses
// threads.
//
// **Ownership and lifetimes:** The target owns the primary OS objects behind
// `acquired_frame_texture` and `acquired_frame_producer_sync`; do not close or
// destroy raw file descriptors, handles, or GPU objects. GPU-side access to
// the frame's contents and raw native objects (`IOSurfaceRef`,
// `AHardwareBuffer*`, `VkSemaphore`, `MTLSharedEvent`, `GLsync`) stay valid
// until the frame is released or discarded, or until the map's target is
// cleared, replaced, abandoned, or dropped (an exported-ring resize retires
// held slots so their previous generation stays alive until released or
// discarded).
//
// `mln_gfx.Shared_Fd` and `mln_gfx.Shared_Handle` inside the frame (a dmabuf,
// an opaque fd, a sync fd, a DXGI shared texture, a D3D12 fence) keep those OS
// descriptors and NT handles open until the last owning reference drops (both
// the target/slot and any held frames or clones), so both borrowed accessors
// and their raw descriptor/handle numbers stay open even across target
// teardown. Duplicate the borrowed descriptor (`dup`) when passing
// ownership to an importing API.
//
// **Slot reuse:** Within one exported-ring generation (between resizes,
// `map_release_target`/`map_restore_exported`, or target replacement), a slot
// keeps the same backing image and fd/handle across frames, so hosts may cache
// imports per (`frame.result.generation`,
// `frame.slot`) within a map (the generation advances on
// every reallocation, including same-size restoration).
//
// Release or discard an acquired frame so its ring slot can be reused; free
// one that goes neither way with `acquired_frame_destroy`, which gives no slot
// back.
Acquired_Frame :: struct {
	// Of the `Attached_Target` whose ring the frame is from.
	ring_id:             u64,
	slot:                int,
	result:              Frame_Result, // Owned.
	producer_sync:       mln_gfx.Producer_Sync, // Owned.
	texture:             Maybe(Frame_Texture), // Owned.
	consumer_sync_kinds: mln_gfx.Sync_Kinds,
}

acquired_frame_destroy :: proc(self: ^Acquired_Frame) {
	frame_result_destroy(&self.result)
	mln_gfx.producer_sync_destroy(&self.producer_sync)
	if texture, ok := &self.texture.?; ok {
		frame_texture_destroy(texture)
	}
	self^ = {}
}

// Writes every field but the ring's id, the sync as its `mln_gfx.Gpu_Sync`.
acquired_frame_debug_format :: proc(b: ^strings.Builder, self: ^Acquired_Frame) {
	fmt.sbprintf(b, "AcquiredFrame {{ slot: %d, result: ", self.slot)
	frame_result_debug_format(b, &self.result)
	sync_ := mln_gfx.producer_sync_gpu_sync(&self.producer_sync)
	fmt.sbprintf(
		b,
		", producer_sync: GpuSync {{ kind: %s, handle: %d, value: %d }}, texture: ",
		mln_gfx.sync_kind_debug_names[sync_.kind],
		sync_.handle,
		sync_.value,
	)
	if texture, ok := &self.texture.?; ok {
		strings.write_string(b, "Some(")
		frame_texture_debug_format(b, texture)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	fmt.sbprintf(b, ", consumer_sync_kinds: SyncKinds(%d), .. }}", transmute(u8)self.consumer_sync_kinds)
}

@(private = "file")
frame_result_debug_format :: proc(b: ^strings.Builder, self: ^Frame_Result) {
	fmt.sbprintf(b, "FrameResult {{ disposition: %s, origin: ", frame_disposition_debug_names[self.disposition])
	switch origin in self.origin {
	case u64:
		fmt.sbprintf(b, "Host(%d)", origin)
	case Demand_Origin_Paced:
		strings.write_string(b, "Paced")
	case Demand_Origin_Still_Image:
		strings.write_string(b, "StillImage")
	}
	fmt.sbprintf(
		b,
		", map_update_generation: %d, generation: %d, frame_generation: %d, needs_repaint: %t, view: ",
		self.map_update_generation,
		self.generation,
		self.frame_generation,
		self.needs_repaint,
	)
	if view, ok := &self.view.?; ok {
		strings.write_string(b, "Some(")
		map_view_debug_format(b, view)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	fmt.sbprintf(b, ", mode: %s, transform: ", render_mode_debug_names[self.mode])
	support.write_rust_debug_maybe(b, self.transform, frame_transform_debug_format)
	strings.write_string(b, " }")
}

@(private = "file")
map_view_debug_format :: proc(b: ^strings.Builder, self: ^Map_View) {
	camera, extent, viewport := &self.camera, &self.extent, &self.viewport
	strings.write_string(b, "MapView { camera: Camera { center: ")
	debug_f64_fields(b, "LatLng", {{"lat", camera.center.lat}, {"lon", camera.center.lon}})
	strings.write_string(b, ", center_altitude: ")
	support.write_rust_debug_f64(b, camera.center_altitude)
	strings.write_string(b, ", focus: ")
	debug_f64_fields(b, "Focus", {{"x", camera.focus.x}, {"y", camera.focus.y}})
	angles := [?]F64_Field {
		{"zoom", camera.zoom},
		{"bearing", camera.bearing},
		{"pitch", camera.pitch},
		{"roll", camera.roll},
		{"fov", camera.fov},
	}
	for angle in angles {
		fmt.sbprintf(b, ", %s: ", angle.name)
		support.write_rust_debug_f64(b, angle.value)
	}
	fmt.sbprintf(
		b,
		" }}, extent: LogicalExtent {{ size: Size {{ width: %d, height: %d }}, scale_factor: ",
		extent.size.width,
		extent.size.height,
	)
	support.write_rust_debug_f64(b, extent.scale_factor)
	strings.write_string(b, " }, viewport: Viewport { padding: ")
	edge_insets_debug_format(b, viewport.padding)
	fmt.sbprintf(
		b,
		", north_orientation: %s, frustum_offset: ",
		north_orientation_debug_names[viewport.north_orientation],
	)
	edge_insets_debug_format(b, viewport.frustum_offset)
	fmt.sbprintf(b, ", center_clamped_to_ground: %t, camera_projection: ", viewport.center_clamped_to_ground)
	switch projection in viewport.camera_projection {
	case Camera_Projection_Perspective:
		strings.write_string(b, "Perspective")
	case Camera_Projection_Oblique:
		strings.write_string(b, "Oblique { height_offset: DVec2(")
		support.write_rust_debug_f64(b, projection.height_offset.x)
		strings.write_string(b, ", ")
		support.write_rust_debug_f64(b, projection.height_offset.y)
		strings.write_string(b, ") }")
	}
	strings.write_string(b, " }, projection: ")
	view_projection_debug_format(b, &self.projection)
	strings.write_string(b, " }")
}

@(private = "file")
edge_insets_debug_format :: proc(b: ^strings.Builder, self: Edge_Insets) {
	fields := [?]F64_Field{{"top", self.top}, {"left", self.left}, {"bottom", self.bottom}, {"right", self.right}}
	debug_f64_fields(b, "EdgeInsets", fields[:])
}

@(private = "file")
frame_transform_debug_format :: proc(b: ^strings.Builder, self: Frame_Transform) {
	strings.write_string(b, "FrameTransform { matrix: DMat4 { ")
	for axis, column in ([?]string{"x_axis", "y_axis", "z_axis", "w_axis"}) {
		fmt.sbprintf(b, ", %s: DVec4(" if column > 0 else "%s: DVec4(", axis)
		for row in 0 ..< 4 {
			if row > 0 {
				strings.write_string(b, ", ")
			}
			support.write_rust_debug_f64(b, self.matrix_[row, column])
		}
		strings.write_byte(b, ')')
	}
	fmt.sbprintf(
		b,
		" }}, clip_depth_range: %s, near_distance: ",
		mln_gfx.clip_depth_range_debug_names[self.clip_depth_range],
	)
	support.write_rust_debug_f64(b, self.near_distance)
	strings.write_string(b, ", far_distance: ")
	support.write_rust_debug_f64(b, self.far_distance)
	strings.write_string(b, ", far_depth: ")
	support.write_rust_debug_f64(b, self.far_depth)
	fmt.sbprintf(b, ", globe: %t }}", self.globe)
}

@(private = "file")
F64_Field :: struct {
	name:  string,
	value: f64,
}

// Writes a struct `name` of `f64` fields.
@(private = "file")
debug_f64_fields :: proc(b: ^strings.Builder, name: string, fields: []F64_Field) {
	fmt.sbprintf(b, "%s {{ ", name)
	for field, i in fields {
		fmt.sbprintf(b, ", %s: " if i > 0 else "%s: ", field.name)
		support.write_rust_debug_f64(b, field.value)
	}
	strings.write_string(b, " }")
}

@(private = "file")
frame_texture_debug_format :: proc(b: ^strings.Builder, self: ^Frame_Texture) {
	fmt.sbprintf(
		b,
		"FrameTexture {{ size: Size {{ width: %d, height: %d }}, kind: ",
		self.size.width,
		self.size.height,
	)
	frame_texture_kind_debug_format(b, &self.kind)
	strings.write_string(b, ", native: ")
	if native, ok := &self.native.?; ok {
		strings.write_string(b, "Some(")
		frame_texture_kind_debug_format(b, native)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, ", depth: ")
	if depth, ok := &self.depth.?; ok {
		strings.write_string(b, "Some(FrameDepth { texture: ")
		native_texture_debug_format(b, &depth.texture)
		strings.write_string(b, ", export: ")
		if export, exported := &depth.export.?; exported {
			strings.write_string(b, "Some(")
			exported_image_debug_format(b, export)
			strings.write_byte(b, ')')
		} else {
			strings.write_string(b, "None")
		}
		strings.write_string(b, " })")
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, " }")
}

@(private = "file")
frame_texture_kind_debug_format :: proc(b: ^strings.Builder, self: ^Frame_Texture_Kind) {
	switch &kind in self {
	case Frame_Texture_Kind_Vulkan:
		fmt.sbprintf(
			b,
			"Vulkan {{ image: %d, view: %d, device: %d, format: %d, layout: %d }}",
			kind.image,
			kind.view,
			kind.device,
			kind.format,
			kind.layout,
		)
	case Frame_Texture_Kind_Metal:
		fmt.sbprintf(
			b,
			"Metal {{ texture: %d, device: %d, pixel_format: %d }}",
			kind.texture,
			kind.device,
			kind.pixel_format,
		)
	case Frame_Texture_Kind_Open_Gl:
		fmt.sbprintf(b, "OpenGl {{ texture: %d, target: %d }}", kind.texture, kind.target)
	case Frame_Texture_Kind_Web_Gl:
		when ODIN_OS == .JS {
			fmt.sbprintf(b, "WebGl {{ target: %d, depth: %v }}", kind.target, kind.depth != {})
		}
	case Frame_Texture_Kind_Web_Gpu:
		strings.write_string(b, "WebGpu")
	case Frame_Texture_Kind_D3d12:
		fmt.sbprintf(
			b,
			"D3d12 {{ resource: %d, device: %d, format: %d, state: %d }}",
			kind.resource,
			kind.device,
			kind.format,
			kind.state,
		)
	case mln_gfx.Exported_Image:
		strings.write_string(b, "Exported(")
		exported_image_debug_format(b, &kind)
		strings.write_byte(b, ')')
	}
}

@(private = "file")
exported_image_debug_format :: proc(b: ^strings.Builder, self: ^mln_gfx.Exported_Image) {
	switch &image in self {
	case mln_gfx.Exported_Image_Io_Surface:
		fmt.sbprintf(b, "IoSurface {{ surface: %d }}", image.surface)
	case mln_gfx.Exported_Image_Dma_Buf:
		fmt.sbprintf(b, "DmaBuf {{ fourcc: %d, modifier: %d, planes: [", image.fourcc, image.modifier)
		for &plane, i in image.planes {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			strings.write_string(b, "DmaBufPlane { fd: ")
			shared_fd_debug_format(b, plane.fd)
			fmt.sbprintf(b, ", offset: %d, stride: %d }}", plane.offset, plane.stride)
		}
		strings.write_string(b, "] }")
	case mln_gfx.Exported_Image_Android_Hardware_Buffer:
		fmt.sbprintf(b, "AndroidHardwareBuffer {{ buffer: %d }}", image.buffer)
	case mln_gfx.Exported_Image_Opaque_Fd:
		strings.write_string(b, "OpaqueFd { fd: ")
		shared_fd_debug_format(b, image.fd)
		fmt.sbprintf(
			b,
			", allocation_size: %d, dedicated: %t, format: %d }}",
			image.allocation_size,
			image.dedicated,
			image.format,
		)
	case mln_gfx.Exported_Image_Dxgi_Shared_Texture:
		fmt.sbprintf(
			b,
			"DxgiSharedTexture {{ handle: SharedHandle {{ raw: %d }}, format: %d }}",
			u64(image.handle),
			image.format,
		)
	}
}

@(private = "file")
shared_fd_debug_format :: proc(b: ^strings.Builder, self: ^mln_gfx.Shared_Fd) {
	fmt.sbprintf(b, "SharedFd {{ inner: OwnedFd {{ fd: %d }} }}", i32(self.raw))
}

@(private = "file")
native_texture_debug_format :: proc(b: ^strings.Builder, self: ^mln_gfx.Native_Texture) {
	switch texture in self {
	case mln_gfx.Native_Texture_Vulkan:
		fmt.sbprintf(
			b,
			"Vulkan {{ image: %d, view: %d, format: %d, layout: %d }}",
			texture.image,
			texture.view,
			texture.format,
			texture.layout,
		)
	case mln_gfx.Native_Texture_Metal:
		fmt.sbprintf(b, "Metal {{ texture: %d, pixel_format: %d }}", texture.texture, texture.pixel_format)
	case mln_gfx.Native_Texture_Open_Gl:
		fmt.sbprintf(
			b,
			"OpenGl {{ texture: %d, target: %d, internal_format: %d }}",
			texture.texture,
			texture.target,
			texture.internal_format,
		)
	case mln_gfx.Native_Texture_Web_Gpu:
		strings.write_string(b, "WebGpu")
	case mln_gfx.Native_Texture_D3d12:
		fmt.sbprintf(
			b,
			"D3d12 {{ resource: %d, format: %d, state: %d }}",
			texture.resource,
			texture.format,
			texture.state,
		)
	}
}

// Takes ownership of `published`. Free the frame with
// `acquired_frame_destroy`.
@(private, require_results)
acquired_frame_make :: proc(
	ring_id: u64,
	slot: int,
	published: Published_Frame,
	consumer_sync_kinds: mln_gfx.Sync_Kinds,
) -> Acquired_Frame {
	return {
		ring_id = ring_id,
		slot = slot,
		result = published.result,
		producer_sync = published.sync,
		texture = published.texture,
		consumer_sync_kinds = consumer_sync_kinds,
	}
}

// What to wait for before reading the frame's texture.
//
// Native GPU sync objects (`VkSemaphore`, `MTLSharedEvent`, `GLsync`) and
// GPU-side waits belong to the target and stay valid until the frame is
// released or discarded, or until the target is cleared, replaced, abandoned,
// or dropped; do not close or destroy raw descriptors, handles, or GPU
// objects. For `.Sync_Fd` and `.D3d12_Fence`, this frame retains the
// underlying OS handle so both `handle` and `acquired_frame_producer_sync_fd`
// stay open until the last owning reference drops, including across target
// teardown (see the docs on `Acquired_Frame` and `mln_gfx.Gpu_Sync`).
@(require_results)
acquired_frame_producer_sync :: proc(self: ^Acquired_Frame) -> mln_gfx.Gpu_Sync {
	return mln_gfx.producer_sync_gpu_sync(&self.producer_sync)
}

// The texture or exported image that holds this frame, or nil. Borrowed: valid
// while the frame lives and stays in place.
@(require_results)
acquired_frame_texture :: proc(self: ^Acquired_Frame) -> ^Frame_Texture {
	texture, _ := &self.texture.?
	return texture
}

// Borrows the file descriptor of dmabuf `plane`, when this frame holds a
// `mln_gfx.Exported_Image_Dma_Buf`: valid while the frame lives.
//
// Duplicate it (`dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
acquired_frame_dma_buf_plane_fd :: proc(self: ^Acquired_Frame, plane: int) -> (fd: platform.FD, ok: bool) {
	texture := (&self.texture.?) or_return
	return frame_texture_dma_buf_plane_fd(texture, plane)
}

// Borrows the opaque memory file descriptor, when this frame holds a
// `mln_gfx.Exported_Image_Opaque_Fd`: valid while the frame lives.
//
// Duplicate it (`dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
acquired_frame_opaque_fd :: proc(self: ^Acquired_Frame) -> (fd: platform.FD, ok: bool) {
	texture := (&self.texture.?) or_return
	return frame_texture_opaque_fd(texture)
}

// Borrows the producer sync file descriptor, when
// `acquired_frame_producer_sync` has the kind `.Sync_Fd`: valid while the
// frame lives.
//
// Duplicate it (`dup`) if your importing API takes ownership of the
// descriptor.
@(require_results)
acquired_frame_producer_sync_fd :: proc(self: ^Acquired_Frame) -> (fd: platform.FD, ok: bool) {
	return mln_gfx.producer_sync_as_fd(&self.producer_sync)
}

// Whether `map_release_frame` accepts a consumer sync of `kind` for this
// frame.
@(require_results)
acquired_frame_accepts :: proc(self: ^Acquired_Frame, kind: mln_gfx.Sync_Kind) -> bool {
	return kind in self.consumer_sync_kinds
}

// Error returned by `map_release_frame`; nil is success.
//
// When validation fails before the frame is consumed (such as a frame belonging
// to another map/target, or an unsupported consumer sync kind), `frame` and
// `consumer` are returned intact so the caller can retry or discard the frame
// without losing the slot: take them out of the error, or free them with
// `release_frame_error_destroy`. The error itself and its `error` live in temp
// memory.
Release_Frame_Error :: distinct ^Release_Frame_Error_Data

// The data a `Release_Frame_Error` points at.
Release_Frame_Error_Data :: struct {
	// Why releasing the frame failed.
	error:    mln_style.Error, // Borrowed: valid as long as this struct, in temp memory.
	// The unconsumed frame, when validation failed before releasing the slot.
	frame:    Maybe(Acquired_Frame), // Owned.
	// The unconsumed consumer sync, returned alongside `frame`.
	consumer: Maybe(mln_gfx.Consumer_Sync), // Owned.
}

// Destroys the frame and the consumer sync that the caller didn't take.
release_frame_error_destroy :: proc(err: ^Release_Frame_Error) {
	if err^ == nil {
		return
	}
	if frame, ok := &err^.frame.?; ok {
		acquired_frame_destroy(frame)
	}
	err^.frame = nil
	if consumer, ok := &err^.consumer.?; ok {
		mln_gfx.consumer_sync_destroy(consumer)
	}
	err^.consumer = nil
	err^ = nil
}

// Writes the text of `error`.
release_frame_error_format :: proc(b: ^strings.Builder, err: Release_Frame_Error) {
	if err == nil {
		return
	}
	mln_style.error_format(b, err.error)
}

// Error returned by `map_discard_frame` when the frame does not belong to the
// map's currently attached ring; nil is success.
//
// Take `frame` out of it, or free it with `discard_frame_error_destroy`. The
// error itself and its `error` live in temp memory.
Discard_Frame_Error :: distinct ^Discard_Frame_Error_Data

// The data a `Discard_Frame_Error` points at.
Discard_Frame_Error_Data :: struct {
	// Why discarding the frame failed.
	error: mln_style.Error, // Borrowed: valid as long as this struct, in temp memory.
	// The unconsumed frame, so the caller can return it to its owning map.
	frame: Acquired_Frame, // Owned.
}

// Destroys the frame that the caller didn't take.
discard_frame_error_destroy :: proc(err: ^Discard_Frame_Error) {
	if err^ == nil {
		return
	}
	acquired_frame_destroy(&err^.frame)
	err^ = nil
}

// Writes the text of `error`.
discard_frame_error_format :: proc(b: ^strings.Builder, err: Discard_Frame_Error) {
	if err == nil {
		return
	}
	mln_style.error_format(b, err.error)
}

// A frame rendered into a ring slot, paired with its producer sync and texture
// metadata, waiting to be acquired by the host.
//
// Free one with `published_frame_destroy`. Crosses threads.
Published_Frame :: struct {
	result:  Frame_Result, // Owned.
	sync:    mln_gfx.Producer_Sync, // Owned.
	texture: Maybe(Frame_Texture), // Owned.
}

// Shares the descriptors and handles. Returns memory from `allocator`; free it
// with `published_frame_destroy`.
@(require_results)
published_frame_clone :: proc(self: ^Published_Frame, allocator := context.allocator) -> Published_Frame {
	frame := Published_Frame {
		result = frame_result_clone(&self.result, allocator),
		sync   = mln_gfx.producer_sync_clone(&self.sync),
	}
	if texture, ok := &self.texture.?; ok {
		frame.texture = frame_texture_clone(texture, allocator)
	}
	return frame
}

published_frame_destroy :: proc(self: ^Published_Frame) {
	frame_result_destroy(&self.result)
	mln_gfx.producer_sync_destroy(&self.sync)
	if texture, ok := &self.texture.?; ok {
		frame_texture_destroy(texture)
	}
	self^ = {}
}

// Which slot of a texture ring the next frame should render into.
Ring_Pick :: union #no_nil {
	Ring_Pick_None,
	// The ring's texture at this slot, which is now marked as rendering.
	int,
	Ring_Pick_Full,
	Ring_Pick_Quarantined,
}

// No slot needed for this frame.
Ring_Pick_None :: struct {}

// Every non-quarantined slot is currently acquired or rendering.
Ring_Pick_Full :: struct {}

// Every slot is quarantined and may not be rendered into again until the ring
// is released or replaced with different textures.
Ring_Pick_Quarantined :: struct {}

// Per-slot state of a borrowed or exported texture ring.
//
// Free one with `ring_slot_destroy`.
@(private = "file")
Ring_Slot :: struct {
	// The newest frame rendered into this slot that the host hasn't acquired.
	frame:       Maybe(Published_Frame), // Owned.
	acquired:    bool,
	rendering:   bool,
	// The host's GPU may still read the texture, so the target renders into
	// it no more, even if a replacement ring names it again, until a release
	// of the ring.
	quarantined: bool,
	// The host holds an exported ring's image from before a resize, which
	// gave the slot a new image that never reached the host: discarding or
	// failing to release the old image quarantines nothing.
	retired:     bool,
}

// Returns memory from `allocator`; free it with `ring_slot_destroy`.
@(private = "file", require_results)
ring_slot_clone :: proc(self: ^Ring_Slot, allocator := context.allocator) -> Ring_Slot {
	slot := self^
	if frame, ok := &self.frame.?; ok {
		slot.frame = published_frame_clone(frame, allocator)
	}
	return slot
}

@(private = "file")
ring_slot_destroy :: proc(self: ^Ring_Slot) {
	ring_slot_set_frame(self, nil)
	self^ = {}
}

@(private = "file", require_results)
ring_slot_busy :: proc(self: ^Ring_Slot) -> bool {
	return self.acquired || self.rendering || self.quarantined
}

// Destroys the frame that the slot had, and takes ownership of `frame`.
@(private = "file")
ring_slot_set_frame :: proc(self: ^Ring_Slot, frame: Maybe(Published_Frame)) {
	if previous, ok := &self.frame.?; ok {
		published_frame_destroy(previous)
	}
	self.frame = frame
}

// The generation of the slot's frame, or 0 without one.
@(private = "file", require_results)
ring_slot_frame_generation :: proc(self: ^Ring_Slot) -> u64 {
	frame, ok := &self.frame.?
	return frame.result.frame_generation if ok else 0
}

// Pure slot state machine for borrowed and exported texture rings, shared by
// `Map` and FFI runtime adapters.
//
// The zero value is a state without slots. Free one with `ring_state_destroy`.
Ring_State :: struct {
	slots: [dynamic]Ring_Slot, // Owned, with the slots.
	// Next slot index to try first, so freed slots with pending consumer GPU
	// fences are reused last instead of immediately ping-ponging on slot 0.
	next:  int,
}

// Creates a ring state with `depth` empty slots (or `0` for non-ring
// targets). Returns memory from `allocator`; free it with
// `ring_state_destroy`.
@(require_results)
ring_state_make :: proc(depth: int, allocator := context.allocator) -> Ring_State {
	return {slots = make([dynamic]Ring_Slot, depth, allocator)}
}

// Returns memory from `allocator`; free it with `ring_state_destroy`.
@(require_results)
ring_state_clone :: proc(self: ^Ring_State, allocator := context.allocator) -> Ring_State {
	slots := make([dynamic]Ring_Slot, 0, len(self.slots), allocator)
	for &slot in self.slots {
		append(&slots, ring_slot_clone(&slot, allocator))
	}
	return {slots = slots, next = self.next}
}

ring_state_destroy :: proc(self: ^Ring_State) {
	support.destroy_list(&self.slots, ring_slot_destroy)
	self^ = {}
}

// Number of slots in the ring.
@(require_results)
ring_state_depth :: proc(self: ^Ring_State) -> int {
	return len(self.slots)
}

// Whether this state has no ring slots.
@(require_results)
ring_state_is_empty :: proc(self: ^Ring_State) -> bool {
	return len(self.slots) == 0
}

// Number of slots currently acquired by the host.
@(require_results)
ring_state_acquired_count :: proc(self: ^Ring_State) -> int {
	count := 0
	for slot in self.slots {
		if slot.acquired {
			count += 1
		}
	}
	return count
}

// Whether the ring is non-empty and every slot is quarantined.
@(require_results)
ring_state_all_quarantined :: proc(self: ^Ring_State) -> bool {
	if len(self.slots) == 0 {
		return false
	}
	for slot in self.slots {
		if !slot.quarantined {
			return false
		}
	}
	return true
}

// Reports a quarantined ring even when idle. Only a draw reserves a slot and
// evicts an unacquired frame.
ring_state_pick_slot :: proc(self: ^Ring_State, draw: bool) -> Ring_Pick {
	if ring_state_all_quarantined(self) {
		return Ring_Pick_Quarantined{}
	}
	if !draw || len(self.slots) == 0 {
		return Ring_Pick_None{}
	}
	len_ := len(self.slots)
	start := self.next % len_
	picked, found := 0, false
	// The first free slot without a frame.
	for offset in 0 ..< len_ {
		index := (start + offset) % len_
		slot := &self.slots[index]
		if !ring_slot_busy(slot) && slot.frame == nil {
			picked, found = index, true
			break
		}
	}
	if !found {
		// The first of the oldest frames.
		oldest: u64
		for offset in 0 ..< len_ {
			index := (start + offset) % len_
			slot := &self.slots[index]
			if ring_slot_busy(slot) {
				continue
			}
			generation := ring_slot_frame_generation(slot)
			if !found || generation < oldest {
				picked, oldest, found = index, generation, true
			}
		}
	}
	if !found {
		return Ring_Pick_Full{}
	}
	slot := &self.slots[picked]
	slot.rendering = true
	ring_slot_set_frame(slot, nil)
	self.next = (picked + 1) % len_
	return picked
}

// Finishes rendering into `slot`, clearing its `rendering` flag and publishing
// `published` (if any) for the host to acquire. Takes ownership of
// `published` on every path.
ring_state_finish_slot :: proc(self: ^Ring_State, slot: int, published: Maybe(Published_Frame)) {
	published := published
	if slot < 0 || slot >= len(self.slots) {
		if frame, ok := &published.?; ok {
			published_frame_destroy(frame)
		}
		return
	}
	entry := &self.slots[slot]
	entry.rendering = false
	ring_slot_set_frame(entry, published)
}

// Takes the newest unacquired frame rendered into the ring, discarding any
// older unacquired frames so the host always receives the latest one. `ok`
// is false when the ring has no such frame. Free the frame with
// `acquired_frame_destroy`.
@(require_results)
ring_state_acquire :: proc(
	self: ^Ring_State,
	id: u64,
	target: Target_Kind,
) -> (
	frame: Acquired_Frame,
	ok: bool,
	err: mln_style.Error,
) {
	plan, is_ring := target_kind_ring(target)
	if !is_ring {
		return {}, false, mln_style.error_unsupported("only a ring target exposes acquired frames")
	}
	slot, published, found := ring_state_acquire_newest(self)
	if !found {
		return
	}
	return acquired_frame_make(id, slot, published, plan.consumer), true, nil
}

// The caller owns `frame`.
@(private, require_results)
ring_state_acquire_newest :: proc(self: ^Ring_State) -> (slot: int, frame: Published_Frame, ok: bool) {
	// The last of the newest frames.
	newest, found := 0, false
	newest_generation: u64
	for &candidate, index in self.slots {
		if candidate.acquired || candidate.frame == nil {
			continue
		}
		generation := ring_slot_frame_generation(&candidate)
		if !found || generation >= newest_generation {
			newest, newest_generation, found = index, generation, true
		}
	}
	if !found {
		return
	}
	for &entry, other in self.slots {
		if other != newest && !entry.acquired {
			ring_slot_set_frame(&entry, nil)
		}
	}
	entry := &self.slots[newest]
	frame = entry.frame.? or_return
	entry.frame = nil
	entry.acquired = true
	return newest, frame, true
}

// Completes releasing `slot` with a consumer sync of `kind`.
//
// Without a successful wait the host's GPU may still be reading the texture,
// so quarantine it unless the slot was retired or the CPU waited.
ring_state_finish_release :: proc(
	self: ^Ring_State,
	slot: int,
	kind: mln_gfx.Sync_Kind,
	outcome: Slot_Release_Outcome,
) -> (
	err: mln_style.Error,
) {
	_, released := outcome.(Slot_Release_Outcome_Released)
	ring_state_complete_release(self, slot, kind, released)
	if failed, ok := outcome.(Slot_Release_Outcome_Failed); ok {
		return mln_style.Error(failed)
	}
	return nil
}

// Return a slot after a sync wait, or after teardown prevented the wait.
ring_state_complete_release :: proc(self: ^Ring_State, slot: int, kind: Maybe(mln_gfx.Sync_Kind), succeeded: bool) {
	if slot < 0 || slot >= len(self.slots) {
		return
	}
	entry := &self.slots[slot]
	entry.acquired = false
	waited_with, ok := kind.?
	unsafe_wait := !ok || waited_with != .Cpu_Complete
	entry.quarantined ||= !succeeded && unsafe_wait && !entry.retired
	entry.retired = false
}

// Marks `slot` as discarded without a consumer sync, quarantining it unless it
// was retired by an exported-ring resize.
ring_state_mark_discarded :: proc(self: ^Ring_State, slot: int) {
	if slot < 0 || slot >= len(self.slots) {
		return
	}
	entry := &self.slots[slot]
	entry.acquired = false
	entry.quarantined = !entry.retired
	entry.retired = false
}

// Updates slot state after replacing a borrowed ring with `new_` (which
// previously used `old`, or no ring for nil).
//
// Clears unacquired frames and preserves quarantine on any slot whose texture
// matches a quarantined slot in `old`.
ring_state_on_set_ring :: proc(self: ^Ring_State, old, new_: ^Borrowed_Ring) {
	quarantined := make([]bool, len(self.slots), context.temp_allocator)
	for &still_read, slot in quarantined {
		if old == nil {
			continue
		}
		for entry, old_slot in self.slots {
			if entry.quarantined && borrowed_ring_same_texture(new_, slot, old, old_slot) {
				still_read = true
				break
			}
		}
	}
	for &entry, slot in self.slots {
		ring_slot_set_frame(&entry, nil)
		entry.quarantined = quarantined[slot]
	}
}

// Returns the indices of slots currently acquired by the host. Returns memory
// from `allocator`; free it with `delete`.
@(require_results)
ring_state_held_slots :: proc(self: ^Ring_State, allocator := context.allocator) -> []int {
	held := make([dynamic]int, allocator)
	for slot, index in self.slots {
		if slot.acquired {
			append(&held, index)
		}
	}
	return held[:]
}

// Updates slot state after an exported ring allocated new images: clears
// unacquired frames, marks acquired slots as retired (their old images live in
// a retired generation), and clears quarantine on unacquired slots (which now
// back fresh images).
ring_state_on_exported_resized :: proc(self: ^Ring_State) {
	for &slot in self.slots {
		if slot.acquired {
			slot.retired = true
		} else {
			ring_slot_set_frame(&slot, nil)
			slot.quarantined = false
		}
	}
}

// Clears all unacquired frames and quarantine flags (for example after
// releasing or restoring a ring's textures/images).
ring_state_reset_slots :: proc(self: ^Ring_State) {
	for &slot in self.slots {
		ring_slot_set_frame(&slot, nil)
		slot.quarantined = false
	}
	self.next = 0
}
