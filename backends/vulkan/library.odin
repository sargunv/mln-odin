package mln_backends_vulkan

import "core:dynlib"
// Used only on macOS.
@(require) import "core:os"
import "core:strings"
import mln_gfx "mln:gfx"
import vk "vendor:vulkan"

// The system's Vulkan library, loaded at run time.

// Where Vulkan's loader may be, in the order to try.
//
// On macOS a host may provide it, and a developer's setup may have it in
// `VULKAN_SDK` or in Homebrew, whose directory the system doesn't search.
// Temp-allocated.
@(private)
loader_candidates :: proc() -> []string {
	when ODIN_OS == .Darwin {
		return darwin_candidates("libvulkan.1.dylib", "libvulkan.dylib")
	} else when ODIN_OS == .Windows {
		return strings_temp("vulkan-1.dll")
	} else when ODIN_PLATFORM_SUBTARGET == .Android {
		return strings_temp("libvulkan.so")
	} else {
		return strings_temp("libvulkan.so.1")
	}
}

// Where MoltenVK, Vulkan on Metal, may be, in the order to try: it works without
// a loader too. None on the systems that lack it. Temp-allocated.
@(private)
moltenvk_candidates :: proc() -> []string {
	when ODIN_OS == .Darwin {
		return darwin_candidates("libMoltenVK.dylib")
	} else {
		return nil
	}
}

when ODIN_OS == .Darwin {
	// `names` as the system finds them, then the first of them in the directories
	// of an SDK and of Homebrew.
	@(private = "file")
	darwin_candidates :: proc(names: ..string) -> []string {
		candidates := make([dynamic]string, context.temp_allocator)
		append(&candidates, ..names)
		if sdk := os.get_env("VULKAN_SDK", context.temp_allocator); sdk != "" {
			append(&candidates, strings.concatenate({sdk, "/lib/", names[0]}, context.temp_allocator))
		}
		for directory in ([]string{"/opt/homebrew/lib/", "/usr/local/lib/"}) {
			append(&candidates, strings.concatenate({directory, names[0]}, context.temp_allocator))
		}
		return candidates[:]
	}
} else {
	@(private = "file")
	strings_temp :: proc(name: string) -> []string {
		names := make([]string, 1, context.temp_allocator)
		names[0] = name
		return names
	}
}

// The first library of `candidates` that loads. It stays loaded for the life of
// the process, as its functions do.
//
// Fails with `Error_Kind.Unsupported` when none does.
@(private)
entry_load_first :: proc(candidates: []string) -> (entry: Vulkan_Entry, err: mln_gfx.Error) {
	problem := "library not found"
	for path in candidates {
		library, loaded := dynlib.load_library(path)
		if !loaded {
			problem = strings.clone(dynlib.last_error(), context.temp_allocator)
			continue
		}
		address, found := dynlib.symbol_address(library, "vkGetInstanceProcAddr")
		if !found {
			problem = strings.concatenate({path, " has no vkGetInstanceProcAddr"}, context.temp_allocator)
			dynlib.unload_library(library)
			continue
		}
		return entry_make(vk.ProcGetInstanceProcAddr(address)), nil
	}
	return {}, mln_gfx.error_unsupportedf("No Vulkan library: %s", problem)
}

// The entry whose functions `get_instance_proc_addr` looks up.
@(private)
@(require_results)
entry_make :: proc(get_instance_proc_addr: vk.ProcGetInstanceProcAddr) -> Vulkan_Entry {
	entry := instance_functions(get_instance_proc_addr, nil, Vulkan_Entry)
	// Vulkan 1.0's loaders don't look this one up without an instance.
	entry.GetInstanceProcAddr = get_instance_proc_addr
	return entry
}

// The system's Vulkan library, or MoltenVK where there is no loader.
//
// Fails with `Error_Kind.Unsupported` without either.
@(private)
@(require_results)
entry_load :: proc() -> (entry: Vulkan_Entry, err: mln_gfx.Error) {
	entry, err = entry_load_first(loader_candidates())
	if err == nil {
		return
	}
	if moltenvk := moltenvk_candidates(); len(moltenvk) > 0 {
		return entry_load_first(moltenvk)
	}
	return
}
