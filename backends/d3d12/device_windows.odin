package mln_backends_d3d12

// The D3D12 device and its direct queue, which backends on any thread share.

import "base:runtime"
import "core:fmt"
import "core:sync"
import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// What `MLN_D3D12_VALIDATION` asks for: D3D12's debug layer with GPU-based validation and
// DRED, whose messages go to the log, and with `abort` the end of the process at the first
// error.
@(private = "file")
Validation :: enum {
	Off,
	Log,
	Abort,
}

@(private = "file")
validation_requested :: proc() -> Validation {
	value, set := platform.environment_lookup("MLN_D3D12_VALIDATION", context.temp_allocator)
	switch {
	case !set, value == "0", value == "off":
		return .Off
	case value == "abort":
		return .Abort
	}
	return .Log
}

// What made a pipeline state of a device: the program and its defines, the vertex
// buffers' layouts, the fixed state and the formats.
@(private)
Pipeline_State_Key :: struct {
	shader:   mln_gfx.Shader_Key, // Owned.
	// Its shader id is zero, as backends on the device have ids of their own. Owned.
	pipeline: mln_gfx.Pipeline_Key,
}

// The key of the pipeline of `desc`, whose shader is of the variant `shader`. Returns
// memory from `allocator`; free it with `pipeline_state_key_destroy`.
@(private)
@(require_results)
pipeline_state_key_make :: proc(
	shader: ^mln_gfx.Shader_Key,
	desc: ^mln_gfx.Pipeline_Desc,
	allocator := context.allocator,
) -> Pipeline_State_Key {
	key := Pipeline_State_Key {
		shader   = mln_gfx.shader_key_clone(shader),
		pipeline = mln_gfx.pipeline_desc_to_key(desc^, allocator),
	}
	key.pipeline.shader = {}
	return key
}

@(private)
pipeline_state_key_destroy :: proc(self: ^Pipeline_State_Key) {
	mln_gfx.shader_key_destroy(&self.shader)
	mln_gfx.pipeline_key_destroy(&self.pipeline)
	self^ = {}
}

@(private = "file")
pipeline_state_key_hash :: proc(self: ^Pipeline_State_Key) -> u64 {
	h := support.hasher_make()
	mln_gfx.shader_key_hash(&self.shader, &h)
	mln_gfx.pipeline_key_hash(&self.pipeline, &h)
	return support.hasher_finish(&h)
}

@(private = "file")
Pipeline_State :: struct {
	key:   Pipeline_State_Key, // Owned.
	state: ^d3d12.IPipelineState, // Owned: one reference.
	next:  ^Pipeline_State, // Owned. The next one of the same hash.
}

// What the clones of a device share. Crosses threads.
@(private)
Device_Shared :: struct {
	using arc:         support.Arc,
	device:            ^d3d12.IDevice, // Owned: one reference.
	queue:             ^d3d12.ICommandQueue, // Owned: one reference.
	// The factory that found the adapter, which makes swap chains. Owned: one reference.
	factory:           ^dxgi.IFactory4,
	// The adapter's name and whether it rasterizes on the CPU, as WARP does.
	name:              string, // Owned.
	software:          bool,
	// The root signature of every pipeline on the device. Owned: one reference.
	root_signature:    ^d3d12.IRootSignature,
	// The pipeline states that the device's backends made, by the hash of their key, which
	// the next backend to need one takes: a renderer for each map makes the same.
	pipelines:         map[u64]^Pipeline_State, // Owned, each too. guarded by pipelines_mutex
	pipelines_mutex:   sync.Mutex,
	// The kinds of image that the device exports, probed on first use.
	export_kinds:      mln_gfx.Export_Kinds, // guarded by export_kinds_once
	export_kinds_once: sync.Once,
}

@(private = "file")
device_shared_destroy :: proc(self: ^Device_Shared) {
	for _, first in self.pipelines {
		for entry := first; entry != nil; {
			next := entry.next
			pipeline_state_key_destroy(&entry.key)
			com_release(&entry.state)
			free(entry, self.allocator)
			entry = next
		}
	}
	delete(self.pipelines)
	com_release(&self.root_signature)
	com_release(&self.queue)
	com_release(&self.device)
	com_release(&self.factory)
	delete(self.name, self.allocator)
}

// A D3D12 device on one adapter, and its direct queue. Clones (`device_clone`) share
// them; free each with `device_destroy`. Crosses threads.
Device :: struct {
	shared: ^Device_Shared, // Strong.
}

// An adapter's 8-byte LUID, as Vulkan's `deviceLUID` has it.
Adapter_Luid :: distinct [8]u8

// How a device picks its adapter.
@(private = "file")
Selector :: union #no_nil {
	// The first adapter that makes a device, in the order `adapters` gives for the
	// preference.
	mln_gfx.Power_Preference,
	// An index into the hardware adapters in DXGI's order, then WARP.
	int,
	Adapter_Luid,
}

// A device on the hardware adapter at `adapter_index` in DXGI's order, where WARP follows
// the hardware ones, or with nil on the first adapter that makes one.
//
// Fails with `Error_Kind.Unsupported` where there is no D3D12 device of feature level 11.0
// and shader model 6.0, or no DXC (`dxcompiler.dll`) to compile its shaders, with
// `Error_Kind.Not_Found` when there is no adapter at `adapter_index`, and with
// `Error_Kind.Failed` when a D3D12 call fails.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_make :: proc(
	adapter_index: Maybe(int),
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	if index, given := adapter_index.?; given {
		return device_create(index, allocator)
	}
	return device_create(mln_gfx.Power_Preference.Default, allocator)
}

// A device on the first adapter that makes one: for `.Low_Power` or `.High_Performance`, in
// the order that DXGI gives for that preference (`EnumAdapterByGpuPreference`), which
// follows the user's graphics settings; otherwise in DXGI's order. WARP comes last. Fails
// as `device_make` does.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_with_power_preference :: proc(
	preference: mln_gfx.Power_Preference,
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	return device_create(preference, allocator)
}

// A device on the adapter of `luid`. Fails as `device_make` does.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_with_luid :: proc(luid: Adapter_Luid, allocator := context.allocator) -> (device: Device, err: mln_gfx.Error) {
	return device_create(luid, allocator)
}

// Fails with `Unsupported` without DXC, which compiles every shader: a device without it
// draws nothing.
@(private = "file")
check_shader_compiler :: proc() -> mln_gfx.Error {
	compiler, err := shader_compiler_make(context.temp_allocator)
	if err != nil {
		return mln_gfx.error_unsupported(gpu_error_text(err))
	}
	shader_compiler_destroy(&compiler)
	return nil
}

// The error of `what`, whose call returned `code`; nil where it succeeded.
@(private)
@(require_results)
native_error :: proc(what: string, code: win32.HRESULT) -> mln_gfx.Error {
	if code >= 0 {
		return nil
	}
	return mln_gfx.error_failedf("%s: %s", what, hresult_text(code))
}

@(private = "file")
device_create :: proc(selector: Selector, allocator: runtime.Allocator) -> (device: Device, err: mln_gfx.Error) {
	check_shader_compiler() or_return
	validation := validation_requested()
	if validation != .Off && !enable_debug_layer() {
		support.log_event(.Error, LOG_TARGET_RENDER, "D3D12's debug layer isn't installed")
		validation = .Off
	}
	factory: ^dxgi.IFactory4
	defer com_release(&factory)
	flags := dxgi.CREATE_FACTORY{.DEBUG} if validation != .Off else {}
	native_error(
		"CreateDXGIFactory2",
		dxgi.CreateDXGIFactory2(flags, dxgi.IFactory4_UUID, (^rawptr)(&factory)),
	) or_return

	adapter: ^dxgi.IAdapter1
	defer com_release(&adapter)
	d3d: ^d3d12.IDevice
	defer com_release(&d3d)
	switch selected in selector {
	case Adapter_Luid:
		if factory->EnumAdapterByLuid(luid_from_bytes(selected), dxgi.IAdapter1_UUID, (^rawptr)(&adapter)) < 0 {
			return {}, mln_gfx.error_not_found("no DXGI adapter has the LUID")
		}
		d3d = create_device(adapter) or_return
	case int:
		found := adapters(factory, .Default)
		if selected < 0 || selected >= len(found) {
			adapters_release(found)
			return {}, mln_gfx.error_not_foundf("no D3D12 adapter at index %d", selected)
		}
		adapter = com_clone(found[selected])
		adapters_release(found)
		d3d = create_device(adapter) or_return
	case mln_gfx.Power_Preference:
		problem := mln_gfx.error_unsupported("there is no DXGI adapter")
		found := adapters(factory, selected)
		for candidate in found {
			made, failed := create_device(candidate)
			if failed == nil {
				adapter, d3d = com_clone(candidate), made
				problem = nil
				break
			}
			problem = failed
		}
		adapters_release(found)
		if problem != nil {
			return {}, problem
		}
	}
	if validation != .Off {
		log_messages(d3d, validation == .Abort)
	}
	queue: ^d3d12.ICommandQueue
	defer com_release(&queue)
	queue_desc := d3d12.COMMAND_QUEUE_DESC {
		Type = .DIRECT,
	}
	native_error(
		"CreateCommandQueue",
		d3d->CreateCommandQueue(&queue_desc, d3d12.ICommandQueue_UUID, (^rawptr)(&queue)),
	) or_return
	return device_finish(d3d, queue, factory, adapter, allocator)
}

// The host's `device` and direct `queue` on it, which the device keeps references to. The
// debug layer is the host's to turn on.
//
// Fails with `Error_Kind.Unsupported` for a device that runs no shader model 6.0, a queue
// that isn't a direct queue of the device, or without DXC (`dxcompiler.dll`), and with
// `Error_Kind.Failed` when a D3D12 or DXGI call fails.
//
// Returns memory from `allocator`; free it with `device_destroy`.
@(require_results)
device_wrap :: proc(
	d3d: ^d3d12.IDevice,
	queue_: ^d3d12.ICommandQueue,
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	check_shader_compiler() or_return
	check_shader_model(d3d) or_return
	owner: ^d3d12.IDevice
	_ = queue_->GetDevice(d3d12.IDevice_UUID, (^rawptr)(&owner))
	defer com_release(&owner)
	queue_desc: d3d12.COMMAND_QUEUE_DESC
	queue_->GetDesc(&queue_desc)
	if owner != d3d || queue_desc.Type != .DIRECT {
		return {}, mln_gfx.error_unsupported("a D3D12 device's queue is a direct queue of the device")
	}
	factory: ^dxgi.IFactory4
	defer com_release(&factory)
	native_error("CreateDXGIFactory2", dxgi.CreateDXGIFactory2({}, dxgi.IFactory4_UUID, (^rawptr)(&factory))) or_return
	adapter: ^dxgi.IAdapter1
	defer com_release(&adapter)
	native_error(
		"finding the device's DXGI adapter",
		factory->EnumAdapterByLuid(d3d_adapter_luid(d3d), dxgi.IAdapter1_UUID, (^rawptr)(&adapter)),
	) or_return
	return device_finish(d3d, queue_, factory, adapter, allocator)
}

// A device on `adapter`, with its root signature, which takes references of its own.
@(private = "file")
device_finish :: proc(
	d3d: ^d3d12.IDevice,
	queue_: ^d3d12.ICommandQueue,
	factory: ^dxgi.IFactory4,
	adapter: ^dxgi.IAdapter1,
	allocator: runtime.Allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	desc: dxgi.ADAPTER_DESC1
	native_error("IDXGIAdapter1::GetDesc1", adapter->GetDesc1(&desc)) or_return
	signature, signature_err := root_signature_create(d3d)
	if signature_err != nil {
		return {}, mln_gfx.error_failed(gpu_error_text(signature_err))
	}
	name, _ := win32.utf16_to_utf8(desc.Description[:], allocator)
	support.log_event(.Info, LOG_TARGET_RENDER, "graphics device uses a D3D12 adapter", {"adapter", name})
	return {
			shared = support.arc_create(
				Device_Shared {
					device = com_clone(d3d),
					queue = com_clone(queue_),
					factory = com_clone(factory),
					name = name,
					software = .SOFTWARE in desc.Flags,
					root_signature = signature,
					pipelines = make(map[u64]^Pipeline_State, allocator),
				},
				device_shared_destroy,
				allocator,
			),
		},
		nil
}

// Another reference to the same device. Free it with `device_destroy`.
@(require_results)
device_clone :: proc(self: ^Device) -> Device {
	return {shared = support.arc_clone(self.shared)}
}

device_destroy :: proc(self: ^Device) {
	support.arc_release(self.shared)
	self^ = {}
}

// The device. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_device :: proc(self: ^Device) -> ^d3d12.IDevice {
	return self.shared.device
}

// The direct queue that backends on the device submit to. Borrowed: valid while a clone of
// `self` lives.
@(require_results)
device_queue :: proc(self: ^Device) -> ^d3d12.ICommandQueue {
	return self.shared.queue
}

// The adapter's name. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_adapter_name :: proc(self: ^Device) -> string {
	return self.shared.name
}

// The adapter's LUID, as `device_with_luid` takes it.
@(require_results)
device_adapter_luid :: proc(self: ^Device) -> Adapter_Luid {
	return transmute(Adapter_Luid)d3d_adapter_luid(self.shared.device)
}

// The kinds of exported ring that sessions on the device share their textures in: DXGI
// shared handles, once the device has shared a texture.
@(require_results)
device_export_kinds :: proc(self: ^Device) -> mln_gfx.Export_Kinds {
	sync.once_do_with_data(&self.shared.export_kinds_once, proc(data: rawptr) {
			shared := (^Device_Shared)(data)
			shared.export_kinds = probe_export_kinds(shared.device)
		}, self.shared)
	return self.shared.export_kinds
}

// The factory that found the adapter. Borrowed: valid while a clone of `self` lives.
@(private)
@(require_results)
device_factory :: proc(self: ^Device) -> ^dxgi.IFactory4 {
	return self.shared.factory
}

// Whether the adapter rasterizes on the CPU, as WARP does.
@(require_results)
device_is_software :: proc(self: ^Device) -> bool {
	return self.shared.software
}

// A LUID has its low part first, and Windows is little-endian.
@(private = "file")
luid_from_bytes :: proc(luid: Adapter_Luid) -> dxgi.LUID {
	return transmute(dxgi.LUID)luid
}

// `ID3D12Device::GetAdapterLuid`, whose result a C++ method returns through a hidden
// pointer; the binding declares it as a plain result.
@(private = "file")
d3d_adapter_luid :: proc(device: ^d3d12.IDevice) -> (luid: dxgi.LUID) {
	get := (proc "system" (this: ^d3d12.IDevice, result: ^dxgi.LUID) -> ^dxgi.LUID)(rawptr(device.GetAdapterLuid))
	get(device, &luid)
	return luid
}

// The hardware adapters in the order DXGI gives for `preference`, then WARP. A factory
// without `EnumAdapterByGpuPreference`, from before Windows 10 1803, gives its plain order.
// The list is in temp memory; free the adapters with `adapters_release`.
@(private = "file")
adapters :: proc(factory: ^dxgi.IFactory4, preference: mln_gfx.Power_Preference) -> (found: [dynamic]^dxgi.IAdapter1) {
	found = make([dynamic]^dxgi.IAdapter1, context.temp_allocator)
	order: dxgi.GPU_PREFERENCE
	by_preference: ^dxgi.IFactory6
	defer com_release(&by_preference)
	switch preference {
	case .Default:
	case .Low_Power:
		order = .MINIMUM_POWER
		by_preference = com_query(factory, dxgi.IFactory6, dxgi.IFactory6_UUID)
	case .High_Performance:
		order = .HIGH_PERFORMANCE
		by_preference = com_query(factory, dxgi.IFactory6, dxgi.IFactory6_UUID)
	}
	for index := u32(0);; index += 1 {
		adapter: ^dxgi.IAdapter1
		code: win32.HRESULT
		if by_preference != nil {
			code = by_preference->EnumAdapterByGpuPreference(index, order, dxgi.IAdapter1_UUID, (^rawptr)(&adapter))
		} else {
			code = factory->EnumAdapters1(index, &adapter)
		}
		if code < 0 {
			break
		}
		desc: dxgi.ADAPTER_DESC1
		if adapter->GetDesc1(&desc) >= 0 && .SOFTWARE in desc.Flags {
			com_release(&adapter)
			continue
		}
		append(&found, adapter)
	}
	warp: ^dxgi.IAdapter1
	if factory->EnumWarpAdapter(dxgi.IAdapter1_UUID, (^rawptr)(&warp)) >= 0 {
		append(&found, warp)
	}
	return found
}

@(private = "file")
adapters_release :: proc(found: [dynamic]^dxgi.IAdapter1) {
	for adapter in found {
		adapter := adapter
		com_release(&adapter)
	}
}

// A device of feature level 11.0 on `adapter` that runs shader model 6.0. Release it with
// `com_release`.
@(private = "file")
create_device :: proc(adapter: ^dxgi.IAdapter1) -> (device: ^d3d12.IDevice, err: mln_gfx.Error) {
	if code := d3d12.CreateDevice(adapter, ._11_0, d3d12.IDevice_UUID, (^rawptr)(&device)); code < 0 {
		return nil, mln_gfx.error_unsupportedf("D3D12CreateDevice: %s", hresult_text(code))
	}
	if err = check_shader_model(device); err != nil {
		com_release(&device)
		return nil, err
	}
	return device, nil
}

// Fails with `Unsupported` for a device that runs no shader model 6.0.
@(private = "file")
check_shader_model :: proc(device: ^d3d12.IDevice) -> mln_gfx.Error {
	model := d3d12.FEATURE_DATA_SHADER_MODEL{._6_0}
	code := device->CheckFeatureSupport(.SHADER_MODEL, &model, size_of(model))
	if code < 0 || model.HighestShaderModel < ._6_0 {
		return mln_gfx.error_unsupported("the D3D12 device runs no shader model 6.0")
	}
	return nil
}

// Why the device was removed, with the address of the page fault that DRED recorded, if
// any; nil while it works. In temp memory.
@(require_results)
device_removed_reason :: proc(self: ^Device) -> Maybe(string) {
	code := self.shared.device->GetDeviceRemovedReason()
	if code >= 0 {
		return nil
	}
	fault := ""
	dred := com_query(self.shared.device, d3d12.IDeviceRemovedExtendedData, d3d12.IDeviceRemovedExtendedData_UUID)
	defer com_release(&dred)
	if dred != nil {
		output: d3d12.DRED_PAGE_FAULT_OUTPUT
		if dred->GetPageFaultAllocationOutput(&output) >= 0 && output.PageFaultVA != 0 {
			fault = fmt.tprintf(", a page fault at 0x%x", u64(output.PageFaultVA))
		}
	}
	return fmt.tprintf("the D3D12 device was removed: %s%s", hresult_text(code), fault)
}

// Turns on the debug layer, with GPU-based validation and DRED, for the devices made after
// it. Whether it is installed.
@(private = "file")
enable_debug_layer :: proc() -> bool {
	debug: ^d3d12.IDebug
	if d3d12.GetDebugInterface(d3d12.IDebug_UUID, (^rawptr)(&debug)) < 0 || debug == nil {
		return false
	}
	defer com_release(&debug)
	debug->EnableDebugLayer()
	if debug1 := com_query(debug, d3d12.IDebug1, d3d12.IDebug1_UUID); debug1 != nil {
		debug1->SetEnableGPUBasedValidation(true)
		com_release(&debug1)
	}
	dred: ^d3d12.IDeviceRemovedExtendedDataSettings
	code := d3d12.GetDebugInterface(d3d12.IDeviceRemovedExtendedDataSettings_UUID, (^rawptr)(&dred))
	if code >= 0 && dred != nil {
		dred->SetAutoBreadcrumbsEnablement(.FORCED_ON)
		dred->SetPageFaultEnablement(.FORCED_ON)
		com_release(&dred)
	}
	return true
}

// `ID3D12InfoQueue1`, of Windows 11, which calls back for each message.
@(private = "file")
Info_Queue1 :: struct #raw_union {
	#subtype info_queue:      d3d12.IInfoQueue,
	using info_queue1_vtable: ^Info_Queue1_VTable,
}
@(private = "file")
Info_Queue1_VTable :: struct {
	using info_queue_vtable:   d3d12.IInfoQueue_VTable,
	RegisterMessageCallback:   proc "system" (
		this: ^Info_Queue1,
		callback: Message_Callback,
		flags: u32,
		callback_context: rawptr,
		cookie: ^u32,
	) -> win32.HRESULT,
	UnregisterMessageCallback: proc "system" (this: ^Info_Queue1, cookie: u32) -> win32.HRESULT,
}
@(private = "file")
Message_Callback :: #type proc "system" (
	category: d3d12.MESSAGE_CATEGORY,
	severity: d3d12.MESSAGE_SEVERITY,
	id: d3d12.MESSAGE_ID,
	description: cstring,
	callback_context: rawptr,
)
@(private = "file")
info_queue1_uuid := win32.GUID{0x2852dd88, 0xb484, 0x4c0c, {0xb6, 0xb1, 0x67, 0x16, 0x85, 0x00, 0xe6, 0x00}}

// Logs a message of the debug layer; with a `callback_context` that isn't nil, ends the
// process at an error. Called on the thread whose call the message is about.
@(private = "file")
debug_message :: proc "system" (
	category: d3d12.MESSAGE_CATEGORY,
	severity: d3d12.MESSAGE_SEVERITY,
	id: d3d12.MESSAGE_ID,
	description: cstring,
	callback_context: rawptr,
) {
	context = support.thread_context(support.process_allocator())
	level: support.Level
	#partial switch severity {
	case .CORRUPTION, .ERROR:
		level = .Error
	case .WARNING:
		level = .Warn
	case:
		level = .Info
	}
	support.log_event(level, LOG_TARGET_RENDER, "D3D12 debug layer message", {"detail", string(description)})
	if level == .Error && callback_context != nil {
		platform.abort()
	}
}

// Sends the debug layer's messages to the log, and with `abort` ends the process at the
// first error. Without `ID3D12InfoQueue1`, they go to the debugger's output, and `abort`
// breaks there.
@(private = "file")
log_messages :: proc(device: ^d3d12.IDevice, abort: bool) {
	if queue := com_query(device, Info_Queue1, &info_queue1_uuid); queue != nil {
		defer com_release(&queue)
		cookie: u32
		// Its value says only that it isn't nil.
		callback_context := rawptr(device) if abort else nil
		if queue->RegisterMessageCallback(debug_message, 0, callback_context, &cookie) >= 0 {
			return
		}
	}
	if !abort {
		return
	}
	if queue := com_query(device, d3d12.IInfoQueue, d3d12.IInfoQueue_UUID); queue != nil {
		queue->SetBreakOnSeverity(.ERROR, true)
		queue->SetBreakOnSeverity(.CORRUPTION, true)
		com_release(&queue)
	}
}

// The state that the device has for `key`. Call it with `pipelines_mutex` held.
@(private = "file")
device_find_pipeline :: proc(shared: ^Device_Shared, key: ^Pipeline_State_Key, hash_: u64) -> ^d3d12.IPipelineState {
	for entry := shared.pipelines[hash_]; entry != nil; entry = entry.next {
		if mln_gfx.shader_key_equal(&entry.key.shader, &key.shader) &&
		   mln_gfx.pipeline_key_equal(&entry.key.pipeline, &key.pipeline) {
			return entry.state
		}
	}
	return nil
}

// Whether the device already has a pipeline state for `key`.
@(private)
@(require_results)
device_has_pipeline :: proc(self: ^Device, key: ^Pipeline_State_Key) -> bool {
	shared := self.shared
	sync.mutex_lock(&shared.pipelines_mutex)
	defer sync.mutex_unlock(&shared.pipelines_mutex)
	return device_find_pipeline(shared, key, pipeline_state_key_hash(key)) != nil
}

// The pipeline state of `key` that a backend on the device made, or a new one of `program`.
// Any thread may call it. Borrowed: valid while a clone of `self` lives.
@(private)
device_pipeline :: proc(
	self: ^Device,
	key: ^Pipeline_State_Key,
	program: ^Compiled_Program,
) -> (
	state: ^d3d12.IPipelineState,
	err: mln_gfx.Gpu_Error,
) {
	shared := self.shared
	hash := pipeline_state_key_hash(key)
	sync.mutex_lock(&shared.pipelines_mutex)
	state = device_find_pipeline(shared, key, hash)
	sync.mutex_unlock(&shared.pipelines_mutex)
	if state != nil {
		return state, nil
	}
	created := create_pipeline_state(self, program, &key.pipeline) or_return
	sync.mutex_lock(&shared.pipelines_mutex)
	defer sync.mutex_unlock(&shared.pipelines_mutex)
	// Another thread may have made it meanwhile.
	if state = device_find_pipeline(shared, key, hash); state != nil {
		com_release(&created)
		return state, nil
	}
	pipeline_desc := mln_gfx.pipeline_key_desc(&key.pipeline)
	shared.pipelines[hash] = new_clone(
		Pipeline_State {
			key = pipeline_state_key_make(&key.shader, &pipeline_desc, shared.allocator),
			state = created,
			next = shared.pipelines[hash],
		},
		shared.allocator,
	)
	return created, nil
}
