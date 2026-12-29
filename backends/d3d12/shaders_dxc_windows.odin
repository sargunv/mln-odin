package mln_backends_d3d12

// DXC, loaded when the first compiler is made from the `dxcompiler.dll` beside
// the module that holds this package, or else from the DLL search path, which
// doesn't take that module's directory: hosts such as .NET and Python load the
// C library from a directory of their own. Where `dxil.dll` sits beside it,
// DXC validates and signs what it compiles.
//
// What it compiles is kept in the disk cache (`mln_gfx.Disk_Cache`), under the
// versions of the compiler and the validator, the arguments and the source, so
// that the next process loads it instead.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import "mln:support"
// Its types: `dxcompiler.dll` is loaded, not linked.
import "vendor:directx/dxc"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system", private = "file")
foreign kernel32 {
	GetModuleHandleExW :: proc(flags: u32, module_name: rawptr, module: ^win32.HMODULE) -> win32.BOOL ---
}

@(private = "file")
GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT :: 0x2
// `module_name` is an address in the module, not its name.
@(private = "file")
GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS :: 0x4

// The entry point of a stage's HLSL, which also says its language version.
@(private)
Entry_Point :: union #no_nil {
	// `main`, in HLSL 2021.
	Entry_Point_Program,
	// Hosts supply their own entry point and use HLSL 2018.
	Entry_Point_Host,
}
@(private)
Entry_Point_Program :: struct {}
@(private)
Entry_Point_Host :: distinct string

// A DXC compiler. It stays on the thread that made it.
@(private)
Dxc :: struct {
	compiler:  ^dxc.ICompiler3, // Strong.
	// The versions of the compiler and the validator, which the DXIL depends
	// on: the start of the disk cache's keys. Owned.
	versions:  []u8,
	// `dxcompiler.dll`. Owned: freed after `compiler` is released.
	library:   win32.HMODULE,
	allocator: runtime.Allocator,
}

@(private = "file")
DXCOMPILER :: "dxcompiler.dll"

// Loads `dxcompiler.dll` from this module's directory, if it's there, or else
// from the DLL search path. The error lives in temp memory.
@(private = "file")
load_library :: proc() -> (library: win32.HMODULE, err: Maybe(string)) {
	// In a null-terminated buffer of UTF-16, as Windows has it.
	path := make([dynamic]u16, context.temp_allocator)
	if directory, ok := module_directory(context.temp_allocator); ok {
		append(&path, ..directory)
		append(&path, '\\')
		append_ascii(&path, DXCOMPILER)
		attributes := win32.GetFileAttributesW(cstring16(raw_data(path)))
		if attributes == win32.INVALID_FILE_ATTRIBUTES || attributes & win32.FILE_ATTRIBUTE_DIRECTORY != 0 {
			clear(&path)
		}
	}
	if len(path) == 0 {
		append_ascii(&path, DXCOMPILER)
	}
	library = win32.LoadLibraryW(cstring16(raw_data(path)))
	if library == nil {
		error := last_error_text()
		name, _ := win32.utf16_to_utf8(path[:len(path) - 1], context.temp_allocator)
		return nil, fmt.tprintf("%s: %s", name, error)
	}
	return library, nil
}

// Appends `text` and a null.
@(private = "file")
append_ascii :: proc(path: ^[dynamic]u16, text: string) {
	for c in transmute([]u8)text {
		append(path, u16(c))
	}
	append(path, 0)
}

// The directory of the executable or DLL that holds this package, in UTF-16
// and without a separator at its end. Returns memory from `allocator`.
@(private)
module_directory :: proc(allocator := context.allocator) -> (directory: []u16, ok: bool) {
	module: win32.HMODULE
	flags := u32(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT)
	if !GetModuleHandleExW(flags, rawptr(module_directory), &module) {
		return nil, false
	}
	// Room for the longest path that Windows has.
	name := make([]u16, 32_768, context.temp_allocator)
	length := win32.GetModuleFileNameW(module, raw_data(name), u32(len(name)))
	separator := slice.linear_search_reverse(name[:length], '\\') or_return
	return slice.clone(name[:separator], allocator), true
}

// Loads `dxcompiler.dll` and makes a compiler. Returns memory from `allocator`;
// free it with `dxc_destroy`. The error lives in temp memory.
@(private)
dxc_load :: proc(allocator := context.allocator) -> (self: Dxc, err: Maybe(string)) {
	self.allocator = allocator
	defer if err != nil {
		dxc_destroy(&self)
	}
	self.library = load_library() or_return
	create := dxc.pCreateInstanceProc(win32.GetProcAddress(self.library, dxc.CreateInstance_ProcName))
	if create == nil {
		return self, "dxcompiler.dll has no DxcCreateInstance"
	}
	if code := create(dxc.Compiler_CLSID, dxc.ICompiler3_UUID, &self.compiler); win32.FAILED(code) {
		return self, fmt.tprintf("DxcCreateInstance: %s", hresult_text(code))
	}
	if self.compiler == nil {
		return self, "DxcCreateInstance made no compiler"
	}
	// Fails without `dxil.dll`, or a DXC that validates by itself.
	validator: ^dxc.IValidator
	_ = create(&dxc_validator_clsid, dxc.IValidator_UUID, &validator)
	defer if validator != nil {
		validator->Release()
	}
	versions := make([dynamic]u8, allocator)
	append(&versions, "dxc")
	append_version(&versions, self.compiler)
	append_version(&versions, validator)
	self.versions = versions[:]
	return self, nil
}

// `CLSID_DxcValidator`.
@(private = "file", rodata)
dxc_validator_clsid := dxc.CLSID{0x8CA3E215, 0xF728, 0x4CF3, {0x8C, 0xDD, 0x88, 0xAF, 0x91, 0x75, 0x87, 0xA1}}

@(private)
dxc_destroy :: proc(self: ^Dxc) {
	if self.compiler != nil {
		self.compiler->Release()
	}
	if self.library != nil {
		win32.FreeLibrary(self.library)
	}
	delete(self.versions, self.allocator)
	self^ = {}
}

// Compiles a stage's HLSL to DXIL, for shader model 6.0, or loads what a compile
// of the same left in `cache`; nil is none. Returns memory from `allocator`; the
// error lives in temp memory.
@(private)
dxc_compile :: proc(
	self: ^Dxc,
	stage: mln_gfx.Stage,
	hlsl: string,
	entry: Entry_Point,
	cache: ^mln_gfx.Disk_Cache,
	allocator := context.allocator,
) -> (
	dxil: []u8,
	err: Maybe(string),
) {
	if cache == nil {
		return dxc_compile_stage(self, stage, hlsl, entry, allocator)
	}
	name, key := cache_entry(self.versions, stage, hlsl, entry, context.temp_allocator)
	if stored, ok := mln_gfx.disk_cache_load(cache, name, key, allocator); ok {
		return stored, nil
	}
	dxil = dxc_compile_stage(self, stage, hlsl, entry, allocator) or_return
	_ = mln_gfx.disk_cache_store(cache, name, key, dxil)
	return dxil, nil
}

// Compiles a stage's HLSL to DXIL without checking or updating the disk cache.
// Returns memory from `allocator`; the error lives in temp memory.
@(private)
dxc_compile_stage :: proc(
	self: ^Dxc,
	stage: mln_gfx.Stage,
	hlsl: string,
	entry: Entry_Point,
	allocator := context.allocator,
) -> (
	dxil: []u8,
	err: Maybe(string),
) {
	call_error :: proc(code: win32.HRESULT) -> string {
		return fmt.tprintf("DXC: %s", hresult_text(code))
	}
	arguments := stage_arguments(stage, entry)
	source := dxc.Buffer {
		Ptr      = raw_data(hlsl),
		Size     = uint(len(hlsl)),
		Encoding = win32.CP_UTF8,
	}
	result: ^dxc.IResult
	code := self.compiler->Compile(&source, raw_data(&arguments), len(arguments), nil, dxc.IResult_UUID, &result)
	if win32.FAILED(code) {
		return nil, call_error(code)
	}
	defer result->Release()
	status: win32.HRESULT
	if code = result->GetStatus(&status); win32.FAILED(code) {
		return nil, call_error(code)
	}
	if win32.FAILED(status) {
		errors: ^dxc.IBlobEncoding
		if code = result->GetErrorBuffer(&errors); win32.FAILED(code) {
			return nil, call_error(code)
		}
		defer errors->Release()
		text := strings.to_valid_utf8(string(blob_bytes(errors)), "\ufffd", context.temp_allocator)
		return nil, fmt.tprintf("DXC: %s", text)
	}
	object: ^dxc.IBlob
	if code = result->GetResult(&object); win32.FAILED(code) {
		return nil, call_error(code)
	}
	defer object->Release()
	return slice.clone(blob_bytes(object), allocator), nil
}

// The arguments of the compile of `stage` from `entry`; a host's entry point is
// in temp memory.
@(private = "file")
stage_arguments :: proc(stage: mln_gfx.Stage, entry: Entry_Point) -> [9]cstring16 {
	entry_point := cstring16("main")
	version := cstring16("2021")
	if name, host := entry.(Entry_Point_Host); host {
		entry_point = win32.utf8_to_wstring(string(name), context.temp_allocator)
		version = "2018"
	}
	return {
		"-E",
		entry_point,
		"-T",
		stage == .Vertex ? "vs_6_0" : "ps_6_0",
		"-HV",
		version,
		"-O3",
		"-no-warnings",
		// Bindings come from the `Shader_Key`, so the STAT reflection chunk is unused.
		"-Qstrip_reflect",
	}
}

// The disk cache's entry of a stage, its name and its key, which it takes no
// loaded DXC to compute. Returns memory from `allocator`.
@(private)
cache_entry :: proc(
	dxc_versions: []u8,
	stage: mln_gfx.Stage,
	hlsl: string,
	entry: Entry_Point,
	allocator := context.allocator,
) -> (
	name: string,
	key: []u8,
) {
	bytes := make([dynamic]u8, 0, len(dxc_versions) + 256 + len(hlsl), allocator)
	append(&bytes, ..dxc_versions)
	for argument in stage_arguments(stage, entry) {
		units := ([^]u16)(argument)
		for i := 0; units[i] != 0; i += 1 {
			append(&bytes, u8(units[i]), u8(units[i] >> 8))
		}
		append(&bytes, 0, 0)
	}
	append(&bytes, hlsl)
	return mln_gfx.entry_name("dxil", bytes[:], allocator), bytes[:]
}

// Appends the version of a DXC object, its commit where it reports one, or a
// zero for none. `object` may be nil.
@(private = "file")
append_version :: proc(key: ^[dynamic]u8, object: ^win32.IUnknown) {
	info: ^dxc.IVersionInfo
	if object == nil || win32.FAILED(object->QueryInterface(dxc.IVersionInfo_UUID, (^rawptr)(&info))) {
		append(key, 0)
		return
	}
	defer info->Release()
	append(key, 1)
	version: [2]u32le
	if win32.FAILED(info->GetVersion((^u32)(&version[0]), (^u32)(&version[1]))) {
		support.log_event(.Debug, LOG_TARGET_RENDER, "DXC reports no version")
	}
	append(key, ..slice.to_bytes(version[:]))
	info2: ^dxc.IVersionInfo2
	if win32.FAILED(info->QueryInterface(dxc.IVersionInfo2_UUID, (^rawptr)(&info2))) {
		return
	}
	defer info2->Release()
	count: u32le
	// In memory of the system's task allocator.
	hash: [^]u8
	code := info2->GetCommitInfo((^u32)(&count), &hash)
	defer win32.CoTaskMemFree(hash)
	if win32.SUCCEEDED(code) && hash != nil {
		append(key, ..slice.bytes_from_ptr(&count, size_of(count)))
		append(key, string(cstring(hash)))
		append(key, 0)
	}
}

// Borrowed: valid while the blob is held.
@(private = "file")
blob_bytes :: proc(blob: ^dxc.IBlob) -> []u8 {
	return ([^]u8)(blob->GetBufferPointer())[:blob->GetBufferSize()]
}
