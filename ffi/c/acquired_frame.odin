package mln_ffi_c

import "core:sync"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"

// The frames of a borrowed or exported ring that the host acquires
// (`render_target.h`), and their textures (`texture.h`).

// An acquired frame, until the host releases or discards it.
//
// Always behind a reference. Crosses threads.
@(private)
Frame_Object :: struct {
	using arc:             support.Arc,
	frame_mutex:           sync.Mutex,
	frame:                 Held, // guarded by frame_mutex
	// The views that keep the frame in place.
	views:                 u32, // atomic
	// Fallback scale factor from the map when a frame result carries no view.
	fallback_scale_factor: f64,
	// The planes of an exported dmabuf, which `mln_dma_buf_frame.planes`
	// points into while the frame lives.
	dma_buf_planes:        [dynamic]mln_dma_buf_plane, // Owned.
}

// Destroying the frames gives them back to their session.
@(private = "file")
frame_object_destroy :: proc(self: ^Frame_Object) {
	held_destroy(&self.frame)
	delete(self.dma_buf_planes)
}

// What a frame's handle holds.
@(private = "file")
Held :: struct {
	// The frame, until the host releases or discards it.
	frame:     Maybe(mln_runtime.Acquired_Frame), // Owned.
	// A frame that the host discarded while a view was open on it, which
	// the session takes back once the last view ends.
	discarded: Maybe(mln_runtime.Acquired_Frame), // Owned.
}

// Destroying the frames gives them back to their session.
@(private = "file")
held_destroy :: proc(self: ^Held) {
	if frame, ok := &self.frame.?; ok {
		mln_runtime.acquired_frame_destroy(frame)
	}
	if discarded, ok := &self.discarded.?; ok {
		mln_runtime.acquired_frame_destroy(discarded)
	}
	self^ = {}
}

// The frame, or nil. Borrowed: valid until the frame is taken.
@(private = "file", require_results)
held_frame :: proc(self: ^Held) -> ^mln_runtime.Acquired_Frame {
	frame, _ := &self.frame.?
	return frame
}

// Moves the frame out, which the caller then owns.
@(private = "file", require_results)
held_take :: proc(self: ^Held) -> (frame: mln_runtime.Acquired_Frame, ok: bool) {
	frame, ok = self.frame.?
	self.frame = nil
	return frame, ok
}

@(private = "file")
frame_handles := Handle_Table(Frame_Object) {
	kind = .Acquired_Frame,
}

@(private = "file", require_results)
unsupported :: proc(message: string) -> Error {
	return error_make(.Unsupported, message)
}

@(private = "file", require_results)
target_lost :: proc() -> Error {
	return error_make(.Target_Lost, "the render session failed, or was detached, abandoned, or disposed")
}

@(private = "file", require_results)
already_released :: proc() -> Error {
	return error_invalid_state("acquired frame was already released")
}

// Locks the frame that `frame` names. Returns its object, a new strong reference that `frame_unlock` takes, and the
// frame, which is borrowed until then.
@(private = "file")
frame_lock :: proc(
	frame: mln_acquired_frame,
) -> (
	object: ^Frame_Object,
	acquired: ^mln_runtime.Acquired_Frame,
	err: Error,
) {
	object = handle_table_get(&frame_handles, u64(frame)) or_return
	sync.mutex_lock(&object.frame_mutex)
	acquired = held_frame(&object.frame)
	if acquired == nil {
		frame_unlock(object)
		return nil, nil, already_released()
	}
	return object, acquired, nil
}

// `frame_lock`, while the frame's session can still render: the frame's objects are valid until then.
@(private = "file")
live_frame_lock :: proc(
	frame: mln_acquired_frame,
) -> (
	object: ^Frame_Object,
	acquired: ^mln_runtime.Acquired_Frame,
	err: Error,
) {
	object, acquired = frame_lock(frame) or_return
	if !mln_runtime.acquired_frame_session_live(acquired) {
		frame_unlock(object)
		return nil, nil, target_lost()
	}
	return object, acquired, nil
}

@(private = "file")
frame_unlock :: proc(object: ^Frame_Object) {
	sync.mutex_unlock(&object.frame_mutex)
	support.arc_release(object)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_acquire_frame :: proc(map_: mln_map, out_frame: ^mln_acquired_frame) -> Error {
	out_handle(out_frame, "out_frame") or_return
	map_object := map_resolve(map_) or_return
	defer support.arc_release(map_object)
	acquired, ok, acquire_err := mln_runtime.map_acquire_frame(&map_object.map_)
	error_from_error(acquire_err) or_return
	if !ok {
		return nil
	}
	dma_buf_planes := make([dynamic]mln_dma_buf_plane)
	if texture := mln_runtime.acquired_frame_texture(&acquired); texture != nil {
		if exported, is_exported := &texture.kind.(mln_gfx.Exported_Image); is_exported {
			if image, is_dma_buf := &exported.(mln_gfx.Exported_Image_Dma_Buf); is_dma_buf {
				for &plane in image.planes {
					append(
						&dma_buf_planes,
						mln_dma_buf_plane{fd = i32(plane.fd.raw), offset = plane.offset, stride = plane.stride},
					)
				}
			}
		}
	}
	fallback_scale_factor := 1.0
	snapshot, snapshot_err := mln_runtime.map_snapshot(&map_object.map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	if snapshot_err == nil {
		fallback_scale_factor = snapshot.view.extent.scale_factor
	}
	object := Frame_Object {
		frame = {frame = acquired},
		fallback_scale_factor = fallback_scale_factor,
		dma_buf_planes = dma_buf_planes,
	}
	// A frame that gets no handle is destroyed, which gives it back.
	handle := handle_table_insert(&frame_handles, support.arc_create(object, frame_object_destroy)) or_return
	out_frame^ = mln_acquired_frame(handle)
	return nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_acquired_frame_get_result :: proc(frame: mln_acquired_frame, out_result: ^mln_render_frame_result) -> Error {
	require_non_null(out_result, "out_result") or_return
	check_out_size(out_result) or_return
	object, acquired := frame_lock(frame) or_return
	defer frame_unlock(object)
	result := frame_result(&acquired.frame.result)
	return write_sized(out_result, &result)
}

// The texture of `acquired`. Borrowed: valid while the frame lives and stays in
// place.
@(private = "file")
frame_texture :: proc(acquired: ^mln_runtime.Acquired_Frame) -> (texture: ^mln_engine.Frame_Texture, err: Error) {
	texture = mln_runtime.acquired_frame_texture(acquired)
	if texture == nil {
		return nil, unsupported("the frame has no texture")
	}
	return texture, nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_acquired_frame_get_info :: proc(frame: mln_acquired_frame, out_info: ^mln_acquired_frame_info) -> Error {
	require_non_null(out_info, "out_info") or_return
	check_out_size(out_info) or_return
	object, acquired := frame_lock(frame) or_return
	defer frame_unlock(object)
	texture := frame_texture(acquired) or_return
	scale_factor := object.fallback_scale_factor
	if view_, ok := &acquired.frame.result.view.?; ok {
		scale_factor = view_.extent.scale_factor
	}
	info := mln_acquired_frame_info {
		size         = size_of(mln_acquired_frame_info),
		width        = texture.size.width,
		height       = texture.size.height,
		scale_factor = scale_factor,
		slot         = u32(acquired.frame.slot),
	}
	return write_sized(out_info, &info)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_acquired_frame_get_producer_sync :: proc(frame: mln_acquired_frame, out_sync: ^mln_gpu_sync) -> Error {
	require_non_null(out_sync, "out_sync") or_return
	check_out_size(out_sync) or_return
	object, acquired := live_frame_lock(frame) or_return
	defer frame_unlock(object)
	value := c_sync(mln_runtime.acquired_frame_producer_sync(acquired))
	return write_sized(out_sync, &value)
}

// `sync_` as the header's `mln_gpu_sync`.
@(private, require_results)
c_sync :: proc(sync_: mln_gfx.Gpu_Sync) -> mln_gpu_sync {
	return mln_gpu_sync {
		size = size_of(mln_gpu_sync),
		kind = sync_kind_value(sync_.kind),
		handle = sync_.handle,
		value = sync_.value,
	}
}

// The descriptor of a sync file that `handle` names, an `int` widened with
// or without its sign: none (`ok` false) for -1, as Vulkan exports for a
// semaphore that is already signaled.
//
// Fails with `mln_style.Error_Kind.Invalid_Argument` for another negative
// value, or one that is no `int`.
@(private)
sync_file_descriptor :: proc(handle: u64) -> (fd: i32, ok: bool, err: Error) {
	descriptor, fits := support.try_int_cast(i32, i64(handle))
	if !fits && handle == u64(max(u32)) {
		descriptor, fits = -1, true
	}
	if fits && descriptor == -1 {
		return 0, false, nil
	}
	if fits && descriptor >= 0 {
		return descriptor, true, nil
	}
	return 0, false, error_invalid_argument("a sync file's handle must be a file descriptor, or -1")
}

// The kind of the host's consumer `sync_`, a known one, and a sync file of
// -1 as a finished read.
@(private)
consumer_kind :: proc(sync_: mln_gfx.Gpu_Sync) -> (value: mln_gfx.Gpu_Sync, err: Error) {
	if sync_.kind == .Sync_Fd {
		_, ok := sync_file_descriptor(sync_.handle) or_return
		if !ok {
			return mln_gfx.Gpu_Sync{kind = .Cpu_Complete}, nil
		}
	}
	return sync_, nil
}

// The host's consumer sync, which takes the sync file it names. Free it with
// `mln_gfx.consumer_sync_destroy`, which closes that file.
//
// A sync file's descriptor, which `consumer_kind` checked, is the host's
// to hand over.
@(private, require_results)
consumer_sync :: proc(sync_: mln_gfx.Gpu_Sync) -> mln_gfx.Consumer_Sync {
	if sync_.kind == .Sync_Fd {
		file: Maybe(platform.FD)
		if fd, ok, err := sync_file_descriptor(sync_.handle); err == nil && ok {
			file = platform.FD(fd)
		}
		return mln_gfx.Consumer_Sync{sync = sync_, sync_file = file}
	}
	return mln_gfx.Consumer_Sync{sync = sync_}
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_acquired_frame_release :: proc(frame: mln_acquired_frame, consumer_completion: ^mln_gpu_sync) -> Error {
	if frame == NULL {
		return error_invalid_argument("frame must be a live acquired frame handle")
	}
	if consumer_completion == nil {
		return error_invalid_argument("consumer_completion must not be null")
	}
	sync_ := read_sized(consumer_completion) or_return
	kind, known := sync_kind_of(sync_.kind)
	if known && mln_gfx.sync_kind_names_object(kind) && kind != .Sync_Fd && sync_.handle == 0 {
		return error_invalid_argument("consumer synchronization must have a nonzero handle")
	}
	// A sync file of -1 is a finished read, which every session takes.
	consumer: mln_gfx.Gpu_Sync
	if known {
		consumer = consumer_kind(mln_gfx.Gpu_Sync{kind = kind, handle = sync_.handle, value = sync_.value}) or_return
	}
	object := handle_table_get(&frame_handles, u64(frame)) or_return
	defer support.arc_release(object)
	acquired: mln_runtime.Acquired_Frame
	{
		sync.guard(&object.frame_mutex)
		if sync.atomic_load_explicit(&object.views, .Acquire) != 0 {
			return error_make(.Busy, "acquired frame has active borrowed views")
		}
		held := held_frame(&object.frame)
		if held == nil {
			return already_released()
		}
		if !known || !mln_runtime.acquired_frame_accepts(held, consumer.kind) {
			return unsupported("render backend does not support this gpu sync kind")
		}
		taken, ok := held_take(&object.frame)
		if !ok {
			return already_released()
		}
		acquired = taken
	}
	removed, _ := handle_table_remove(&frame_handles, u64(frame))
	support.arc_release(removed)
	// The host hands over a sync file with a release that succeeds, which this
	// is from here on.
	returned, unused, release_err := mln_runtime.acquired_frame_release(acquired, consumer_sync(consumer))
	err := error_from_error(release_err)
	mln_runtime.acquired_frame_destroy(&returned)
	mln_gfx.consumer_sync_destroy(&unused)
	return err
}

// Gives up `frame` without a consumer sync, as `mln_handle_dispose()` does.
// A frame that was released or disposed of already leaves nothing to do.
@(private, require_results)
acquired_frame_dispose :: proc(frame: mln_acquired_frame) -> Error {
	object := handle_table_find(&frame_handles, u64(frame)) or_return
	if object == nil {
		return nil
	}
	defer support.arc_release(object)
	acquired: mln_runtime.Acquired_Frame
	{
		sync.guard(&object.frame_mutex)
		// A release that runs at the same time took the frame first.
		taken, ok := held_take(&object.frame)
		if !ok {
			return nil
		}
		// `object` keeps the frame's memory: this isn't its last reference.
		removed, _ := handle_table_remove(&frame_handles, u64(frame))
		support.arc_release(removed)
		// A view keeps the frame's sync objects in place until it ends.
		if sync.atomic_load_explicit(&object.views, .Acquire) != 0 {
			object.frame.discarded = taken
			return nil
		}
		acquired = taken
	}
	mln_runtime.acquired_frame_discard(acquired)
	return nil
}

// A view's scope: the frame it holds in place, and the session's count of
// it.
//
// Always in a box, which `mln_acquired_frame_view_begin` hands the host and
// `mln_acquired_frame_view_end` frees, from the process allocator as
// `context.allocator` is in both.
@(private = "file")
View_Scope :: struct {
	frame: ^Frame_Object, // Strong.
	view:  mln_runtime.Frame_View, // Owned.
}

// Ends the view and releases the frame's object. The box stays its caller's to
// free.
@(private = "file")
view_scope_destroy :: proc(self: ^View_Scope) {
	support.arc_release(self.frame)
	mln_runtime.frame_view_destroy(&self.view)
	self^ = {}
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_acquired_frame_view_begin :: proc(frame: mln_acquired_frame, out_scope: ^rawptr) -> Error {
	if out_scope == nil {
		return error_invalid_argument("out_scope must not be null")
	}
	scope: View_Scope
	defer view_scope_destroy(&scope)
	scope.frame = handle_table_get(&frame_handles, u64(frame)) or_return
	{
		object := scope.frame
		sync.guard(&object.frame_mutex)
		acquired := held_frame(&object.frame)
		if acquired == nil {
			return already_released()
		}
		// The session counts the view, and checks that it can still
		// render, in one step with an abandon's check of the count.
		view_, view_err := mln_runtime.acquired_frame_view(acquired)
		error_from_error(view_err) or_return
		sync.atomic_add_explicit(&object.views, 1, .Acq_Rel)
		scope.view = view_
	}
	out_scope^ = new_clone(scope)
	scope = {}
	return nil
}

// `scope` is null or a scope that `mln_acquired_frame_view_begin()` gave
// and no call ended yet.
@(private)
mln_acquired_frame_view_end :: proc(scope: rawptr) {
	if scope == nil {
		return
	}
	// The caller's contract: a scope of `mln_acquired_frame_view_begin`, ended
	// once.
	boxed := (^View_Scope)(scope)
	ended := boxed^
	free(boxed)
	defer view_scope_destroy(&ended)
	install_logger()
	object := ended.frame
	discarded: Maybe(mln_runtime.Acquired_Frame)
	if sync.guard(&object.frame_mutex) {
		mln_runtime.frame_view_destroy(&ended.view)
		if sync.atomic_sub_explicit(&object.views, 1, .Acq_Rel) == 1 {
			discarded = object.frame.discarded
			object.frame.discarded = nil
		}
	}
	if frame, ok := discarded.?; ok {
		mln_runtime.acquired_frame_discard(frame)
	}
}

@(private = "file", require_results)
different_backend :: proc() -> Error {
	return unsupported("the frame's texture is of a different render backend")
}

@(private = "file", require_results)
other_export :: proc() -> Error {
	return unsupported("the frame's ring shares its textures in another way")
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_acquired_frame_get_texture :: proc(
	frame: mln_acquired_frame,
	kind: mln_acquired_frame_texture_kind,
	out_texture: ^mln_acquired_frame_texture,
) -> Error {
	require_non_null(out_texture, "out_texture") or_return
	check_out_size(out_texture) or_return
	if kind < .METAL || kind > .OPAQUE_FD {
		return error_invalid_argument("kind is invalid")
	}
	object, acquired := live_frame_lock(frame) or_return
	defer frame_unlock(object)
	data := texture_data(object, frame_texture(acquired) or_return, kind) or_return
	texture := mln_acquired_frame_texture {
		size = size_of(mln_acquired_frame_texture),
		kind = kind,
		data = data,
	}
	return write_sized(out_texture, &texture)
}

// The texture as the API of the session's device names it, when that is `T`'s.
@(private = "file", require_results)
native_as :: proc(texture: ^mln_engine.Frame_Texture, $T: typeid) -> (native: T, err: Error) {
	kind := mln_engine.frame_texture_native_kind(texture)
	if kind != nil {
		if value, ok := kind.(T); ok {
			return value, nil
		}
	}
	return {}, different_backend()
}

// The texture as an exported ring shares it, when it shares it as `T`.
// Borrowed: valid while `texture` is.
@(private = "file", require_results)
exported_as :: proc(texture: ^mln_engine.Frame_Texture, $T: typeid) -> (image: ^T, err: Error) {
	exported, is_exported := &texture.kind.(mln_gfx.Exported_Image)
	if !is_exported {
		return nil, unsupported("the frame's texture isn't of an exported ring")
	}
	shared, ok := &exported.(T)
	if !ok {
		return nil, other_export()
	}
	return shared, nil
}

// The frame's depth texture, when it has one of the API of `T`: zeros
// otherwise.
@(private = "file", require_results)
depth_as :: proc(texture: ^mln_engine.Frame_Texture, $T: typeid) -> (native: T, ok: bool) {
	depth := (&texture.depth.?) or_return
	return depth.texture.(T)
}

// The texture of `kind` that `texture`, of the frame `object`, has. Zeros past
// the variant, so that no stale bytes reach the caller.
@(private)
texture_data :: proc(
	object: ^Frame_Object,
	texture: ^mln_engine.Frame_Texture,
	kind: mln_acquired_frame_texture_kind,
) -> (
	data: mln_acquired_frame_texture_data,
	err: Error,
) {
	// The fields of a frame without a depth texture of the API are zeros.
	#partial switch kind {
	case .METAL:
		metal := native_as(texture, mln_engine.Frame_Texture_Kind_Metal) or_return
		depth, _ := depth_as(texture, mln_gfx.Native_Texture_Metal)
		data.metal = mln_metal_texture_frame {
			texture            = rawptr(uintptr(metal.texture)),
			device             = rawptr(uintptr(metal.device)),
			pixel_format       = metal.pixel_format,
			depth_texture      = rawptr(uintptr(depth.texture)),
			depth_pixel_format = depth.pixel_format,
		}
	case .VULKAN:
		vulkan := native_as(texture, mln_engine.Frame_Texture_Kind_Vulkan) or_return
		depth, _ := depth_as(texture, mln_gfx.Native_Texture_Vulkan)
		data.vulkan = mln_vulkan_texture_frame {
			image            = mln_vulkan_non_dispatchable_handle(vulkan.image),
			image_view       = mln_vulkan_non_dispatchable_handle(vulkan.view),
			device           = rawptr(uintptr(vulkan.device)),
			format           = u32(vulkan.format),
			layout           = u32(vulkan.layout),
			depth_image      = mln_vulkan_non_dispatchable_handle(depth.image),
			depth_image_view = mln_vulkan_non_dispatchable_handle(depth.view),
			depth_format     = u32(depth.format),
			depth_layout     = u32(depth.layout),
		}
	case .OPEN_GL:
		open_gl := native_as(texture, mln_engine.Frame_Texture_Kind_Open_Gl) or_return
		depth, _ := depth_as(texture, mln_gfx.Native_Texture_Open_Gl)
		data.open_gl = mln_open_gl_texture_frame {
			texture               = open_gl.texture,
			target                = open_gl.target,
			depth_texture         = depth.texture,
			depth_internal_format = depth.internal_format,
		}
	case .WEB_GL:
		return {}, different_backend()
	case .D3D12:
		d3d12 := native_as(texture, mln_engine.Frame_Texture_Kind_D3d12) or_return
		depth, _ := depth_as(texture, mln_gfx.Native_Texture_D3d12)
		data.d3d12 = mln_d3d12_texture_frame {
			resource       = rawptr(uintptr(d3d12.resource)),
			device         = rawptr(uintptr(d3d12.device)),
			format         = d3d12.format,
			state          = d3d12.state,
			depth_resource = rawptr(uintptr(depth.resource)),
			depth_format   = depth.format,
			depth_state    = depth.state,
		}
	case .IO_SURFACE:
		io_surface := exported_as(texture, mln_gfx.Exported_Image_Io_Surface) or_return
		data.io_surface = mln_io_surface_frame {
			surface = rawptr(uintptr(io_surface.surface)),
		}
	case .DMA_BUF:
		dma_buf := exported_as(texture, mln_gfx.Exported_Image_Dma_Buf) or_return
		data.dma_buf = mln_dma_buf_frame {
			fourcc      = dma_buf.fourcc,
			modifier    = dma_buf.modifier,
			planes      = raw_data(object.dma_buf_planes),
			plane_count = uint(len(dma_buf.planes)),
		}
	case .ANDROID_HARDWARE_BUFFER:
		buffer := exported_as(texture, mln_gfx.Exported_Image_Android_Hardware_Buffer) or_return
		data.android_hardware_buffer = mln_android_hardware_buffer_frame {
			buffer = rawptr(uintptr(buffer.buffer)),
		}
	case .DXGI_SHARED_TEXTURE:
		shared := exported_as(texture, mln_gfx.Exported_Image_Dxgi_Shared_Texture) or_return
		data.dxgi_shared_texture = mln_dxgi_shared_texture_frame {
			format = shared.format,
			handle = rawptr(uintptr(u64(shared.handle))),
		}
	case .OPAQUE_FD:
		opaque := exported_as(texture, mln_gfx.Exported_Image_Opaque_Fd) or_return
		data.opaque_fd = mln_opaque_fd_frame {
			fd              = i32(opaque.fd.raw),
			allocation_size = opaque.allocation_size,
			dedicated       = opaque.dedicated,
			format          = opaque.format,
			depth_fd        = -1,
		}
		if depth, has_depth := &texture.depth.?; has_depth {
			if export, has_export := &depth.export.?; has_export {
				if depth_fd, shares_depth := &export.(mln_gfx.Exported_Image_Opaque_Fd); shares_depth {
					data.opaque_fd.depth_fd = i32(depth_fd.fd.raw)
					data.opaque_fd.depth_allocation_size = depth_fd.allocation_size
					data.opaque_fd.depth_dedicated = depth_fd.dedicated
					data.opaque_fd.depth_format = depth_fd.format
				}
			}
		}
	case:
		return {}, error_invalid_argument("kind is invalid")
	}
	return data, nil
}
