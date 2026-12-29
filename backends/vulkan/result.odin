package mln_backends_vulkan

import "core:fmt"
import vk "vendor:vulkan"

// What `result` says, for an error's text. May live in temp memory.
@(private)
@(require_results)
result_string :: proc(result: vk.Result) -> string {
	#partial switch result {
	case .SUCCESS:
		return "Command completed successfully"
	case .NOT_READY:
		return "A fence or query has not yet completed"
	case .TIMEOUT:
		return "A wait operation has not completed in the specified time"
	case .EVENT_SET:
		return "An event is signaled"
	case .EVENT_RESET:
		return "An event is unsignaled"
	case .INCOMPLETE:
		return "A return array was too small for the result"
	case .ERROR_OUT_OF_HOST_MEMORY:
		return "A host memory allocation has failed"
	case .ERROR_OUT_OF_DEVICE_MEMORY:
		return "A device memory allocation has failed"
	case .ERROR_INITIALIZATION_FAILED:
		return "Initialization of an object has failed"
	case .ERROR_DEVICE_LOST:
		return(
			"The logical device has been lost. See <https://registry.khronos.org/vulkan/specs/1.3-extensions/html/vkspec.html#devsandqueues-lost-device>" \
		)
	case .ERROR_MEMORY_MAP_FAILED:
		return "Mapping of a memory object has failed"
	case .ERROR_LAYER_NOT_PRESENT:
		return "Layer specified does not exist"
	case .ERROR_EXTENSION_NOT_PRESENT:
		return "Extension specified does not exist"
	case .ERROR_FEATURE_NOT_PRESENT:
		return "Requested feature is not available on this device"
	case .ERROR_INCOMPATIBLE_DRIVER:
		return "Unable to find a Vulkan driver"
	case .ERROR_TOO_MANY_OBJECTS:
		return "Too many objects of the type have already been created"
	case .ERROR_FORMAT_NOT_SUPPORTED:
		return "Requested format is not supported on this device"
	case .ERROR_FRAGMENTED_POOL:
		return "A requested pool allocation has failed due to fragmentation of the pool's memory"
	case .ERROR_UNKNOWN:
		return "An unknown error has occurred, due to an implementation or application bug"
	case:
		return fmt.tprintf("%v", result)
	}
}
