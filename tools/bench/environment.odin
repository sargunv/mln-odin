package mln_tools_bench

// What a run's numbers depend on besides the code: the machine, the GPU a
// scenario drew on, and the fixtures it read. `mln-bench compare` holds
// changes against their noise only between runs whose environments are equal.

import "core:fmt"
import "core:strings"

import "mln:support"
@(require) import "mln:sys/darwin"

// derive(Json)
@(private)
Environment :: struct {
	// The operating system and its version.
	os:                  string,
	arch:                string,
	// The CPU's model.
	cpu:                 string,
	// How the process counted instructions, if it could.
	instruction_counter: Maybe(string),
	// The GPU a scenario drew on; nil for a scenario that draws nothing.
	gpu:                 Maybe(Gpu),
	// The hash of the fixture manifest a scenario read; nil for one that
	// reads no fixtures.
	fixtures:            Maybe(string),
}

// A device a scenario drew on.
// derive(Json)
@(private)
Gpu :: struct {
	// The adapter's or device's name, as its driver gives it.
	name:     string,
	// The API the renderer drew through.
	backend:  string,
	// Whether it rasterizes on the CPU, such as lavapipe or WARP. Its
	// numbers are compared only with another CPU rasterizer's.
	software: bool,
}

// Frees the strings, which came from `allocator`.
@(private)
gpu_destroy :: proc(self: ^Gpu, allocator := context.allocator) {
	delete(self.name, allocator)
	delete(self.backend, allocator)
	self^ = {}
}

// Writes `Gpu { name: "..", backend: "..", software: false }`, for the
// differences between environments.
@(private = "file")
gpu_debug_format :: proc(b: ^strings.Builder, self: ^Gpu) {
	strings.write_string(b, "Gpu { name: ")
	support.write_rust_debug_str(b, self.name)
	strings.write_string(b, ", backend: ")
	support.write_rust_debug_str(b, self.backend)
	fmt.sbprintf(b, ", software: %t }", self.software)
}

// The machine's part of the environment.
@(private, require_results)
environment_machine :: proc() -> Environment {
	machine := Environment {
		os   = os_(),
		arch = strings.clone(ARCH),
		cpu  = cpu(),
	}
	if counter, ok := instruction_counter(); ok {
		machine.instruction_counter = strings.clone(counter)
	}
	return machine
}

// The OS family without its kernel/version suffix (`"linux"`, `"macos"`).
// Borrowed: valid while the environment is.
@(private, require_results)
environment_os_family :: proc(self: ^Environment) -> string {
	rest := self.os
	return support.split_whitespace_next(&rest) or_else self.os
}

// Differences that invalidate deterministic counts (allocations, heap,
// draw calls, pipeline counts): OS family, architecture, GPU backend and
// software-vs-hardware mode, and fixture snapshot. CPU model and kernel
// patch version are ignored so heterogeneous CI runners share baselines.
@(private, require_results)
environment_count_differences :: proc(self, other: ^Environment) -> []string {
	differences := make([dynamic]string)
	check_difference(&differences, "os", environment_os_family(self), environment_os_family(other))
	check_difference(&differences, "arch", self.arch, other.arch)
	check_difference(&differences, "fixtures", maybe_string_debug(self.fixtures), maybe_string_debug(other.fixtures))
	self_gpu, self_drew := self.gpu.?
	other_gpu, other_drew := other.gpu.?
	// Without a GPU, the backend and the mode are zero values.
	if self_drew != other_drew || self_gpu.backend != other_gpu.backend || self_gpu.software != other_gpu.software {
		append(&differences, fmt.aprintf("gpu: %s / %s", maybe_gpu_debug(&self.gpu), maybe_gpu_debug(&other.gpu)))
	}
	return differences[:]
}

// Whether both environments used the same CPU and instruction counter,
// which retired instruction counts depend on.
@(private, require_results)
environment_same_instruction_env :: proc(self, other: ^Environment) -> bool {
	return self.cpu == other.cpu && self.instruction_counter == other.instruction_counter
}

// The fields in which `self` and `other` differ, as `name: a / b`.
@(private, require_results)
environment_differences :: proc(self, other: ^Environment) -> []string {
	differences := make([dynamic]string)
	check_difference(&differences, "os", self.os, other.os)
	check_difference(&differences, "arch", self.arch, other.arch)
	check_difference(&differences, "cpu", self.cpu, other.cpu)
	check_difference(
		&differences,
		"instruction counter",
		maybe_string_debug(self.instruction_counter),
		maybe_string_debug(other.instruction_counter),
	)
	check_difference(&differences, "gpu", maybe_gpu_debug(&self.gpu), maybe_gpu_debug(&other.gpu))
	check_difference(&differences, "fixtures", maybe_string_debug(self.fixtures), maybe_string_debug(other.fixtures))
	return differences[:]
}

// Writes the environment for reading, on one line.
@(private)
environment_format :: proc(b: ^strings.Builder, self: ^Environment) {
	fmt.sbprintf(b, "%s %s, %s", self.os, self.arch, self.cpu)
	if gpu, ok := self.gpu.?; ok {
		software := ", CPU rasterizer" if gpu.software else ""
		fmt.sbprintf(b, ", %s (%s%s)", gpu.name, gpu.backend, software)
	}
	if self.instruction_counter == nil {
		strings.write_string(b, ", no instruction counter")
	}
}

// Adds `name: a / b` to `differences`, from the list's allocator, unless `a` is
// `b`.
@(private = "file")
check_difference :: proc(differences: ^[dynamic]string, name, a, b: string) {
	if a != b {
		append(differences, fmt.aprintf("%s: %s / %s", name, a, b))
	}
}

// `None` or `Some("..")`, in temp memory.
@(private = "file", require_results)
maybe_string_debug :: proc(value: Maybe(string)) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_maybe(&b, value, support.write_rust_debug_str)
	return strings.to_string(b)
}

// `None` or `Some(Gpu { .. })`, in temp memory.
@(private = "file", require_results)
maybe_gpu_debug :: proc(value: ^Maybe(Gpu)) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_maybe(&b, value^, proc(b: ^strings.Builder, gpu: Gpu) {
		gpu := gpu
		gpu_debug_format(b, &gpu)
	})
	return strings.to_string(b)
}

// The names that recorded runs have: `aarch64`, not Odin's `arm64`.
@(private = "file")
ARCH :: "aarch64" when ODIN_ARCH == .arm64 else "x86_64" when ODIN_ARCH == .amd64 else ODIN_ARCH_STRING

when ODIN_OS == .Darwin {
	// The value of the system's string `name`; not ok where it has none.
	@(private = "file", require_results)
	sysctl :: proc(name: string) -> (value: string, ok: bool) {
		name_ := strings.clone_to_cstring(name, context.temp_allocator)
		size: uint
		// A nil buffer asks for the value's size, which `size` receives.
		if darwin.sysctlbyname(name_, nil, &size, nil, 0) != 0 {
			return "", false
		}
		buffer := make([]u8, size, context.temp_allocator)
		if darwin.sysctlbyname(name_, raw_data(buffer), &size, nil, 0) != 0 {
			return "", false
		}
		text := support.string_from_utf8_lossy(buffer[:min(int(size), len(buffer))], context.temp_allocator)
		return strings.clone(support.trim(support.trim_end_matches(text, "\x00"))), true
	}
}

@(private = "file", require_results)
os_ :: proc() -> string {
	when ODIN_OS == .Darwin {
		version, _ := sysctl("kern.osproductversion")
		return strings.concatenate({"macos ", version})
	} else {
		return strings.clone(ODIN_OS_STRING)
	}
}

@(private = "file", require_results)
cpu :: proc() -> string {
	when ODIN_OS == .Darwin {
		if brand, ok := sysctl("machdep.cpu.brand_string"); ok {
			return brand
		}
	}
	return strings.clone("unknown")
}

// Frees the strings of a list and the array, all from the array's allocator,
// and leaves nil.
@(private)
strings_destroy :: proc(list: ^[dynamic]string) {
	for item in list {
		delete(item, list.allocator)
	}
	delete(list^)
	list^ = nil
}
