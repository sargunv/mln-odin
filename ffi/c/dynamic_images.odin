package mln_ffi_c

@(require) import "base:intrinsics" // feature: metal
import "core:slice"
import "core:strings"
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import "mln:support"
@(require) import "mln:sys/platform" // feature: vulkan
@(require) import vk "vendor:vulkan" // feature: vulkan

// Dynamic style image and image source GPU frame publication (`style.h`):
// `mln_map_update_dynamic_images()`.

// Release callback hook

// Validated `mln_gpu_image_release` not yet owned by the library. Dropping it
// with `pending_release_destroy`, without `pending_release_accept`, leaves
// `user_data` with the caller.
@(private)
Pending_Release :: struct {
	callback:     mln_gpu_image_release_callback, // Never nil.
	registration: Registration, // Owned.
}

// Checks a frame's `on_release`: nil for a disabled one, which must neither
// retain user data nor name a queue.
//
// What queued calls share is memory from `allocator`, which any thread may free
// to.
@(private, require_results)
pending_release_make :: proc(
	release: ^mln_gpu_image_release,
	allocator := context.allocator,
) -> (
	value: Maybe(Pending_Release),
	err: Error,
) {
	if release.callback == nil {
		if release.release_user_data != nil {
			return nil, error_invalid_argument("a disabled release callback must not retain user data")
		}
		if release.queue != NULL {
			return nil, error_invalid_argument("a disabled release callback must not name a queue")
		}
		return nil, nil
	}
	callback, registration := registration_make(
		"mln_gpu_image_release",
		release.callback,
		release.user_data,
		release.release_user_data,
		release.queue,
		allocator,
	) or_return
	return Pending_Release{callback = callback, registration = registration}, nil
}

// Hands the user data to the library. Takes ownership of `self`.
//
// The result, for `mln_gfx.gpu_image_with_owner`, is a strong reference to a
// `Release_Hook`, whose last release runs `release_hook_destroy` on any thread.
// Returns memory from `allocator`; let go of it with `support.arc_release`.
@(private, require_results)
pending_release_accept :: proc(self: Pending_Release, allocator := context.allocator) -> ^support.Arc_Erased {
	self := self
	registration_accept(&self.registration)
	hook := Release_Hook {
		callback     = self.callback,
		registration = self.registration,
	}
	return support.arc_erased_create(support.erased_make(hook, release_hook_destroy, allocator), allocator)
}

// Leaves the user data with the caller, as the registration was never accepted.
@(private)
pending_release_destroy :: proc(self: ^Pending_Release) {
	registration_destroy(&self.registration)
	self^ = {}
}

// Invokes the host's accepted `mln_gpu_image_release` when the last reference
// to the published `mln_gfx.Gpu_Image` drops. Crosses threads.
@(private)
Release_Hook :: struct {
	callback:     mln_gpu_image_release_callback, // Never nil.
	registration: Registration, // Owned.
}

// Calls the host's release callback, once, now that the published texture is
// free, then destroys the registration, which releases the user data after that
// call.
@(private)
release_hook_destroy :: proc(self: ^Release_Hook) {
	if self.callback == nil {
		return
	}
	// A direct call ends before `registration_deliver` returns.
	allocator := context.allocator
	if queued, ok := self.registration.(Registration_Queued); ok {
		allocator = queued.queue.arc.allocator
	}
	registration_deliver(
		&self.registration,
		support.task_make(
			self.callback,
			proc(callback: ^mln_gpu_image_release_callback, user_data: User_Data) {
				// The host's release callback, called once when the published
				// texture is free.
				callback^(rawptr(user_data))
			},
			allocator,
		),
	)
	registration_destroy(&self.registration)
	self^ = {}
}

// Sync & region validation

@(private, require_results)
unsupported_sync :: proc() -> Error {
	return error_make(.Unsupported, "ready_sync kind is not supported for this frame kind")
}

// Parses an embedded `mln_gpu_sync` (`size` is ignored per the header
// contract): nil when there is nothing to wait for.
@(private, require_results)
parse_sync :: proc(sync_: ^mln_gpu_sync) -> (ready: Maybe(mln_gpu_sync), err: Error) {
	#partial switch sync_.kind {
	case .CPU_COMPLETE:
		return nil, nil
	case .QUEUE_ORDER:
		return sync_^, nil
	case .OPEN_GL_FENCE, .VULKAN_TIMELINE_SEMAPHORE, .METAL_SHARED_EVENT, .D3D12_FENCE:
		if sync_.handle == 0 {
			return nil, error_invalid_argument("mln_gpu_image_frame.ready_sync.handle must not be 0")
		}
		return sync_^, nil
	case .SYNC_FD:
		_, ok := sync_file_descriptor(sync_.handle) or_return
		return sync_^ if ok else nil, nil
	}
	return nil, error_invalid_argument("mln_gpu_image_frame.ready_sync.kind is invalid")
}

// What one of the regions of `parse_regions` updates, and its rectangle in the
// texture.
@(private)
Placed_Region :: struct {
	target: mln_engine.Dynamic_Image_Target, // Owned: its ID is from the list's allocator.
	region: mln_gfx.Texture_Region,
}

// Frees each target's ID and the list.
@(private = "file")
placed_destroy :: proc(placed: ^[dynamic]Placed_Region) {
	for &region in placed {
		mln_engine.dynamic_image_target_destroy(&region.target, placed.allocator)
	}
	delete(placed^)
	placed^ = {}
}

// Validates `regions` against a texture of `size`.
//
// `regions` points to `region_count` readable entries with valid `id` views
// when `region_count` is nonzero. Returns memory from `allocator`; a failed
// call returns none.
@(private, require_results)
parse_regions :: proc(
	regions: ^mln_dynamic_image_region,
	region_count: uint,
	size: mln_gfx.Size,
	allocator := context.allocator,
) -> (
	placed: [dynamic]Placed_Region,
	err: Error,
) {
	if region_count == 0 {
		return {}, error_invalid_argument("regions must not be empty")
	}
	if regions == nil {
		return {}, error_invalid_argument("regions must not be null when region_count is nonzero")
	}
	entries := slice.from_ptr(regions, int(region_count))
	parsed := make([dynamic]Placed_Region, 0, len(entries), allocator)
	defer if err != nil {
		placed_destroy(&parsed)
	}
	for region in entries {
		id := required_text(region.id, "id", allocator) or_return
		// Empty, once the target has it.
		defer delete(id, allocator)
		rect := mln_gfx.Texture_Region {
			x    = region.x,
			y    = region.y,
			size = {region.width, region.height},
		}
		if _, rect_err := mln_gfx.texture_region_bytes_per_row(&rect, size, .Rgba8_Unorm); rect_err != nil {
			message := strings.builder_make(context.temp_allocator)
			mln_gfx.gpu_error_format(&message, rect_err)
			return {}, error_invalid_argument(strings.to_string(message))
		}
		target: mln_engine.Dynamic_Image_Target
		#partial switch region.kind {
		case .STYLE_IMAGE:
			target = mln_engine.Dynamic_Image_Target_Style_Image(id)
		case .IMAGE_SOURCE:
			target = mln_engine.Dynamic_Image_Target_Image_Source(id)
		case:
			return {}, error_invalid_argument("mln_dynamic_image_region.kind is invalid")
		}
		id = ""
		append(&parsed, Placed_Region{target, rect})
	}
	return parsed, nil
}

// Per-backend Gpu_Image builders

when BACKEND_METAL {
	// `^MTL.Texture`, spelled through the backend, since only `_darwin` files
	// import vendor:darwin.
	@(private = "file")
	Metal_Texture_Pointer :: intrinsics.type_field_type(mln_mtl.Metal_Image, "texture")

	// `^MTL.Event`, likewise.
	@(private = "file")
	Metal_Event_Pointer :: intrinsics.type_proc_parameter_type(type_of(mln_mtl.metal_image_wait_for), 1)

	// The event that the producer signals, and the value to wait for.
	@(private = "file")
	Metal_Ready_Event :: struct {
		event: Metal_Event_Pointer, // Borrowed: valid until the call that names it returns.
		value: u64,
	}

	@(private = "file", require_results)
	parse_metal_ready :: proc(ready: Maybe(mln_gpu_sync)) -> (event: Metal_Ready_Event, ok: bool, err: Error) {
		s, waits := ready.?
		if !waits || s.kind == .QUEUE_ORDER {
			return {}, false, nil
		}
		if s.kind == .METAL_SHARED_EVENT {
			ptr := Metal_Event_Pointer(uintptr(s.handle))
			if ptr == nil {
				return {}, false, error_invalid_argument("ready_sync.handle must not be null")
			}
			return Metal_Ready_Event{ptr, s.value}, true, nil
		}
		return {}, false, unsupported_sync()
	}

	// `texture_ptr` is nil or a live Metal texture, which the image retains.
	// Returns memory from `allocator`, which any thread may free to.
	@(private = "file", require_results)
	build_metal_texture :: proc(
		texture_ptr: Metal_Texture_Pointer,
		ready: Maybe(mln_gpu_sync),
		allocator := context.allocator,
	) -> (
		source: ^mln_gfx.Gpu_Image,
		size: mln_gfx.Size,
		err: Error,
	) {
		if texture_ptr == nil {
			return {}, {}, error_invalid_argument("missing Metal texture")
		}
		size = {u32(texture_ptr->width()), u32(texture_ptr->height())}
		ready_event, waits := parse_metal_ready(ready) or_return
		image, image_err := mln_mtl.metal_image_make(texture_ptr)
		error_from_error(image_err) or_return
		if waits {
			mln_mtl.metal_image_wait_for(&image, ready_event.event, ready_event.value)
		}
		return mln_gfx.gpu_image_create(image, mln_mtl.metal_image_destroy, allocator), size, nil
	}

	// `surface_ptr` is nil or a live `IOSurfaceRef`, which the image retains.
	// Returns memory from `allocator`, which any thread may free to.
	@(private = "file", require_results)
	build_io_surface :: proc(
		surface_ptr: rawptr,
		ready: Maybe(mln_gpu_sync),
		allocator := context.allocator,
	) -> (
		source: ^mln_gfx.Gpu_Image,
		size: mln_gfx.Size,
		err: Error,
	) {
		if surface_ptr == nil {
			return {}, {}, error_invalid_argument("missing IOSurface")
		}
		surface := intrinsics.type_field_type(mln_mtl.Io_Surface_Image, "surface")(surface_ptr)
		ready_event, waits := parse_metal_ready(ready) or_return
		image, image_err := mln_mtl.io_surface_image_make(surface)
		error_from_error(image_err) or_return
		if waits {
			mln_mtl.io_surface_image_wait_for(&image, ready_event.event, ready_event.value)
		}
		size = image.size
		return mln_gfx.gpu_image_create(image, mln_mtl.io_surface_image_destroy, allocator), size, nil
	}
}

when ODIN_OS != .Windows {
	// Duplicates a caller-owned sync file descriptor so the caller keeps its
	// fd; not `ok` for one that has signaled. The caller owns `fd`.
	@(private = "file", require_results)
	dup_sync_fd :: proc(handle: u64) -> (fd: platform.FD, ok: bool, err: Error) {
		raw, waits := sync_file_descriptor(handle) or_return
		if !waits {
			return {}, false, nil
		}
		clone, errno := platform.fd_clone(platform.FD(raw))
		if errno != platform.NO_ERROR {
			return {}, false, error_invalid_argumentf("ready_sync.handle is not a valid sync file descriptor: %s", platform.error_string(errno))
		}
		return clone, true, nil
	}
}

// `frame` names a live `AHardwareBuffer`, which the image takes a reference to. Returns
// memory from `allocator`, which any thread may free to.
@(private = "file", require_results)
build_hardware_buffer_image :: proc(
	frame: mln_android_hardware_buffer_image_frame,
	ready: Maybe(mln_gpu_sync),
	allocator := context.allocator,
) -> (
	source: ^mln_gfx.Gpu_Image,
	size: mln_gfx.Size,
	err: Error,
) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if s, waits := ready.?; waits && s.kind != .SYNC_FD {
			return nil, {}, unsupported_sync()
		}
		if frame.buffer == nil {
			return nil, {}, error_invalid_argument("missing AHardwareBuffer")
		}
		sync_file: Maybe(platform.FD)
		if s, waits := ready.?; waits {
			if file, signals := dup_sync_fd(s.handle) or_return; signals {
				sync_file = file
			}
		}
		image, image_err := mln_gfx.hardware_buffer_image_make(mln_gfx.Hardware_Buffer(frame.buffer), sync_file)
		if image_err != nil {
			if file, waits := sync_file.?; waits {
				platform.fd_close(file)
			}
			return nil, {}, error_from_error(image_err)
		}
		size = image.size
		return mln_gfx.gpu_image_create(image, mln_gfx.hardware_buffer_image_destroy, allocator), size, nil
	} else {
		return nil, {}, error_from_error(mln_gfx.error_unsupported("Android hardware buffer dynamic images"))
	}
}

when BACKEND_VULKAN {
	// What a copy from the producer's image waits for. Free it with
	// `mln_vulkan.vulkan_ready_destroy`.
	@(private = "file", require_results)
	parse_vulkan_ready :: proc(ready: Maybe(mln_gpu_sync)) -> (waits_for: mln_vulkan.Vulkan_Ready, err: Error) {
		s, waits := ready.?
		if !waits {
			return nil, nil
		}
		#partial switch s.kind {
		case .QUEUE_ORDER:
			return nil, nil
		case .VULKAN_TIMELINE_SEMAPHORE:
			return mln_vulkan.Vulkan_Ready_Timeline_Semaphore{semaphore = vk.Semaphore(s.handle), value = s.value}, nil
		case .SYNC_FD:
			when ODIN_OS != .Windows {
				fd, signals := dup_sync_fd(s.handle) or_return
				if !signals {
					return nil, nil
				}
				return mln_vulkan.Vulkan_Ready_Sync_Fd(fd), nil
			}
		}
		return nil, unsupported_sync()
	}

	// `frame` names an image of its device, both live until the frame's
	// `on_release`. Returns memory from `allocator`, which any thread may free
	// to.
	@(private = "file", require_results)
	build_vulkan_image :: proc(
		frame: ^mln_vulkan_image_frame,
		ready: Maybe(mln_gpu_sync),
		allocator := context.allocator,
	) -> (
		source: ^mln_gfx.Gpu_Image,
		size: mln_gfx.Size,
		err: Error,
	) {
		device := get(frame.device) or_return
		defer mln_engine.target_device_destroy(&device)
		vulkan, is_vulkan := &device.(mln_engine.Target_Device_Vulkan)
		if !is_vulkan {
			return nil, {}, error_invalid_argument("mln_vulkan_image_frame.device must be a Vulkan mln_gpu_device")
		}
		if frame.image == 0 {
			return nil, {}, error_invalid_argument("mln_vulkan_image_frame.image must not be 0")
		}
		size = {frame.width, frame.height}
		if mln_gfx.size_is_empty(size) {
			return nil, {}, error_invalid_argument("mln_vulkan_image_frame dimensions must be positive")
		}
		layout := vk.ImageLayout(frame.layout)
		if layout == .UNDEFINED {
			return nil, {}, error_invalid_argument("mln_vulkan_image_frame.layout must not be VK_IMAGE_LAYOUT_UNDEFINED")
		}
		waits_for := parse_vulkan_ready(ready) or_return
		image := mln_vulkan.vulkan_image_make(vulkan, vk.Image(frame.image), size, nil)
		image.layout = layout
		image.ready = waits_for
		return mln_vulkan.vulkan_image_publish(image, allocator), size, nil
	}
}

when BACKEND_GL {
	// What a copy from the producer's texture waits for: a fence that the caller keeps
	// until the image is released, or nil.
	@(private = "file", require_results)
	parse_gl_ready :: proc(ready: Maybe(mln_gpu_sync)) -> (fence: mln_gl.Gl_Sync, err: Error) {
		s, waits := ready.?
		if !waits || s.kind == .QUEUE_ORDER {
			return nil, nil
		}
		if s.kind != .OPEN_GL_FENCE {
			return nil, unsupported_sync()
		}
		return mln_gl.Gl_Sync(uintptr(s.handle)), nil
	}

	// `frame` names a texture of the share group that the caller keeps until the image is
	// released. Returns memory from `allocator`, which any thread may free to.
	@(private = "file", require_results)
	build_gl_image :: proc(
		frame: mln_open_gl_image_frame,
		ready: Maybe(mln_gpu_sync),
		allocator := context.allocator,
	) -> (
		source: ^mln_gfx.Gpu_Image,
		size: mln_gfx.Size,
		err: Error,
	) {
		if frame.texture == 0 {
			return nil, {}, error_invalid_argument("mln_open_gl_image_frame.texture must not be 0")
		}
		size = {frame.width, frame.height}
		if mln_gfx.size_is_empty(size) {
			return nil, {}, error_invalid_argument("mln_open_gl_image_frame dimensions must be positive")
		}
		image := mln_gl.Gl_Image {
			texture     = frame.texture,
			size        = size,
			ready_fence = parse_gl_ready(ready) or_return,
		}
		return mln_gfx.gpu_image_create(image, mln_gl.gl_image_destroy, allocator), size, nil
	}
}

// Validates the frame and constructs a `mln_gfx.Gpu_Image` with its dimensions.
//
// Native handles inside `frame` follow the header's contract. A frame of a
// backend that this build lacks is unsupported. Returns memory from
// `allocator`, which any thread may free to; free the image with
// `mln_gfx.gpu_image_destroy`.
@(private, require_results)
build_gpu_image :: proc(
	frame: ^mln_gpu_image_frame,
	ready: Maybe(mln_gpu_sync),
	allocator := context.allocator,
) -> (
	source: ^mln_gfx.Gpu_Image,
	size: mln_gfx.Size,
	err: Error,
) {
	#partial switch frame.kind {
	case .TEXTURE:
		obj := texture_resolve(frame.data.texture.texture) or_return
		// Nil, once the image has it as its owner.
		defer support.arc_release(obj)
		switch &held in obj.image {
		case Gpu_Texture_Image_Metal:
			when BACKEND_METAL {
				// `obj` keeps the Metal texture (and any IOSurface) alive.
				texture_ptr := held.image.texture
				source, size = build_metal_texture(texture_ptr, ready, allocator) or_return
				owner := support.erased_make(obj, proc(obj: ^^Gpu_Texture_Object) {
						support.arc_release(obj^)
					}, allocator)
				obj = nil
				source = mln_gfx.gpu_image_with_owner(source, support.arc_erased_create(owner, allocator))
				return source, size, nil
			}
		case Gpu_Texture_Image_Vulkan:
			when BACKEND_VULKAN {
				// The frame keeps the image, whose storage it shares.
				waits_for := parse_vulkan_ready(ready) or_return
				size = held.size
				return mln_vulkan.allocated_image_as_frame(&held, .GENERAL, waits_for, allocator), size, nil
			}
		case Gpu_Texture_Image_D3d12:
			when BACKEND_D3D12 {
				return build_d3d12_texture(&held, ready, allocator)
			}
		case Gpu_Texture_Image_Gl:
			when BACKEND_GL {
				// The frame keeps the texture, whose storage it shares.
				ready_fence := parse_gl_ready(ready) or_return
				return mln_gl.allocated_texture_as_frame(&held, ready_fence, allocator), held.size, nil
			}
		}
		return {}, {}, error_make(.Unsupported, "GPU textures are not supported for the enabled backends")
	case .METAL:
		when BACKEND_METAL {
			// The caller's contract covers the Metal texture and event.
			return build_metal_texture(Metal_Texture_Pointer(frame.data.metal.texture), ready, allocator)
		} else {
			return {}, {}, error_from_error(mln_gfx.error_unsupported("Metal dynamic images"))
		}
	case .VULKAN:
		when BACKEND_VULKAN {
			return build_vulkan_image(&frame.data.vulkan, ready, allocator)
		} else {
			return {}, {}, error_from_error(mln_gfx.error_unsupported("Vulkan dynamic images"))
		}
	case .D3D12:
		when BACKEND_D3D12 {
			// The caller's contract covers the `ID3D12Resource` and the fence.
			return build_d3d12_image(frame.data.d3d12, ready, allocator)
		} else {
			return {}, {}, error_from_error(mln_gfx.error_unsupported("D3D12 dynamic images"))
		}
	case .OPEN_GL:
		when BACKEND_GL {
			// The caller's contract covers the texture and the fence.
			return build_gl_image(frame.data.open_gl, ready, allocator)
		} else {
			return {}, {}, error_from_error(mln_gfx.error_unsupported("OpenGL dynamic images"))
		}
	case .WEB_GL:
		return {}, {}, error_from_error(mln_gfx.error_unsupported("WebGL dynamic images"))
	case .WEB_GPU:
		return {}, {}, error_from_error(mln_gfx.error_unsupported("WebGPU dynamic images"))
	case .ANDROID_HARDWARE_BUFFER:
		return build_hardware_buffer_image(frame.data.android_hardware_buffer, ready, allocator)
	case .IO_SURFACE:
		when BACKEND_METAL {
			// The caller's contract covers the `IOSurfaceRef`.
			return build_io_surface(frame.data.io_surface.surface, ready, allocator)
		} else {
			return {}, {}, error_from_error(mln_gfx.error_unsupported("IOSurface dynamic images"))
		}
	}
	return {}, {}, error_invalid_argument("unknown mln_gpu_image_frame.kind")
}

// C export

// All views, regions, and native handles follow the contract of
// `mln_map_update_dynamic_images`.
@(private)
mln_map_update_dynamic_images :: proc(
	map_: mln_map,
	frame: ^mln_gpu_image_frame,
	regions: ^mln_dynamic_image_region,
	region_count: uint,
	completion: ^mln_completion,
) -> Error {
	// What the callback below takes over; each field is zero once it has it.
	Env :: struct {
		pending_release: Maybe(Pending_Release), // Owned.
		source:          ^mln_gfx.Gpu_Image, // Owned.
		placed:          [dynamic]Placed_Region, // Owned.
	}
	f := read_sized(frame) or_return
	ready := parse_sync(&f.ready_sync) or_return
	env: Env
	env.pending_release = pending_release_make(&f.on_release) or_return
	defer if pending, ok := &env.pending_release.?; ok {
		pending_release_destroy(pending)
	}
	source, size := build_gpu_image(&f, ready) or_return
	env.source = source
	defer support.arc_release(env.source)
	env.placed = parse_regions(regions, region_count, size) or_return
	defer placed_destroy(&env.placed)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(
		mln_runtime.map_update_dynamic_frames_with(
			&object.map_,
			reply,
			proc(env: ^Env) -> [dynamic]mln_runtime.Map_Update_Dynamic_Frames_Frame {
				source := env.source
				env.source = {}
				defer support.arc_release(source)
				if pending, ok := env.pending_release.?; ok {
					env.pending_release = nil
					source = mln_gfx.gpu_image_with_owner(source, pending_release_accept(pending))
				}
				// From the allocator of the targets' IDs, as the command expects.
				frames := make(
					[dynamic]mln_runtime.Map_Update_Dynamic_Frames_Frame,
					0,
					len(env.placed),
					env.placed.allocator,
				)
				for region in env.placed {
					append(
						&frames,
						mln_runtime.Map_Update_Dynamic_Frames_Frame {
							region.target,
							mln_engine.Image_Frame_Texture{source = support.arc_clone(source), region = region.region},
						},
					)
				}
				// The frames have the targets.
				delete(env.placed)
				env.placed = {}
				return frames
			},
			&env,
		),
	)
}
