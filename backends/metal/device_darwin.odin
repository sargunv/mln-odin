package mln_backends_metal

// The GPU and command queue that Metal renderers share.

import "base:runtime"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import "mln:support"
import MTL "vendor:darwin/Metal"

// A Metal device and the command queue that renderers on any thread
// submit to: the library's, or the host's. Clones (`device_clone`) share
// them; free each with `device_destroy`. Crosses threads.
Device :: struct {
	device:       ^MTL.Device, // Strong (+1).
	queue:        ^MTL.CommandQueue, // Strong (+1).
	// Whether the queue is the host's, which the host submits to too.
	host_queue:   bool,
	// The kinds that the device has exported an image of, probed once.
	export_kinds: ^Device_Export_Kinds, // Strong.
	// Why the device was lost, once a command buffer of it failed fatally.
	lost:         ^Device_Lost, // Strong.
}

// What clones of a device share of `Device.export_kinds`.
@(private = "file")
Device_Export_Kinds :: struct {
	using arc: support.Arc,
	once:      sync.Once,
	kinds:     mln_gfx.Export_Kinds, // written once, under `once`
}

// Why a device was lost, shared by its clones: set at most once, from a
// command buffer's completed handler on Metal's thread. Crosses threads.
@(private)
Device_Lost :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// Owned, from the Arc's allocator; nil until set.
	message:   Maybe(string), // guarded by mutex
}

@(private = "file")
device_lost_destroy :: proc(self: ^Device_Lost) {
	if message, ok := self.message.?; ok {
		delete(message, self.allocator)
	}
}

// Sets the message unless one is set, copying it. Returns whether it set it.
@(private)
device_lost_set :: proc(self: ^Device_Lost, message: string) -> bool {
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	if self.message != nil {
		return false
	}
	self.message = strings.clone(message, self.allocator)
	return true
}

// What the clones of a new device share.
@(private = "file")
device_cells :: proc(allocator: runtime.Allocator) -> (export_kinds: ^Device_Export_Kinds, lost: ^Device_Lost) {
	export_kinds = support.arc_create(Device_Export_Kinds{}, allocator)
	lost = support.arc_create(Device_Lost{}, device_lost_destroy, allocator)
	return
}

// The library's device: the GPU at `adapter_index` in
// `MTLCopyAllDevices` order on macOS, or the system's default GPU when
// nil, with a command queue of its own. It logs the GPU it is on.
//
// Fails with `Error_Kind.Not_Found` when there is no GPU at
// `adapter_index`, with `Error_Kind.Unsupported` when there is no Metal
// device, and with `Error_Kind.Failed` when the device makes no command
// queue.
//
// Returns memory from `allocator`; free with `device_destroy`.
device_make :: proc(
	adapter_index: Maybe(int),
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	index, given := adapter_index.?
	if !given {
		return device_with_power_preference(.Default, allocator)
	}
	devices := all_devices()
	defer devices->release()
	count := int(devices->count())
	if index < 0 || index >= count {
		return {}, mln_gfx.error_not_foundf("adapter_index %d is past the %d GPUs", index, count)
	}
	picked := (^MTL.Device)(devices->objectAtIndex(NS.UInteger(index)))->retain()
	return device_library(picked, allocator)
}

// The library's device. On macOS, it is on the first GPU in
// `MTLCopyAllDevices` order that is low-power (`isLowPower`) for
// `Power_Preference.Low_Power`, or that isn't for
// `Power_Preference.High_Performance`. Otherwise, and on other platforms, it
// is on the system's default GPU. Fails as `device_make` does.
//
// Returns memory from `allocator`; free with `device_destroy`.
device_with_power_preference :: proc(
	preference: mln_gfx.Power_Preference,
	allocator := context.allocator,
) -> (
	device: Device,
	err: mln_gfx.Error,
) {
	picked: ^MTL.Device
	when ODIN_PLATFORM_SUBTARGET == .Default {
		if preference != .Default {
			devices := MTL.CopyAllDevices()
			defer devices->release()
			low_power := preference == .Low_Power
			for i in 0 ..< devices->count() {
				candidate := (^MTL.Device)(devices->objectAtIndex(i))
				if candidate->isLowPower() == low_power {
					picked = candidate->retain()
					break
				}
			}
		}
	}
	if picked == nil {
		picked = MTL.CreateSystemDefaultDevice()
		if picked == nil {
			return {}, mln_gfx.error_unsupported("No Metal device")
		}
	}
	return device_library(picked, allocator)
}

// All devices on macOS, and the system's default device, if any, elsewhere.
// Strong (+1): the caller releases the array.
@(private = "file")
all_devices :: proc() -> ^NS.Array {
	when ODIN_PLATFORM_SUBTARGET == .Default {
		return MTL.CopyAllDevices()
	} else {
		device := MTL.CreateSystemDefaultDevice()
		if device == nil {
			return NS.Array.alloc()->init()
		}
		defer device->release()
		object := NS.id(device)
		return NS.Array.alloc()->initWithObjects(&object, 1)
	}
}

// The library's device on `device`, with a command queue of its own. Takes
// ownership of `device` (+1).
//
// Returns memory from `allocator`; free with `device_destroy`.
@(private = "file")
device_library :: proc(device: ^MTL.Device, allocator: runtime.Allocator) -> (made: Device, err: mln_gfx.Error) {
	support.autorelease_scope()
	queue_ := device->newCommandQueue()
	if queue_ == nil {
		device->release()
		return {}, mln_gfx.error_failed("Failed to create a Metal command queue")
	}
	support.log_event(
		.Info,
		LOG_TARGET_RENDER,
		"graphics device uses a Metal device",
		{"device", strings.clone(device->name()->odinString(), context.temp_allocator)},
	)
	export_kinds, lost := device_cells(allocator)
	return Device{device = device, queue = queue_, export_kinds = export_kinds, lost = lost}, nil
}

// The host's device and command queue, or a queue of the device's own
// when `queue_` is nil.
//
// Fails with `Error_Kind.Invalid_Argument` for a nil device, and with
// `Error_Kind.Failed` when the device makes no command queue.
//
// `device` is nil or an `id<MTLDevice>`, and `queue_` nil or an
// `id<MTLCommandQueue>` of it. The device retains both.
//
// Returns memory from `allocator`; free with `device_destroy`.
device_from_raw :: proc(
	device: rawptr,
	queue_: rawptr,
	allocator := context.allocator,
) -> (
	made: Device,
	err: mln_gfx.Error,
) {
	if device == nil {
		return {}, mln_gfx.error_invalid_argument("the Metal device must not be null")
	}
	retained := (^MTL.Device)(device)->retain()
	queue := (^MTL.CommandQueue)(queue_)
	if queue != nil {
		queue->retain()
	} else {
		queue = retained->newCommandQueue()
		if queue == nil {
			retained->release()
			return {}, mln_gfx.error_failed("Failed to create a Metal command queue")
		}
	}
	export_kinds, lost := device_cells(allocator)
	made = {
		device       = retained,
		queue        = queue,
		host_queue   = queue_ != nil,
		export_kinds = export_kinds,
		lost         = lost,
	}
	return made, nil
}

// Another reference to the same device and queue. Free it with
// `device_destroy`.
@(require_results)
device_clone :: proc(self: ^Device) -> Device {
	return Device {
		device = self.device->retain(),
		queue = self.queue->retain(),
		host_queue = self.host_queue,
		export_kinds = support.arc_clone(self.export_kinds),
		lost = support.arc_clone(self.lost),
	}
}

device_destroy :: proc(self: ^Device) {
	self.device->release()
	self.queue->release()
	support.arc_release(self.export_kinds)
	support.arc_release(self.lost)
	self^ = {}
}

// The kinds of exported ring that sessions on the device share their
// images in: those it exported an image of, once, when first asked.
@(private)
device_export_kinds :: proc(self: ^Device) -> mln_gfx.Export_Kinds {
	probe_once :: proc(data: rawptr) {
		self := (^Device)(data)
		self.export_kinds.kinds = probe(self)
	}
	sync.once_do_with_data(&self.export_kinds.once, probe_once, self)
	return self.export_kinds.kinds
}

// Why the device was lost, once Metal rejected a command buffer of it,
// as iOS does for one committed while the app is in the background, or
// the GPU faulted or went away: what it would have uploaded is gone, so
// nothing renders on the device again. Borrowed: valid while a clone of `self` lives.
@(require_results)
device_lost :: proc(self: ^Device) -> Maybe(string) {
	sync.mutex_lock(&self.lost.mutex)
	defer sync.mutex_unlock(&self.lost.mutex)
	return self.lost.message
}

// Where a command buffer's completed handler records that it lost the
// device. Strong: release it with `support.arc_release`.
@(private)
@(require_results)
device_loss :: proc(self: ^Device) -> ^Device_Lost {
	return support.arc_clone(self.lost)
}

// The name of the GPU. Returns memory from `allocator`.
@(require_results)
device_name :: proc(self: ^Device, allocator := context.allocator) -> string {
	support.autorelease_scope()
	return strings.clone(self.device->name()->odinString(), allocator)
}
