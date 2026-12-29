package mln_ffi_c

import "core:slice"
import "core:strings"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
@(require) import vk "vendor:vulkan" // feature: vulkan

// `gpu_device.h`: the GPU devices that render sessions render on.
//
// Every backend's options and descriptor are checked before a device of a
// backend that this build lacks is refused with `MLN_STATUS_UNSUPPORTED`.

// A device with a handle.
@(private = "file")
Shared_Target_Device :: struct {
	using arc:     support.Arc,
	target_device: mln_engine.Target_Device, // Owned.
}

// Takes ownership of `device`. Returns memory from `allocator` with one strong
// reference; let go of it with `support.arc_release`.
@(private = "file", require_results)
shared_target_device_create :: proc(
	device: mln_engine.Target_Device,
	allocator := context.allocator,
) -> ^Shared_Target_Device {
	return support.arc_create(Shared_Target_Device{target_device = device}, shared_target_device_destroy, allocator)
}

@(private = "file")
shared_target_device_destroy :: proc(self: ^Shared_Target_Device) {
	mln_engine.target_device_destroy(&self.target_device)
}

@(private = "file")
devices := Handle_Table(Shared_Target_Device) {
	kind = .Gpu_Device,
}

// A backend, its `mln_render_backend` and its flag.
@(private)
Backend_Entry :: struct {
	type:      mln_gfx.Type,
	c_backend: mln_render_backend,
	flags:     mln_render_backend_flags,
}

// The backends that this build draws with on this platform, each with its
// `mln_render_backend` and its flag.
when BACKEND_METAL && BACKEND_VULKAN {
	@(private, rodata)
	backends := [2]Backend_Entry{{.Metal, .METAL, {.METAL}}, {.Vulkan, .VULKAN, {.VULKAN}}}
} else when BACKEND_VULKAN && BACKEND_D3D12 {
	@(private, rodata)
	backends := [2]Backend_Entry{{.Vulkan, .VULKAN, {.VULKAN}}, {.D3_D12, .D3D12, {.D3D12}}}
} else when BACKEND_METAL {
	@(private, rodata)
	backends := [1]Backend_Entry{{.Metal, .METAL, {.METAL}}}
} else when BACKEND_VULKAN && BACKEND_GL {
	@(private, rodata)
	backends := [2]Backend_Entry{{.Vulkan, .VULKAN, {.VULKAN}}, {.Open_GL, .OPEN_GL, {.OPEN_GL}}}
} else when BACKEND_VULKAN {
	@(private, rodata)
	backends := [1]Backend_Entry{{.Vulkan, .VULKAN, {.VULKAN}}}
} else when BACKEND_D3D12 {
	@(private, rodata)
	backends := [1]Backend_Entry{{.D3_D12, .D3D12, {.D3D12}}}
} else when BACKEND_GL {
	@(private, rodata)
	backends := [1]Backend_Entry{{.Open_GL, .OPEN_GL, {.OPEN_GL}}}
} else {
	@(private, rodata)
	backends := [0]Backend_Entry{}
}

// A window or layer kind and its target kind flag.
@(private)
Surface_Kind_Entry :: struct {
	type:  mln_engine.Surface_Type,
	flags: mln_render_target_kind_flags,
}

// The window and layer kinds that this library takes, each with its
// target kind flag.
@(private, rodata)
surface_kinds := [7]Surface_Kind_Entry {
	{.Metal_Layer, {.METAL_LAYER}},
	{.D3d12_Composition, {.D3D12_COMPOSITION}},
	{.Win32, {.WIN32_WINDOW}},
	{.Xlib, {.XLIB_WINDOW}},
	{.Wayland, {.WAYLAND_SURFACE}},
	{.Android_Ndk, {.ANDROID_WINDOW}},
	{.Ohos_Ndk, {.OHOS_WINDOW}},
}

// `mln_library_capabilities.render_backends`.
@(private, require_results)
supported_backend_mask :: proc() -> mln_render_backend_flags {
	mask: mln_render_backend_flags
	for entry in backends {
		mask += entry.flags
	}
	return mask
}

// The device that `device` names, or nil for the null handle. The caller owns
// the device.
@(private, require_results)
gpu_device_resolve :: proc(device: mln_gpu_device) -> (value: Maybe(mln_engine.Target_Device), err: Error) {
	if device == NULL {
		return nil, nil
	}
	return get(device)
}

// The device that `device` names, rejecting the null handle. The caller owns
// the device.
@(private, require_results)
get :: proc(device: mln_gpu_device) -> (value: mln_engine.Target_Device, err: Error) {
	shared := handle_table_get(&devices, u64(device)) or_return
	defer support.arc_release(shared)
	return mln_engine.target_device_clone(&shared.target_device), nil
}

// A host's `mln_queue_lock`, which a Vulkan device holds around its queue
// calls. Once accepted, it releases its user data when the device goes.
//
// `arc` is zero when it is held by value. Crosses threads.
@(private)
Host_Queue_Lock :: struct {
	using arc: support.Arc,
	// Only a Vulkan device calls the host's queue lock; other builds still
	// check it. Neither is nil.
	lock:      mln_queue_lock_callback,
	unlock:    mln_queue_lock_callback,
	user_data: User_Data,
	release:   mln_user_data_release, // nil: none
	ownership: Ownership,
}

// Checks a caller's queue lock: both callbacks or neither, and no user data to
// release without them. Nil for no lock.
@(private, require_results)
host_queue_lock_make :: proc(lock: ^mln_queue_lock) -> (value: Maybe(Host_Queue_Lock), err: Error) {
	switch {
	case lock.lock != nil && lock.unlock != nil:
		return Host_Queue_Lock {
				lock = lock.lock,
				unlock = lock.unlock,
				user_data = User_Data(lock.user_data),
				release = lock.release_user_data,
			},
			nil
	case lock.lock != nil || lock.unlock != nil:
		return nil, error_invalid_argument("a queue lock needs both its lock and unlock callbacks")
	case lock.release_user_data != nil:
		return nil, error_invalid_argument("a disabled queue lock must not retain user data")
	}
	return nil, nil
}

when BACKEND_VULKAN {
	// The callbacks run inside the queue's mutex, which a session on the same
	// queue takes again to submit.
	@(private = "file")
	QUEUE_LOCK_REENTRY :: "the C API cannot be called from a queue lock callback"

	// A `Host_Queue_Lock` as the lock that a device takes.
	@(private = "file")
	Vulkan_Queue_Lock :: struct {
		using host: Host_Queue_Lock,
		queue_lock: mln_vulkan.Queue_Lock,
	}

	@(private = "file", rodata)
	vulkan_queue_lock_vtable := mln_vulkan.Queue_Lock_VTable {
		lock   = vulkan_queue_lock_lock,
		unlock = vulkan_queue_lock_unlock,
	}

	// Takes ownership of `host`. Returns memory from `allocator`, which any
	// thread may free to, with one strong reference; let go of it with
	// `support.arc_release`.
	@(private = "file", require_results)
	vulkan_queue_lock_create :: proc(host: Host_Queue_Lock, allocator := context.allocator) -> ^Vulkan_Queue_Lock {
		self := support.arc_create(Vulkan_Queue_Lock{host = host}, proc(self: ^Vulkan_Queue_Lock) {
				host_queue_lock_destroy(&self.host)
			}, allocator)
		self.queue_lock = {
			owner  = &self.arc,
			vtable = &vulkan_queue_lock_vtable,
		}
		return self
	}

	// Refuses once the process is exiting, when the host's runtime may be
	// gone: the queue call that wanted the lock then fails.
	@(private = "file")
	vulkan_queue_lock_lock :: proc(lock: ^mln_vulkan.Queue_Lock) -> bool {
		if exiting() {
			return false
		}
		self := container_of(lock, Vulkan_Queue_Lock, "queue_lock")
		forbid_reentry_enter(QUEUE_LOCK_REENTRY)
		self.lock(rawptr(self.user_data))
		return true
	}

	// Gives back a lock that `vulkan_queue_lock_lock` took, even once the
	// process is exiting, so that no host thread waits for it forever.
	@(private = "file")
	vulkan_queue_lock_unlock :: proc(lock: ^mln_vulkan.Queue_Lock) {
		self := container_of(lock, Vulkan_Queue_Lock, "queue_lock")
		forbid_reentry_enter(QUEUE_LOCK_REENTRY)
		self.unlock(rawptr(self.user_data))
	}
}

// Takes the user data: destroying the lock from here on releases it.
@(private)
host_queue_lock_accept :: proc(self: ^Host_Queue_Lock) {
	ownership_accept(&self.ownership)
}

// Releases accepted user data, unless the process is exiting. Leaves the zero
// value but for `arc`.
@(private)
host_queue_lock_destroy :: proc(self: ^Host_Queue_Lock) {
	if ownership_is_owned(&self.ownership) && self.release != nil && !exiting() {
		// The host's release, called once, after the last call.
		self.release(rawptr(self.user_data))
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// What a caller's `mln_gpu_device_options` ask for; `REQUEST_DEFAULT` for a
// null one.
//
// It owns nothing to free: its queue lock isn't accepted yet, so the user data
// is the caller's.
@(private)
Request :: struct {
	backend:        Maybe(mln_gfx.Type),
	options:        mln_engine.Device_Options,
	client_api:     Maybe(mln_open_gl_client_api),
	single_context: Maybe(bool),
	queue_lock:     Maybe(Host_Queue_Lock),
}

@(private)
REQUEST_DEFAULT :: Request {
	options = mln_engine.DEVICE_OPTIONS_DEFAULT,
}

// A caller's checked `mln_gpu_device_options`.
//
// `options` is null or points to a readable struct of the size it declares,
// whose buffer views are readable.
@(private, require_results)
request :: proc(options: ^mln_gpu_device_options) -> (value: Request, err: Error) {
	if options == nil {
		return REQUEST_DEFAULT, nil
	}
	options_ := read_sized(options) or_return
	fields := check_fields(options_.fields, KNOWN_GPU_DEVICE_OPTION_FIELDS, "mln_gpu_device_options.fields") or_return
	backend: Maybe(mln_gfx.Type)
	if .BACKEND in fields {
		#partial switch options_.backend {
		case .METAL:
			backend = .Metal
		case .VULKAN:
			backend = .Vulkan
		case .OPEN_GL:
			backend = .Open_GL
		case .WEB_GPU:
			backend = .Web_GPU
		case .D3D12:
			backend = .D3_D12
		case:
			return {}, error_invalid_argument("mln_gpu_device_options.backend is invalid")
		}
	}
	id :: proc(view: mln_buffer_view, name: string, $N: int) -> (value: [N]u8, err: Error) {
		view_bytes := bytes_(view, name) or_return
		if len(view_bytes) != N {
			return {}, error_invalid_argumentf("%s must be %d bytes", name, N)
		}
		copy(value[:], view_bytes)
		return value, nil
	}
	adapter: Maybe(mln_engine.Adapter)
	adapters := 0
	if .ADAPTER_INDEX in fields {
		adapter = mln_engine.Adapter(int(options_.adapter_index))
		adapters += 1
	}
	if .ADAPTER_UUID in fields {
		adapter = mln_engine.Adapter(id(options_.adapter_uuid, "mln_gpu_device_options.adapter_uuid", 16) or_return)
		adapters += 1
	}
	if .ADAPTER_LUID in fields {
		adapter = mln_engine.Adapter(id(options_.adapter_luid, "mln_gpu_device_options.adapter_luid", 8) or_return)
		adapters += 1
	}
	if adapters > 1 {
		return {}, error_invalid_argument("mln_gpu_device_options names the GPU more than once")
	}
	client_api: Maybe(mln_open_gl_client_api)
	gl_api := mln_engine.GL_API_DEFAULT
	if .OPEN_GL_CLIENT_API in fields {
		client_api = options_.open_gl_client_api
		#partial switch options_.open_gl_client_api {
		case .GLES:
			gl_api = .Gles
		case .GL:
			gl_api = .Gl
		case:
			return {}, error_invalid_argument("mln_gpu_device_options.open_gl_client_api must name an OpenGL API")
		}
	}
	single_context: Maybe(bool)
	if .OPEN_GL_SINGLE_CONTEXT in fields {
		single_context = options_.open_gl_single_context
	}
	power_preference: mln_gfx.Power_Preference
	if .POWER_PREFERENCE in fields {
		#partial switch options_.power_preference {
		case .LOW_POWER:
			power_preference = .Low_Power
		case .HIGH_PERFORMANCE:
			power_preference = .High_Performance
		case:
			return {}, error_invalid_argument("mln_gpu_device_options.power_preference is invalid")
		}
	}
	queue_lock := host_queue_lock_make(&options_.queue_lock) or_return
	return Request {
			backend = backend,
			options = mln_engine.Device_Options {
				adapter = adapter,
				gl_api = gl_api,
				gl_single_context = single_context.? or_else false,
				power_preference = power_preference,
			},
			client_api = client_api,
			single_context = single_context,
			queue_lock = queue_lock,
		},
		nil
}

// Fails with `MLN_STATUS_UNSUPPORTED` for OpenGL options that a device of
// `backend` can't take: only an OpenGL device reads them. The OpenGL device
// itself fails to create where it can't render with the client API.
@(private, require_results)
check_open_gl_options :: proc(request: ^Request, backend: mln_gfx.Type) -> Error {
	if (request.client_api != nil || request.single_context != nil) && backend != .Open_GL {
		return error_make(.Unsupported, "only an OpenGL device takes OpenGL options")
	}
	return nil
}

// The device that `request` asks for, and the queue lock it took, which
// takes its user data once the device has a handle. The caller owns both: the
// lock is a strong reference, or nil for none.
@(private = "file", require_results)
create :: proc(
	request: Request,
	allocator := context.allocator,
) -> (
	device: mln_engine.Target_Device,
	lock: ^Host_Queue_Lock,
	err: Error,
) {
	request := request
	made: mln_engine.Target_Device
	made_err: mln_style.Error
	if backend, ok := request.backend.?; ok {
		built := false
		for entry in backends {
			built ||= entry.type == backend
		}
		if !built {
			return {}, nil, error_makef(.Unsupported, "this build draws with no %s", mln_gfx.type_debug_names[backend])
		}
		check_open_gl_options(&request, backend) or_return
		if request.queue_lock != nil && backend != .Vulkan {
			return {}, nil, error_make(.Unsupported, "only a Vulkan device takes a queue lock")
		}
		made, made_err = mln_engine.target_device_with_backend(backend, request.options, allocator)
	} else {
		made, made_err = mln_engine.target_device_make(request.options, allocator)
	}
	error_from_error(made_err) or_return
	defer if err != nil {
		mln_engine.target_device_destroy(&made)
	}
	check_open_gl_options(&request, mln_engine.target_device_backend(&made)) or_return
	host_lock, locks := request.queue_lock.?
	if !locks {
		return made, nil, nil
	}
	when BACKEND_VULKAN {
		if vulkan, ok := &made.(mln_engine.Target_Device_Vulkan); ok {
			held := vulkan_queue_lock_create(host_lock)
			defer if err != nil {
				support.arc_release(held)
			}
			error_from_error(mln_vulkan.device_set_queue_lock(vulkan, &held.queue_lock)) or_return
			return made, &held.host, nil
		}
	} else {
		_ = host_lock
	}
	return {}, nil, error_make(.Unsupported, "only a Vulkan device takes a queue lock")
}

@(private)
mln_gpu_device_create :: proc(options: ^mln_gpu_device_options, out_device: ^mln_gpu_device) -> Error {
	request_ := request(options) or_return
	out_handle(out_device, "out_device") or_return
	device, lock := create(request_) or_return
	defer support.arc_release(lock)
	handle := handle_table_insert(&devices, shared_target_device_create(device)) or_return
	out_device^ = mln_gpu_device(handle)
	if lock != nil {
		host_queue_lock_accept(lock)
	}
	return nil
}

// A kind of sync, its `mln_gpu_sync_kind` and its flag.
@(private)
Sync_Kind_Entry :: struct {
	kind:   mln_gfx.Sync_Kind,
	c_kind: mln_gpu_sync_kind,
	flags:  mln_gpu_sync_kind_flags,
}

// The `mln_gpu_sync_kind` of each kind.
@(private, rodata)
gpu_sync_kinds := [7]Sync_Kind_Entry {
	{.Cpu_Complete, .CPU_COMPLETE, {.CPU_COMPLETE}},
	{.Open_Gl_Fence, .OPEN_GL_FENCE, {.OPEN_GL_FENCE}},
	{.Queue_Order, .QUEUE_ORDER, {.QUEUE_ORDER}},
	{.Vulkan_Timeline_Semaphore, .VULKAN_TIMELINE_SEMAPHORE, {.VULKAN_TIMELINE_SEMAPHORE}},
	{.Sync_Fd, .SYNC_FD, {.SYNC_FD}},
	{.Metal_Shared_Event, .METAL_SHARED_EVENT, {.METAL_SHARED_EVENT}},
	{.D3d12_Fence, .D3D12_FENCE, {.D3D12_FENCE}},
}

// The flags of `kinds`.
@(private, require_results)
sync_flags :: proc(kinds: mln_gfx.Sync_Kinds) -> mln_gpu_sync_kind_flags {
	flags: mln_gpu_sync_kind_flags
	for entry in gpu_sync_kinds {
		if entry.kind in kinds {
			flags += entry.flags
		}
	}
	return flags
}

// The kinds that `flags` names.
@(private, require_results)
sync_kinds :: proc(flags: mln_gpu_sync_kind_flags) -> mln_gfx.Sync_Kinds {
	kinds := mln_gfx.SYNC_KINDS_NONE
	for entry in gpu_sync_kinds {
		if flags & entry.flags != {} {
			kinds += {entry.kind}
		}
	}
	return kinds
}

// The `mln_gpu_sync_kind` of `kind`.
@(private, require_results)
sync_kind_value :: proc(kind: mln_gfx.Sync_Kind) -> mln_gpu_sync_kind {
	for entry in gpu_sync_kinds {
		if entry.kind == kind {
			return entry.c_kind
		}
	}
	return {}
}

// The kind that a `mln_gpu_sync_kind` names.
@(private, require_results)
sync_kind_of :: proc(value: mln_gpu_sync_kind) -> (kind: mln_gfx.Sync_Kind, ok: bool) {
	for entry in gpu_sync_kinds {
		if entry.c_kind == value {
			return entry.kind, true
		}
	}
	return {}, false
}

// The capabilities of `device`.
@(private = "file", require_results)
capabilities :: proc(device: ^mln_engine.Target_Device) -> mln_gpu_device_capabilities {
	backend := mln_engine.target_device_backend(device)
	target_kinds := mln_render_target_kind_flags{.OFFSCREEN}
	for entry in surface_kinds {
		if mln_engine.target_device_presents_to(device, entry.type) {
			target_kinds += entry.flags
		}
	}
	sync := mln_gfx.SYNC_KINDS_NONE
	when BACKEND_METAL {
		if metal, ok := &device.(mln_engine.Target_Device_Metal); ok {
			target_kinds += {.METAL_BORROWED_TEXTURES}
			plan := mln_mtl.borrowed_textures_sync_kinds(metal)
			sync = plan.producer | plan.consumer
		}
	}
	when BACKEND_VULKAN {
		if vulkan, ok := &device.(mln_engine.Target_Device_Vulkan); ok {
			if mln_vulkan.device_presents(vulkan) {
				target_kinds += {.VULKAN_SURFACE}
			}
			target_kinds += {.VULKAN_BORROWED_TEXTURES}
			plan := mln_vulkan.device_sync_kinds(vulkan)
			sync = plan.producer | plan.consumer
		}
	}
	when BACKEND_GL {
		if gl, ok := &device.(mln_engine.Target_Device_Gl); ok && mln_gl.device_is_host(gl) {
			target_kinds += {.OPEN_GL_SURFACE, .OPEN_GL_BORROWED_TEXTURES}
			plan := mln_gl.BORROWED_TEXTURES_SYNC_KINDS
			sync = plan.producer | plan.consumer
		}
	}
	when BACKEND_D3D12 {
		if _, ok := device.(mln_engine.Target_Device_D3d12); ok {
			target_kinds += {.D3D12_BORROWED_TEXTURES}
			plan := mln_d3d12.borrowed_textures_sync_kinds()
			sync = plan.producer | plan.consumer
		}
	}
	exports := mln_engine.target_device_export_kinds(device)
	if exports != {} {
		target_kinds += {.EXPORTED_RING}
		plan := mln_engine.target_device_export_sync_kinds(device)
		sync |= plan.producer | plan.consumer
	}
	// 0 for a backend that the build lacks.
	backend_value: mln_render_backend
	for entry in backends {
		if entry.type == backend {
			backend_value = entry.c_backend
			break
		}
	}
	return mln_gpu_device_capabilities {
		size = size_of(mln_gpu_device_capabilities),
		backend = backend_value,
		target_kinds = target_kinds,
		export_kinds = export_flags(exports),
		sync_kinds = sync_flags(sync),
		depth_stencil_formats = depth_stencil_flags(mln_engine.target_device_depth_stencil_formats(device)),
		depth_export_kinds = export_flags(mln_engine.target_device_depth_export_kinds(device)),
	}
}

// The `mln_depth_stencil_format_flags` of `formats`.
@(private = "file", require_results)
depth_stencil_flags :: proc(formats: mln_gfx.Depth_Stencil_Formats) -> mln_depth_stencil_format_flags {
	flags: mln_depth_stencil_format_flags
	for format in formats {
		switch format {
		case .Depth24_Stencil8:
			flags += {.DEPTH24_STENCIL8}
		case .Depth32_Float_Stencil8:
			flags += {.DEPTH32_FLOAT_STENCIL8}
		}
	}
	return flags
}

@(private)
mln_gpu_device_get_capabilities :: proc(
	device: mln_gpu_device,
	out_capabilities: ^mln_gpu_device_capabilities,
) -> Error {
	require_non_null(out_capabilities, "out_capabilities") or_return
	shared := handle_table_get(&devices, u64(device)) or_return
	defer support.arc_release(shared)
	value := capabilities(&shared.target_device)
	return write_sized(out_capabilities, &value)
}

@(private)
mln_gpu_device_wrap :: proc(descriptor: ^mln_gpu_device_descriptor, out_device: ^mln_gpu_device) -> Error {
	descriptor := read_sized(descriptor) or_return
	// Each arm reads the member that `kind` names.
	#partial switch descriptor.kind {
	case .VULKAN:
		return wrap_vulkan(descriptor.data.vulkan, out_device)
	case .METAL:
		return wrap_metal(descriptor.data.metal, out_device)
	case .D3D12:
		return wrap_d3d12(descriptor.data.d3d12, out_device)
	case .WGL:
		return wrap_wgl(descriptor.data.wgl, out_device)
	case .EGL:
		return wrap_egl(descriptor.data.egl, out_device)
	case .WEB_GL:
		return wrap_web_gl(descriptor.data.web_gl, out_device)
	case .WEB_GPU:
		return wrap_web_gpu(descriptor.data.web_gpu, out_device)
	}
	return error_invalid_argument("mln_gpu_device_descriptor.kind is invalid")
}

// A pointer of a descriptor and its member's name.
@(private = "file")
Required_Handle :: struct {
	pointer: rawptr,
	field:   string,
}

// Fails for the first of `handles` that is null. `name` names the descriptor
// that holds them in diagnostics.
@(private = "file", require_results)
require_handles :: proc(name: string, handles: []Required_Handle) -> Error {
	for handle in handles {
		if handle.pointer == nil {
			return error_invalid_argumentf("%s.%s must not be null", name, handle.field)
		}
	}
	return nil
}

// Wraps a host Vulkan device and graphics queue.
//
// `descriptor` and `out_device` follow the header's contract.
@(private = "file", require_results)
wrap_vulkan :: proc(descriptor: mln_vulkan_device_descriptor, out_device: ^mln_gpu_device) -> Error {
	context_ := descriptor.context_
	require_handles(
		"mln_vulkan_device_descriptor.context",
		{
			{context_.instance, "instance"},
			{context_.physical_device, "physical_device"},
			{context_.device, "device"},
			{context_.graphics_queue, "graphics_queue"},
		},
	) or_return
	enabled_extensions := vulkan_extensions(
		descriptor.enabled_extensions,
		descriptor.enabled_extension_count,
	) or_return
	defer {
		for extension in enabled_extensions {
			delete(extension, context.allocator)
		}
		delete(enabled_extensions, context.allocator)
	}
	queue_lock := descriptor.queue_lock
	host_lock := host_queue_lock_make(&queue_lock) or_return
	out_handle(out_device, "out_device") or_return
	when BACKEND_VULKAN {
		enabled_features := vulkan_features(descriptor.enabled_features) or_return
		held: ^Vulkan_Queue_Lock
		if lock, locks := host_lock.?; locks {
			held = vulkan_queue_lock_create(lock)
		}
		defer support.arc_release(held)
		extensions := make([]string, len(enabled_extensions), context.temp_allocator)
		for extension, index in enabled_extensions {
			extensions[index] = string(extension)
		}
		// The host's live objects, which outlive the device and its sessions
		// (the header's contract).
		device, device_err := mln_vulkan.device_from_raw(
			{
				get_instance_proc_addr = vk.ProcGetInstanceProcAddr(context_.get_instance_proc_addr),
				get_device_proc_addr = vk.ProcGetDeviceProcAddr(context_.get_device_proc_addr),
				instance = vk.Instance(context_.instance),
				physical_device = vk.PhysicalDevice(context_.physical_device),
				device = vk.Device(context_.device),
				queue_family_index = context_.graphics_queue_family_index,
				queue = vk.Queue(context_.graphics_queue),
				queue_lock = &held.queue_lock if held != nil else nil,
				enabled_extensions = extensions,
				enabled_features = enabled_features,
			},
		)
		error_from_error(device_err) or_return
		handle := handle_table_insert(
			&devices,
			shared_target_device_create(mln_engine.Target_Device_Vulkan(device)),
		) or_return
		out_device^ = mln_gpu_device(handle)
		// The user data is the caller's until the call succeeds.
		if held != nil {
			host_queue_lock_accept(&held.host)
		}
		return nil
	} else {
		_ = host_lock
		return error_make(.Unsupported, "this build draws with no Vulkan")
	}
}

when BACKEND_VULKAN {
	// The device features that a host reports: those of `features`, a
	// `VkPhysicalDeviceFeatures2` chain, or none when it's null.
	//
	// `features` is null or points to a readable `VkPhysicalDeviceFeatures2`,
	// whose `pNext` chain ends, and whose structures are each readable as the
	// type that their `sType` names.
	@(private, require_results)
	vulkan_features :: proc(features: rawptr) -> (enabled: mln_vulkan.Enabled_Features, err: Error) {
		if features == nil {
			return {}, nil
		}
		// Every structure begins with its `sType`.
		if (^vk.BaseInStructure)(features).sType != .PHYSICAL_DEVICE_FEATURES_2 {
			return {}, error_invalid_argument("mln_vulkan_device_descriptor.enabled_features must be a VkPhysicalDeviceFeatures2")
		}
		head := (^vk.PhysicalDeviceFeatures2)(features)
		enabled.features = head.features
		for next := (^vk.BaseInStructure)(head.pNext); next != nil; next = next.pNext {
			#partial switch next.sType {
			case .PHYSICAL_DEVICE_VULKAN_1_2_FEATURES:
				enabled.timeline_semaphore |= bool((^vk.PhysicalDeviceVulkan12Features)(next).timelineSemaphore)
			case .PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES:
				enabled.timeline_semaphore |= bool(
					(^vk.PhysicalDeviceTimelineSemaphoreFeatures)(next).timelineSemaphore,
				)
			}
		}
		return enabled, nil
	}
}

// The names of the device extensions that a host lists: `count` views at
// `extensions`, each the text of a name.
//
// `extensions` is null or points to `count` readable views, whose data is
// readable.
//
// Returns memory from `allocator`: the caller frees each name, then the list.
@(private = "file", require_results)
vulkan_extensions :: proc(
	extensions: ^mln_buffer_view,
	count: uint,
	allocator := context.allocator,
) -> (
	names: []cstring,
	err: Error,
) {
	name :: "mln_vulkan_device_descriptor.enabled_extensions"
	if count == 0 {
		return nil, nil
	}
	if extensions == nil {
		return nil, error_invalid_argument(name + " must not be null")
	}
	copies := make([dynamic]cstring, allocator)
	defer if err != nil {
		for extension in copies {
			delete(extension, allocator)
		}
		delete(copies)
	}
	for view in slice.from_ptr(extensions, int(count)) {
		text := buffer_text(view, name) or_return
		if strings.index_byte(text, 0) >= 0 {
			return nil, error_invalid_argument(name + " must not hold a NUL character")
		}
		append(&copies, strings.clone_to_cstring(text, allocator))
	}
	return copies[:], nil
}

// Wraps a host Metal device and optional command queue.
//
// `descriptor` and `out_device` follow the header's contract.
@(private = "file", require_results)
wrap_metal :: proc(descriptor: mln_metal_device_descriptor, out_device: ^mln_gpu_device) -> Error {
	if descriptor.device == nil {
		return error_invalid_argument("mln_metal_device_descriptor.device must not be null")
	}
	out_handle(out_device, "out_device") or_return
	when BACKEND_METAL {
		// The host's device and queue, which the device retains.
		device, device_err := mln_mtl.device_from_raw(descriptor.device, descriptor.command_queue)
		error_from_error(device_err) or_return
		handle := handle_table_insert(
			&devices,
			shared_target_device_create(mln_engine.Target_Device_Metal(device)),
		) or_return
		out_device^ = mln_gpu_device(handle)
		return nil
	} else {
		return error_make(.Unsupported, "Metal devices are not supported by this build")
	}
}

// Wraps a host D3D12 device and direct command queue.
//
// `descriptor` and `out_device` follow the header's contract.
@(private = "file", require_results)
wrap_d3d12 :: proc(descriptor: mln_d3d12_device_descriptor, out_device: ^mln_gpu_device) -> Error {
	require_handles(
		"mln_d3d12_device_descriptor",
		{{descriptor.device, "device"}, {descriptor.command_queue, "command_queue"}},
	) or_return
	out_handle(out_device, "out_device") or_return
	when BACKEND_D3D12 {
		// The host's device and queue, which the device keeps references to.
		device := d3d12_device_wrap(descriptor.device, descriptor.command_queue) or_return
		handle := handle_table_insert(
			&devices,
			shared_target_device_create(mln_engine.Target_Device_D3d12(device)),
		) or_return
		out_device^ = mln_gpu_device(handle)
		return nil
	} else {
		return error_make(.Unsupported, "D3D12 devices are not supported by this build")
	}
}

// Wraps a host EGL context's share group.
//
// `egl` and `out_device` follow the header's contract.
@(private = "file", require_results)
wrap_egl :: proc(egl: mln_egl_context_descriptor, out_device: ^mln_gpu_device) -> Error {
	require_handles(
		"mln_egl_context_descriptor",
		{{egl.display, "display"}, {egl.config, "config"}, {egl.share_context, "share_context"}},
	) or_return
	out_handle(out_device, "out_device") or_return
	when BACKEND_GL {
		// The host's display, config, context and `eglGetProcAddress`, which outlive the
		// device.
		device, device_err := mln_gl.device_from_raw(
			mln_gl.Egl_Display(egl.display),
			mln_gl.Egl_Config(egl.config),
			mln_gl.Egl_Handle(egl.share_context),
			egl.get_proc_address,
		)
		error_from_error(device_err) or_return
		handle := handle_table_insert(
			&devices,
			shared_target_device_create(mln_engine.Target_Device_Gl(device)),
		) or_return
		out_device^ = mln_gpu_device(handle)
		return nil
	} else {
		return error_make(.Unsupported, "EGL contexts are not supported by this build")
	}
}

// Wraps a host WGL context's share group.
//
// `wgl` and `out_device` follow the header's contract.
@(private = "file", require_results)
wrap_wgl :: proc(wgl: mln_wgl_context_descriptor, out_device: ^mln_gpu_device) -> Error {
	require_handles(
		"mln_wgl_context_descriptor",
		{{wgl.device_context, "device_context"}, {wgl.share_context, "share_context"}},
	) or_return
	out_handle(out_device, "out_device") or_return
	return error_make(.Unsupported, "WGL contexts are not supported by this build")
}

// Wraps a host WebGL2 context.
//
// `out_device` is null or valid for the header's use of it.
@(private = "file", require_results)
wrap_web_gl :: proc(web_gl: mln_web_gl_context_descriptor, out_device: ^mln_gpu_device) -> Error {
	if web_gl.context_ == 0 {
		return error_invalid_argument("mln_web_gl_context_descriptor.context must not be 0")
	}
	out_handle(out_device, "out_device") or_return
	return error_make(.Unsupported, "WebGL contexts are not supported by this build")
}

// Wraps a host browser WebGPU `GPUDevice`.
//
// `out_device` is null or valid for the header's use of it.
@(private = "file", require_results)
wrap_web_gpu :: proc(web_gpu: mln_web_gpu_device_descriptor, out_device: ^mln_gpu_device) -> Error {
	if web_gpu.device == 0 {
		return error_invalid_argument("mln_web_gpu_device_descriptor.device must not be 0")
	}
	out_handle(out_device, "out_device") or_return
	return error_make(.Unsupported, "browser WebGPU devices are not supported by this build")
}

@(private)
mln_gpu_device_get_native_context :: proc(
	device: mln_gpu_device,
	out_context: ^mln_gpu_device_native_context,
) -> Error {
	require_non_null(out_context, "out_context") or_return
	check_out_size(out_context) or_return
	shared := handle_table_get(&devices, u64(device)) or_return
	defer support.arc_release(shared)
	kind, data := native_context(&shared.target_device) or_return
	value := mln_gpu_device_native_context {
		size = size_of(mln_gpu_device_native_context),
		kind = kind,
		data = data,
	}
	return write_sized(out_context, &value)
}

// The kind and native objects of `device`, a Vulkan or D3D12 device's.
@(private = "file", require_results)
native_context :: proc(
	device: ^mln_engine.Target_Device,
) -> (
	kind: mln_gpu_device_kind,
	data: mln_gpu_device_native_context_data,
	err: Error,
) {
	when BACKEND_VULKAN {
		if vulkan, ok := &device.(mln_engine.Target_Device_Vulkan); ok {
			raw := mln_vulkan.device_raw(vulkan)
			data.vulkan = {
				instance                    = rawptr(raw.instance),
				physical_device             = rawptr(raw.physical_device),
				device                      = rawptr(raw.device),
				graphics_queue              = rawptr(raw.queue),
				graphics_queue_family_index = raw.queue_family_index,
				get_instance_proc_addr      = rawptr(raw.get_instance_proc_addr),
				get_device_proc_addr        = rawptr(raw.get_device_proc_addr),
			}
			return .VULKAN, data, nil
		}
	}
	when BACKEND_D3D12 {
		if d3d12, ok := &device.(mln_engine.Target_Device_D3d12); ok {
			data.d3d12 = {
				device        = mln_d3d12.device_device(d3d12),
				command_queue = mln_d3d12.device_queue(d3d12),
			}
			return .D3D12, data, nil
		}
	}
	return {}, {}, error_make(.Unsupported, "the device renders with neither Vulkan nor D3D12")
}

// Disposes of `device`, as `mln_handle_dispose()` does. Sessions on the
// device hold it until they end.
@(private, require_results)
gpu_device_dispose :: proc(device: mln_gpu_device) -> Error {
	shared := handle_table_retire(&devices, u64(device)) or_return
	support.arc_release(shared)
	return nil
}
