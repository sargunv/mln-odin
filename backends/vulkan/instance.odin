package mln_backends_vulkan

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/platform"
import vk "vendor:vulkan"

// The library's Vulkan instance.

@(private = "file")
VALIDATION_LAYER :: "VK_LAYER_KHRONOS_validation"

// `VK_OHOS_surface`, OpenHarmony's surface extension.
OHOS_SURFACE_EXTENSION_NAME :: "VK_OHOS_surface"

// The instance extensions of the platforms' surfaces, which the library's
// instance enables where the loader has them, and a function of each.
@(private, rodata)
SURFACE_EXTENSIONS := [?]struct {
	name:     string,
	function: cstring,
} {
	{vk.KHR_WAYLAND_SURFACE_EXTENSION_NAME, "vkCreateWaylandSurfaceKHR"},
	{vk.KHR_XLIB_SURFACE_EXTENSION_NAME, "vkCreateXlibSurfaceKHR"},
	{vk.KHR_XCB_SURFACE_EXTENSION_NAME, "vkCreateXcbSurfaceKHR"},
	{vk.KHR_WIN32_SURFACE_EXTENSION_NAME, "vkCreateWin32SurfaceKHR"},
	{vk.KHR_ANDROID_SURFACE_EXTENSION_NAME, "vkCreateAndroidSurfaceKHR"},
	{vk.EXT_METAL_SURFACE_EXTENSION_NAME, "vkCreateMetalSurfaceEXT"},
	{OHOS_SURFACE_EXTENSION_NAME, "vkCreateSurfaceOHOS"},
	{vk.EXT_HEADLESS_SURFACE_EXTENSION_NAME, "vkCreateHeadlessSurfaceEXT"},
}

// The library's instance, with the extensions its devices use and, when the
// validation layer is on, its messenger.
//
// The library's devices share one instance, made with the first of them and
// kept for the life of the process: the Vulkan loader crashes when one thread
// names an object (`vkSetDebugUtilsObjectNameEXT`, which renderers call with the
// validation layer on) while another destroys an instance, which renderers on
// many threads would do whenever a device's last renderer let go.
@(private)
Library_Instance :: struct {
	entry:                   Vulkan_Entry,
	instance:                Vulkan_Instance,
	extensions:              []string, // Owned. Each is Borrowed: static.
	api_version:             u32,
	// The validation layer's, when it is on.
	validation_spec_version: Maybe(u32),
	// Whether a messenger logs the layer's messages, for as long as the instance
	// lives.
	reports_validation:      bool,
}

@(private = "file")
library: struct {
	mutex:    sync.Mutex,
	instance: ^Library_Instance, // guarded by mutex; set at most once
}

// The library's instance: the one made before, or a new one. A failure isn't
// kept, so the next device tries again.
//
// Fails as `device_make` does. The instance is Borrowed: valid for the life of
// the process.
@(private)
@(require_results)
library_instance :: proc() -> (instance: ^Library_Instance, err: mln_gfx.Error) {
	sync.mutex_guard(&library.mutex)
	if library.instance == nil {
		made := library_instance_make() or_return
		library.instance = new_clone(made, support.process_allocator())
	}
	return library.instance, nil
}

// The instance, with the platforms' surface extensions that the loader has, and
// the validation layer and its messenger as `MLN_VULKAN_VALIDATION` asks.
@(private = "file")
library_instance_make :: proc() -> (instance: Library_Instance, err: mln_gfx.Error) {
	entry, loader_err := entry_load_first(loader_candidates())
	if loader_err == nil {
		instance, err = library_instance_with_entry(entry)
	} else {
		err = loader_err
	}
	if err == nil || err.kind != .Unsupported || len(moltenvk_candidates()) == 0 {
		return
	}
	// Homebrew installs the loader and MoltenVK without the manifest that the
	// loader finds MoltenVK by. When nobody chose the loader's drivers, MoltenVK
	// serves without it.
	if loader_err == nil {
		VARIABLES := [?]string {
			"VK_DRIVER_FILES",
			"VK_ICD_FILENAMES",
			"VK_LOADER_DRIVERS_DISABLE",
			"VK_LOADER_DRIVERS_SELECT",
		}
		for variable in VARIABLES {
			if _, set := platform.environment_lookup(variable, context.temp_allocator); set {
				return
			}
		}
	}
	moltenvk, moltenvk_err := entry_load_first(moltenvk_candidates())
	if moltenvk_err == nil {
		fallback: Library_Instance
		fallback, moltenvk_err = library_instance_with_entry(moltenvk)
		if moltenvk_err == nil {
			return fallback, nil
		}
	}
	// Without a loader, what MoltenVK says; with one, what the loader said.
	return {}, moltenvk_err if loader_err != nil else err
}

// What `MLN_VULKAN_VALIDATION` asks for.
@(private = "file")
Validation :: enum {
	Off,
	Log,
	Abort,
}

// The mode that was asked for, and whether a missing layer is an error.
@(private = "file")
validation_requested :: proc() -> (mode: Validation, required: bool) {
	value, set := platform.environment_lookup("MLN_VULKAN_VALIDATION", context.temp_allocator)
	switch {
	case !set:
		return .Off if ODIN_DISABLE_ASSERT else .Log, false
	case value == "0" || value == "off":
		return .Off, false
	case value == "abort":
		return .Abort, true
	case:
		return .Log, true
	}
}

@(private = "file")
library_instance_with_entry :: proc(entry: Vulkan_Entry) -> (made: Library_Instance, err: mln_gfx.Error) {
	available_layers, layers_result := enumerate_instance_layers(entry)
	if layers_result != .SUCCESS {
		return {}, loader_error("Vulkan layers", layers_result)
	}
	available, extensions_result := enumerate_instance_extensions(entry)
	if extensions_result != .SUCCESS {
		return {}, loader_error("Vulkan instance extensions", extensions_result)
	}
	loader_version: u32 = vk.API_VERSION_1_0
	if entry.EnumerateInstanceVersion != nil {
		if entry.EnumerateInstanceVersion(&loader_version) != .SUCCESS {
			loader_version = vk.API_VERSION_1_0
		}
	}
	// The IDs and the external semaphore queries need Vulkan 1.1.
	if loader_version < vk.API_VERSION_1_1 {
		return {}, mln_gfx.error_unsupported("The Vulkan loader is older than 1.1")
	}

	validation, validation_required := validation_requested()
	validation_spec_version: Maybe(u32)
	for &layer in available_layers {
		if fixed_string(&layer.layerName) == VALIDATION_LAYER {
			validation_spec_version = layer.specVersion
		}
	}
	if validation != .Off {
		if validation_spec_version == nil || !has_extension(available, vk.EXT_DEBUG_UTILS_EXTENSION_NAME) {
			if validation == .Abort {
				return {}, mln_gfx.error_unsupported("Vulkan layers not found")
			}
			if validation_required {
				support.log_event(.Error, LOG_TARGET_RENDER, "Vulkan layers not found")
			}
			validation = .Off
		}
	}

	extensions := make([dynamic]string, context.temp_allocator)
	portability := has_extension(available, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)
	if portability {
		append(&extensions, vk.KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME)
	}
	if has_extension(available, vk.KHR_SURFACE_EXTENSION_NAME) {
		append(&extensions, vk.KHR_SURFACE_EXTENSION_NAME)
		for surface in SURFACE_EXTENSIONS {
			if has_extension(available, surface.name) {
				append(&extensions, surface.name)
			}
		}
	}
	// The last, which goes when the layer does.
	if validation != .Off {
		append(&extensions, vk.EXT_DEBUG_UTILS_EXTENSION_NAME)
	}

	// Vulkan 1.2 has timeline semaphores in its core; a GPU of an older version
	// renders without them.
	api_version := min(loader_version, vk.API_VERSION_1_2)
	handle, result := instance_create(entry, api_version, portability, validation != .Off, extensions[:])
	if result == .ERROR_LAYER_NOT_PRESENT && validation != .Off && !validation_required {
		// A layer's manifest can advertise it while its library can't be loaded.
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"Vulkan validation layer could not be loaded; continuing without validation",
		)
		validation = .Off
		pop(&extensions)
		handle, result = instance_create(entry, api_version, portability, false, extensions[:])
	}
	if result != .SUCCESS {
		return {}, loader_error("Failed to create a Vulkan instance", result)
	}

	made = {
		entry       = entry,
		instance    = vulkan_instance_make(entry.GetInstanceProcAddr, handle),
		extensions  = slice.clone(extensions[:], support.process_allocator()),
		api_version = api_version,
	}
	if validation != .Off {
		made.validation_spec_version = validation_spec_version
		made.reports_validation = messenger_create(entry, handle, validation == .Abort)
		if !made.reports_validation {
			support.log_event(.Error, LOG_TARGET_RENDER, "Failed to register Vulkan debug utils callback")
		}
	}
	return made, nil
}

@(private = "file")
instance_create :: proc(
	entry: Vulkan_Entry,
	api_version: u32,
	portability, validation: bool,
	extensions: []string,
) -> (
	instance: vk.Instance,
	result: vk.Result,
) {
	app_info := vk.ApplicationInfo {
		sType              = .APPLICATION_INFO,
		pApplicationName   = "mln-rs",
		applicationVersion = 1,
		pEngineName        = "mln-rs",
		engineVersion      = 1,
		apiVersion         = api_version,
	}
	layer: cstring = VALIDATION_LAYER
	names := names_to_cstrings(extensions)
	info := vk.InstanceCreateInfo {
		sType                   = .INSTANCE_CREATE_INFO,
		flags                   = {.ENUMERATE_PORTABILITY_KHR} if portability else {},
		pApplicationInfo        = &app_info,
		enabledLayerCount       = 1 if validation else 0,
		ppEnabledLayerNames     = &layer,
		enabledExtensionCount   = u32(len(names)),
		ppEnabledExtensionNames = raw_data(names),
	}
	result = entry.CreateInstance(&info, nil, &instance)
	return
}

// Has the layer's warnings and errors logged, for the life of the instance. An
// error ends the process with `abort`.
@(private = "file")
messenger_create :: proc(entry: Vulkan_Entry, instance: vk.Instance, abort: bool) -> bool {
	debug_utils := instance_functions(entry.GetInstanceProcAddr, instance, Debug_Utils_Instance)
	info := vk.DebugUtilsMessengerCreateInfoEXT {
		sType           = .DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
		messageSeverity = {.WARNING, .ERROR},
		messageType     = {.GENERAL, .VALIDATION, .PERFORMANCE},
		pfnUserCallback = messenger_callback,
		pUserData       = rawptr(uintptr(abort)), // only its being nil counts
	}
	messenger: vk.DebugUtilsMessengerEXT
	return(
		debug_utils.CreateDebugUtilsMessengerEXT != nil &&
		debug_utils.CreateDebugUtilsMessengerEXT(instance, &info, nil, &messenger) == .SUCCESS \
	)
}

// Logs a message of the validation layer. `user_data` is not nil when an error
// ends the process.
@(private = "file")
messenger_callback :: proc "system" (
	severity: vk.DebugUtilsMessageSeverityFlagsEXT,
	types: vk.DebugUtilsMessageTypeFlagsEXT,
	data: ^vk.DebugUtilsMessengerCallbackDataEXT,
	user_data: rawptr,
) -> b32 {
	context = support.thread_context(support.process_allocator())
	message := "" if data == nil else string(data.pMessage)
	level := support.Level.Debug
	switch {
	case .ERROR in severity:
		level = .Error
		if user_data != nil {
			support.crash("Vulkan validation error", message, #location())
		}
	case .WARNING in severity:
		level = .Warn
	case .INFO in severity:
		level = .Info
	}
	support.log_event(level, LOG_TARGET_RENDER, "Vulkan validation message", {"detail", message})
	return false
}

// The error of a call that asks the loader what it has.
//
// A loader that finds no usable driver offers no Vulkan, as a missing one does,
// so the next backend may take its place.
@(private)
@(require_results)
loader_error :: proc(what: string, result: vk.Result) -> mln_gfx.Error {
	message := fmt.tprintf("%s: %s", what, result_string(result))
	if result == .ERROR_INCOMPATIBLE_DRIVER || result == .ERROR_INITIALIZATION_FAILED {
		return mln_gfx.error_unsupported(message)
	}
	return mln_gfx.error_failed(message)
}

// Temp-allocated.
@(private = "file")
enumerate_instance_layers :: proc(entry: Vulkan_Entry) -> (layers: []vk.LayerProperties, result: vk.Result) {
	for {
		count: u32
		result = entry.EnumerateInstanceLayerProperties(&count, nil)
		if result != .SUCCESS {
			return
		}
		layers = make([]vk.LayerProperties, int(count), context.temp_allocator)
		result = entry.EnumerateInstanceLayerProperties(&count, raw_data(layers))
		if result != .INCOMPLETE { 	// it has more since it was asked
			return layers[:count], result
		}
	}
}

// Temp-allocated.
@(private)
enumerate_instance_extensions :: proc(
	entry: Vulkan_Entry,
) -> (
	extensions: []vk.ExtensionProperties,
	result: vk.Result,
) {
	for {
		count: u32
		result = entry.EnumerateInstanceExtensionProperties(nil, &count, nil)
		if result != .SUCCESS {
			return
		}
		extensions = make([]vk.ExtensionProperties, int(count), context.temp_allocator)
		result = entry.EnumerateInstanceExtensionProperties(nil, &count, raw_data(extensions))
		if result != .INCOMPLETE {
			return extensions[:count], result
		}
	}
}

@(private)
@(require_results)
has_extension :: proc(extensions: []vk.ExtensionProperties, name: string) -> bool {
	for &extension in extensions {
		if fixed_string(&extension.extensionName) == name {
			return true
		}
	}
	return false
}

// The text of a name that Vulkan keeps in an array, up to its NUL. Borrowed:
// valid as long as `name`.
@(private)
@(require_results)
fixed_string :: proc(name: ^[$N]u8) -> string {
	for byte_, i in name {
		if byte_ == 0 {
			return string(name[:i])
		}
	}
	return string(name[:])
}

// `names` for a create info. Temp-allocated.
@(private)
@(require_results)
names_to_cstrings :: proc(names: []string) -> []cstring {
	pointers := make([]cstring, len(names), context.temp_allocator)
	for name, i in names {
		pointers[i] = strings.clone_to_cstring(name, context.temp_allocator)
	}
	return pointers
}

// Temp-allocated.
@(private)
enumerate_device_extensions :: proc(
	instance: ^Vulkan_Instance,
	physical_device: vk.PhysicalDevice,
) -> (
	extensions: []vk.ExtensionProperties,
	result: vk.Result,
) {
	for {
		count: u32
		result = instance.EnumerateDeviceExtensionProperties(physical_device, nil, &count, nil)
		if result != .SUCCESS {
			return
		}
		extensions = make([]vk.ExtensionProperties, int(count), context.temp_allocator)
		result = instance.EnumerateDeviceExtensionProperties(physical_device, nil, &count, raw_data(extensions))
		if result != .INCOMPLETE {
			return extensions[:count], result
		}
	}
}

// Temp-allocated.
@(private)
enumerate_physical_devices :: proc(
	instance: ^Vulkan_Instance,
) -> (
	physical_devices: []vk.PhysicalDevice,
	result: vk.Result,
) {
	for {
		count: u32
		result = instance.EnumeratePhysicalDevices(instance.handle, &count, nil)
		if result != .SUCCESS {
			return
		}
		physical_devices = make([]vk.PhysicalDevice, int(count), context.temp_allocator)
		result = instance.EnumeratePhysicalDevices(instance.handle, &count, raw_data(physical_devices))
		if result != .INCOMPLETE {
			return physical_devices[:count], result
		}
	}
}

// MoltenVK fills in a physical device's families when they are first asked for, and
// takes no lock for it, so only one thread at a time asks.
@(private = "file")
families_mutex: sync.Mutex

// Temp-allocated.
@(private)
queue_families :: proc(instance: ^Vulkan_Instance, physical_device: vk.PhysicalDevice) -> []vk.QueueFamilyProperties {
	sync.mutex_guard(&families_mutex)
	count: u32
	instance.GetPhysicalDeviceQueueFamilyProperties(physical_device, &count, nil)
	families := make([]vk.QueueFamilyProperties, int(count), context.temp_allocator)
	instance.GetPhysicalDeviceQueueFamilyProperties(physical_device, &count, raw_data(families))
	return families[:count]
}
