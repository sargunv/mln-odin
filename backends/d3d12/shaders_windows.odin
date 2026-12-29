package mln_backends_d3d12

// D3D12 compiles each program variant from HLSL to DXIL at first use.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_gfx "mln:gfx"
import "mln:support"

// Compiles programs to DXIL, which it keeps in the disk cache
// (`mln_gfx.Disk_Cache`) for the next process. It stays on the thread that made
// it.
Shader_Compiler :: struct {
	dxc:       Dxc, // Owned.
	cache:     Maybe(mln_gfx.Disk_Cache), // Owned.
	allocator: runtime.Allocator,
}

// A program compiled to DXIL. Crosses threads.
Compiled_Program :: struct {
	using arc:          support.Arc,
	// The program it is compiled from.
	program:            ^mln_gfx.Program, // Borrowed: static.
	vertex:             []u8, // Owned, from the Arc's allocator.
	fragment:           []u8, // Owned, from the Arc's allocator.
	// Whether the vertex stage reads the draw's offsets.
	reads_draw_offsets: bool,
}

@(private = "file")
compiled_program_destroy :: proc(self: ^Compiled_Program) {
	delete(self.vertex, self.allocator)
	delete(self.fragment, self.allocator)
}

// A `mln_gfx.Shader_Key` whose defines are compared by their text.
@(private = "file")
Program_Key :: struct {
	program:    ^mln_gfx.Program, // Borrowed: static.
	projection: mln_gfx.Projection_Variant,
	// Interned in `programs.texts`.
	defines:    string,
}

// What the process compiled, whose memory is from
// `support.process_allocator()`.
@(private = "file")
programs: struct {
	once:  sync.Once,
	cache: mln_gfx.Once_Cache(Program_Key, Compiled_Program),
	mutex: sync.Mutex,
	texts: strings.Intern, // guarded by mutex
}

@(private = "file")
program_key :: proc(key: ^mln_gfx.Shader_Key) -> Program_Key {
	sync.once_do(&programs.once, proc() {
		allocator := support.process_allocator()
		programs.cache = mln_gfx.once_cache_make(Program_Key, Compiled_Program, nil, allocator)
		strings.intern_init(&programs.texts, allocator, allocator)
	})
	text := strings.builder_make(context.temp_allocator)
	for define in mln_gfx.shader_key_define_values(key, context.temp_allocator) {
		fmt.sbprintf(&text, "%s %s\n", define.name, define.value)
	}
	sync.mutex_lock(&programs.mutex)
	defer sync.mutex_unlock(&programs.mutex)
	defines, _ := strings.intern_get(&programs.texts, strings.to_string(text))
	return {key.program, key.projection, defines}
}

// What a compile of one program works on.
@(private = "file")
Compile :: struct {
	key:          ^mln_gfx.Shader_Key, // Borrowed: valid for the call.
	source:       ^mln_gfx.Hlsl_Source, // Borrowed: static.
	dxc_versions: []u8, // Borrowed: valid for the call.
	cache:        ^mln_gfx.Disk_Cache, // Borrowed: valid for the call. nil for none.
	dxc:          ^Dxc_Provider, // Borrowed: valid for the call.
}

// The program of the compile's key, which is compiled once a process: a strong
// reference that the caller releases. A failure isn't kept: the next compile of
// the key tries again, as does a caller that waited for another's compile that
// failed, with its own.
@(private = "file")
compile_once :: proc(compile: ^Compile) -> (program: ^Compiled_Program, err: mln_gfx.Gpu_Error) {
	key := program_key(compile.key)
	made, failed := mln_gfx.once_cache_get_or_create(
		&programs.cache,
		key,
		proc(compile: ^Compile) -> (value: ^Compiled_Program, err: Maybe(string)) {
			allocator := support.process_allocator()
			compiled := compile_program(
				compile.key,
				compile.source,
				compile.dxc_versions,
				compile.cache,
				compile.dxc,
				allocator,
			) or_return
			return support.arc_create(compiled, compiled_program_destroy, allocator), nil
		},
		compile,
	)
	if text, has := failed.?; has {
		return nil, mln_gfx.Gpu_Error_Invalid(text)
	}
	return made, nil
}

// Loads DXC. Without `dxcompiler.dll` beside the executable or DLL that holds
// this package or on the DLL search path, it fails with
// `mln_gfx.Gpu_Error_Unsupported`. Returns memory from `allocator`; free it with
// `shader_compiler_destroy`. The error's text lives in temp memory.
@(require_results)
shader_compiler_make :: proc(allocator := context.allocator) -> (self: Shader_Compiler, err: mln_gfx.Gpu_Error) {
	loaded, load_err := dxc_load(allocator)
	if text, failed := load_err.?; failed {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("DXC: %s", text))
	}
	self = {
		dxc       = loaded,
		allocator = allocator,
	}
	if cache, on := mln_gfx.disk_cache_open("d3d12", allocator); on {
		self.cache = cache
	}
	return self, nil
}

shader_compiler_destroy :: proc(self: ^Shader_Compiler) {
	dxc_destroy(&self.dxc)
	if cache, on := &self.cache.?; on {
		mln_gfx.disk_cache_destroy(cache)
	}
	self^ = {}
}

// Compiles the variant's HLSL once per process. Concurrent requests for the same
// key share a successful compile and retry a failed one. The caller releases the
// program with `support.arc_release`. The error's text lives in temp memory.
@(require_results)
shader_compiler_compile :: proc(
	self: ^Shader_Compiler,
	key: ^mln_gfx.Shader_Key,
) -> (
	program: ^Compiled_Program,
	err: mln_gfx.Gpu_Error,
) {
	source := key.program.sources.hlsl
	if source == nil {
		return nil, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s has no HLSL", key.program.name))
	}
	provider := Dxc_Provider(&self.dxc)
	return compile_once(&Compile{key, source, self.dxc.versions, &self.cache.? or_else nil, &provider})
}

// The work of `shader_compiler_compile` for `key`, for another thread to run: it
// loads a DXC compiler of its own only on a disk-cache miss, since a DXC compiler
// stays on the thread that made it, and only where no other compile of `key` came
// first. The zero job when `key` is already compiled in this process or has no
// HLSL. A compile that fails here fails as the shader's compile again, on the
// thread that makes it.
@(private)
shader_compiler_prepare :: proc(self: ^Shader_Compiler, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
	// The job's captures.
	Prepare :: struct {
		key:          mln_gfx.Shader_Key, // Owned.
		source:       ^mln_gfx.Hlsl_Source, // Borrowed: static.
		cache:        Maybe(mln_gfx.Disk_Cache), // Owned.
		dxc_versions: []u8, // Owned.
		allocator:    runtime.Allocator,
	}
	source := key.program.sources.hlsl
	if source == nil || mln_gfx.once_cache_contains(&programs.cache, program_key(key)) {
		return {}
	}
	prepare := Prepare {
		key          = mln_gfx.shader_key_clone(key),
		source       = source,
		dxc_versions = slice.clone(self.dxc.versions, self.allocator),
		allocator    = self.allocator,
	}
	if cache, on := self.cache.?; on {
		prepare.cache = mln_gfx.disk_cache_at(strings.clone(cache.directory, self.allocator), self.allocator)
	}
	return support.job_make(prepare, proc(prepare: ^Prepare) {
			provider := Dxc_Provider(Dxc_Provider_Lazy{allocator = prepare.allocator})
			defer dxc_provider_destroy(&provider)
			program, _ := compile_once(
				&Compile{&prepare.key, prepare.source, prepare.dxc_versions, &prepare.cache.? or_else nil, &provider},
			)
			support.arc_release(program)
		}, proc(prepare: ^Prepare) {
			mln_gfx.shader_key_destroy(&prepare.key)
			if cache, on := &prepare.cache.?; on {
				mln_gfx.disk_cache_destroy(cache)
			}
			delete(prepare.dxc_versions, prepare.allocator)
		}, self.allocator)
}

// Compiles the HLSL `source` of a `stage`, whose entry point is `entry_point`,
// to DXIL for shader model 6.0: a host's own shaders, such as an overlay's, which
// bind through a root signature of the host's. Returns memory from `allocator`;
// the error's text lives in temp memory.
@(require_results)
shader_compiler_compile_hlsl :: proc(
	self: ^Shader_Compiler,
	stage: mln_gfx.Stage,
	source: string,
	entry_point: string,
	allocator := context.allocator,
) -> (
	dxil: []u8,
	err: mln_gfx.Gpu_Error,
) {
	cache := &self.cache.? or_else nil
	compiled, failed := dxc_compile(&self.dxc, stage, source, Entry_Point_Host(entry_point), cache, allocator)
	if text, has := failed.?; has {
		return nil, mln_gfx.Gpu_Error_Invalid(text)
	}
	return compiled, nil
}

// Where a compile that the disk cache misses gets its compiler.
@(private)
Dxc_Provider :: union #no_nil {
	// A compiler of this thread's. Borrowed: valid while the provider is in use.
	^Dxc,
	Dxc_Provider_Lazy,
	Dxc_Provider_Unavailable,
}

// A compiler that is loaded when it's first asked for. Owned.
@(private)
Dxc_Provider_Lazy :: struct {
	dxc:       Maybe(Dxc),
	allocator: runtime.Allocator,
}

// None: a test's, that expects the disk cache to hit.
@(private)
Dxc_Provider_Unavailable :: struct {}

@(private = "file")
dxc_provider_destroy :: proc(self: ^Dxc_Provider) {
	if lazy, is_lazy := &self.(Dxc_Provider_Lazy); is_lazy {
		if loaded, has := &lazy.dxc.?; has {
			dxc_destroy(loaded)
		}
	}
	self^ = {}
}

@(private = "file")
dxc_provider_get :: proc(self: ^Dxc_Provider) -> (found: ^Dxc, err: Maybe(string)) {
	switch &provider in self {
	case ^Dxc:
		return provider, nil
	case Dxc_Provider_Lazy:
		if provider.dxc == nil {
			provider.dxc = dxc_load(provider.allocator) or_return
		}
		if loaded, has := &provider.dxc.?; has {
			return loaded, nil
		}
	case Dxc_Provider_Unavailable:
	}
	return nil, "there is no DXC"
}

// Compiles both stages of `key` from `source`, or loads them from `cache`; nil
// is none. The program is a value, to be put in an `Arc` of `allocator`'s, which
// its stages are from. The error lives in temp memory.
@(private)
compile_program :: proc(
	key: ^mln_gfx.Shader_Key,
	source: ^mln_gfx.Hlsl_Source,
	dxc_versions: []u8,
	cache: ^mln_gfx.Disk_Cache,
	provider: ^Dxc_Provider,
	allocator := context.allocator,
) -> (
	compiled: Compiled_Program,
	err: Maybe(string),
) {
	stages: [mln_gfx.Stage][]u8
	defer if err != nil {
		for dxil in stages {
			delete(dxil, allocator)
		}
	}
	for &dxil, stage in stages {
		hlsl := compose(key, stage, source, context.temp_allocator) or_return
		name: string
		cache_key: []u8
		if cache != nil {
			name, cache_key = cache_entry(dxc_versions, stage, hlsl, Entry_Point_Program{}, context.temp_allocator)
			if stored, ok := mln_gfx.disk_cache_load(cache, name, cache_key, allocator); ok {
				dxil = stored
				continue
			}
		}
		compiler := dxc_provider_get(provider) or_return
		made, failed := dxc_compile_stage(compiler, stage, hlsl, Entry_Point_Program{}, allocator)
		if text, has := failed.?; has {
			return {}, fmt.tprintf("%s %s: %s", key.program.name, mln_gfx.stage_debug_names[stage], text)
		}
		dxil = made
		if cache != nil {
			_ = mln_gfx.disk_cache_store(cache, name, cache_key, dxil)
		}
	}
	return Compiled_Program {
			program = key.program,
			vertex = stages[.Vertex],
			fragment = stages[.Fragment],
			reads_draw_offsets = uses_draw_offsets(source.vertex),
		},
		nil
}
