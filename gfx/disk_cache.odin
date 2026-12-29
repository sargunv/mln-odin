package mln_gfx

import "base:intrinsics"
import "base:runtime"
import "core:encoding/endian"
import "core:fmt"
import "core:strings"
import "core:sync"
import "mln:support"
import "mln:sys/platform"

// What the native backends compile once and keep across processes, such as
// a Vulkan pipeline cache's data or a D3D12 shader's DXIL, in files of a
// directory of the user's.
//
// Each entry is a file that holds its key and a checksum beside its bytes.
// A read returns the bytes only for a whole entry of the same key, so a
// missing, truncated, corrupt or stale file is a miss. A write goes to a
// file of its own in the same directory, then renames it over the entry, so
// that processes reading or writing the same entry at once see either the
// old file or the new one. Failures are logged and leave the entry as it
// was: the cache only ever saves work.

// The largest entry, header and key included, that the cache reads or
// writes.
MAX_ENTRY_BYTES :: u64(64 << 20)

// The first bytes of every entry.
@(private = "file")
MAGIC :: [8]u8{'M', 'L', 'N', 'G', 'P', 'U', 'C', 0}
// The version of the entry layout, which a change of the layout bumps.
@(private = "file")
FORMAT_VERSION :: u32(1)
// The magic, the format version, the key's length (`u32`), the bytes'
// length (`u64`) and the checksum (`u64`) of the key and the bytes, little
// endian.
@(private)
HEADER_LEN :: 8 + 4 + 4 + 8 + 8

// Where the caches are: in the default directory (or fallback directory on
// platforms without one) until `set_directory` chooses.
@(private)
Directory :: union #no_nil {
	Directory_Default,
	Directory_Chosen,
}
@(private)
Directory_Default :: struct {}
// The directory `set_directory` chose, nil when it turned the caches off.
@(private)
Directory_Chosen :: distinct Maybe(string) // Owned.

// Frees the chosen directory, made in `allocator`, and leaves
// `Directory_Default`.
@(private)
directory_destroy :: proc(d: ^Directory, allocator: runtime.Allocator) {
	switch &v in d {
	case Directory_Default:
	case Directory_Chosen:
		if path, ok := Maybe(string)(v).?; ok {
			delete(path, allocator)
		}
	}
	d^ = Directory_Default{}
}

@(private)
Directory_State :: struct {
	chosen:   Directory,
	fallback: Maybe(string), // Owned.
}

// The directories the process keeps its caches in, whose paths live in
// `support.process_allocator()`.
@(private)
process_directory: struct {
	mutex: sync.Mutex,
	state: Directory_State, // guarded by mutex
}

// Sets the directory the process keeps its caches in, or with nil turns
// the caches off. It applies to the caches that backends open afterwards,
// as a new renderer or device does. Copies `directory` into the process
// allocator.
//
// Until it is called, the caches are in an `mln-rs` directory of the
// user's cache directory: `~/Library/Caches` on macOS, `%LOCALAPPDATA%` on
// Windows, and `$XDG_CACHE_HOME` or `~/.cache` on other Unix systems.
// Android and OpenHarmony have no such directory without the app's
// context, so they use the fallback directory (`set_fallback_directory`,
// which `mln_runtime` derives from `Runtime_Options.cache_path`) or stay off
// until the app gives one.
set_directory :: proc(directory: Maybe(string)) {
	allocator := support.process_allocator()
	chosen: Maybe(string)
	if path, ok := directory.?; ok {
		chosen = strings.clone(path, allocator)
	}
	state := &process_directory
	sync.mutex_lock(&state.mutex)
	previous := state.state.chosen
	state.state.chosen = Directory_Chosen(chosen)
	sync.mutex_unlock(&state.mutex)
	directory_destroy(&previous, allocator)
}

// Sets a fallback cache directory used only when `set_directory` has not
// been called and the platform has no user cache directory (such as Android
// or OpenHarmony). `mln_runtime` calls this with a sibling directory of
// `Runtime_Options.cache_path` so hosts that already configure a tile cache
// get persistent pipeline caching without an extra setting. Copies
// `directory` into the process allocator.
set_fallback_directory :: proc(directory: Maybe(string)) {
	allocator := support.process_allocator()
	fallback: Maybe(string)
	if path, ok := directory.?; ok {
		fallback = strings.clone(path, allocator)
	}
	state := &process_directory
	sync.mutex_lock(&state.mutex)
	previous := state.state.fallback
	state.state.fallback = fallback
	sync.mutex_unlock(&state.mutex)
	if path, ok := previous.?; ok {
		delete(path, allocator)
	}
}

// The directory the process keeps its caches in, if they are on: the one
// `set_directory` set, else the platform default, else the fallback from
// `set_fallback_directory`. Returns memory from `allocator`; free it with
// `delete`.
@(require_results)
directory :: proc(allocator := context.allocator) -> (path: string, ok: bool) {
	state := &process_directory
	sync.mutex_lock(&state.mutex)
	defer sync.mutex_unlock(&state.mutex)
	switch chosen in state.state.chosen {
	case Directory_Chosen:
		chosen_path := Maybe(string)(chosen).? or_return
		return strings.clone(chosen_path, allocator), true
	case Directory_Default:
		if default, has := default_directory(allocator); has {
			return default, true
		}
		fallback := state.state.fallback.? or_return
		return strings.clone(fallback, allocator), true
	}
	return {}, false
}

// The platform's user cache directory joined with `mln-rs`: on macOS
// `$HOME/Library/Caches/mln-rs`, on Windows that of `%LOCALAPPDATA%`, elsewhere
// that of `$XDG_CACHE_HOME`, or of `$HOME/.cache`. None on Android, and when the
// variable isn't an absolute path.
// Returns memory from `allocator`; free it with `delete`.
@(private)
default_directory :: proc(allocator := context.allocator) -> (path: string, ok: bool) {
	// The value of `var`, in temp memory, if it is an absolute path.
	absolute :: proc(var: string) -> (path: string, ok: bool) {
		value, found := platform.environment_lookup(var, context.temp_allocator)
		if !found || !support.path_is_absolute(value) {
			return "", false
		}
		return value, true
	}
	base: string
	when ODIN_OS == .Windows {
		base = absolute("LOCALAPPDATA") or_return
	} else when ODIN_PLATFORM_SUBTARGET == .Android {
		// An app's files are where only its Java side knows.
		return "", false
	} else when ODIN_OS == .Darwin && ODIN_PLATFORM_SUBTARGET == .Default {
		home := absolute("HOME") or_return
		base = support.path_join(
			support.path_join(home, "Library", context.temp_allocator),
			"Caches",
			context.temp_allocator,
		)
	} else {
		if cache_home, found := absolute("XDG_CACHE_HOME"); found {
			base = cache_home
		} else {
			home := absolute("HOME") or_return
			base = support.path_join(home, ".cache", context.temp_allocator)
		}
	}
	return support.path_join(base, "mln-rs", allocator), true
}

// Makes `path` and its parents. Succeeds when `path` is already a directory,
// which `platform.path_make_directories` reports as `.Exist`.
@(private = "file")
create_dir_all :: proc(path: string) -> platform.Error {
	if path == "" {
		return nil
	}
	err := platform.path_make_directories(path)
	if err == .Exist && platform.path_is_directory(path) {
		return nil
	}
	return err
}

// A directory of cache entries.
//
// Crosses threads.
Disk_Cache :: struct {
	directory: string, // Owned.
	allocator: runtime.Allocator,
}

// The cache in `subdirectory` of the process's `directory`, if the
// caches are on. Returns memory from `allocator`; free it with
// `disk_cache_destroy`.
@(require_results)
disk_cache_open :: proc(subdirectory: string, allocator := context.allocator) -> (cache: Disk_Cache, ok: bool) {
	dir := directory(context.temp_allocator) or_return
	return disk_cache_at(support.path_join(dir, subdirectory, allocator), allocator), true
}

// The cache in `directory`, made on the first write. Takes ownership of
// `directory`, which `allocator` made; free the cache with
// `disk_cache_destroy`.
@(require_results)
disk_cache_at :: proc(directory: string, allocator := context.allocator) -> Disk_Cache {
	return Disk_Cache{directory = directory, allocator = allocator}
}

// The bytes of the entry `name` if it is whole and was stored under
// `key`. `name` is a file name, which `entry_name` can make of a key.
// Returns memory from `allocator`; free it with `delete`.
@(require_results)
disk_cache_load :: proc(
	self: ^Disk_Cache,
	name: string,
	key: []u8,
	allocator := context.allocator,
) -> (
	bytes_: []u8,
	ok: bool,
) {
	path := support.path_join(self.directory, name, context.temp_allocator)
	entry, err := read_bounded(path, allocator)
	if err != nil {
		if os_err, is_os := err.(platform.Error); is_os && os_err == .Not_Exist {
			return nil, false
		}
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"unreadable cache entry",
			{"path", path},
			{"error", io_error_string(err)},
		)
		return nil, false
	}
	stored, problem := decode(entry, key)
	if text, has := problem.?; has {
		support.log_event(
			.Debug,
			LOG_TARGET_RENDER,
			"cache entry skipped",
			{"path", path},
			{"problem", support.Str(text)},
		)
		delete(entry, allocator)
		return nil, false
	}
	// To the start of the block, which the caller frees.
	copy(entry, stored)
	return entry[:len(stored)], true
}

// Stores `bytes_` as the entry `name` under `key`, replacing what was
// there. Returns whether it did: it doesn't for an entry larger than
// `MAX_ENTRY_BYTES` or when the file system refuses.
disk_cache_store :: proc(self: ^Disk_Cache, name: string, key: []u8, bytes_: []u8) -> bool {
	path := support.path_join(self.directory, name, context.temp_allocator)
	entry, ok := encode(key, bytes_, context.allocator)
	defer delete(entry, context.allocator)
	if !ok {
		support.log_event(
			.Debug,
			LOG_TARGET_RENDER,
			"cache entry too large to store",
			{"path", path},
			{"len", u64(len(bytes_))},
		)
		return false
	}
	if err := disk_cache_write_atomically(self, name, entry); err != nil {
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"cache entry not stored",
			{"path", path},
			{"error", io_error_string(err)},
		)
		return false
	}
	return true
}

// The counter that keeps the temporary files of one process's threads apart.
@(private = "file")
next_temp: u64 // atomic

// Writes `entry` to a file of this process's, then renames it over
// `name`, so that no reader sees part of it.
@(private = "file")
disk_cache_write_atomically :: proc(self: ^Disk_Cache, name: string, entry: []u8) -> (err: Io_Error) {
	if dir_err := create_dir_all(self.directory); dir_err != nil {
		return dir_err
	}
	// The process ID keeps processes apart and the counter threads; a
	// file left by a process that died is truncated by the next one
	// with its ID.
	temp := support.path_join(
		self.directory,
		fmt.tprintf(".%s.%d.%d.tmp", name, platform.process_id(), sync.atomic_add_explicit(&next_temp, 1, .Relaxed)),
		context.temp_allocator,
	)
	file, written := platform.file_create(temp)
	if written == nil {
		_, written = platform.file_write(file, entry)
		// A failed close is ignored.
		platform.file_close(file)
	}
	if written == nil {
		written = platform.path_rename(temp, support.path_join(self.directory, name, context.temp_allocator))
	}
	if written != nil {
		platform.path_remove(temp)
		return written
	}
	return nil
}

disk_cache_destroy :: proc(self: ^Disk_Cache) {
	delete(self.directory, self.allocator)
	self^ = {}
}

// A file name for the entry of `key`, `<prefix>-<hash>.bin`. Keys that
// share a name replace each other's entry, which a read then misses.
// Returns memory from `allocator`; free it with `delete`.
@(require_results)
entry_name :: proc(prefix: string, key: []u8, allocator := context.allocator) -> string {
	return fmt.aprintf("%s-%016x.bin", prefix, checksum([][]u8{key}), allocator = allocator)
}

// The file system's error, or one this file makes with its own message.
@(private)
Io_Error :: union #shared_nil {
	platform.Error,
	Maybe(Io_Error_Invalid_Data),
}

@(private)
Io_Error_Invalid_Data :: distinct string

// Writes the `error` field of this file's logs: an OS error's text and
// `(os error <code>)`, or the message of one this file made.
@(private = "file")
io_error_format :: proc(b: ^strings.Builder, err: Io_Error) {
	switch e in err {
	case platform.Error:
		support.write_rust_io_error(b, e)
	case Maybe(Io_Error_Invalid_Data):
		message, _ := e.?
		strings.write_string(b, string(message))
	}
}

// `io_error_format` into temp memory, for a log field.
@(private = "file")
io_error_string :: proc(err: Io_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	io_error_format(&b, err)
	return strings.to_string(b)
}

// Reads the file at `path` if it is no larger than `MAX_ENTRY_BYTES`.
// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
read_bounded :: proc(path: string, allocator := context.allocator) -> (entry: []u8, err: Io_Error) {
	file := platform.file_open(path) or_return
	defer platform.file_close(file)
	size := platform.file_size(file) or_return
	len_ := u64(size)
	if len_ > MAX_ENTRY_BYTES {
		return nil, Maybe(Io_Error_Invalid_Data)("larger than the cache's limit")
	}
	read := make([dynamic]u8, 0, int(len_), allocator)
	// A file that grows after the check still reads no more than the limit,
	// and then fails to decode.
	limit := int(MAX_ENTRY_BYTES + 1)
	for len(read) < limit {
		read_err: platform.Error
		if len(read) == cap(read) {
			// A full buffer reads a small probe before it grows.
			probe: [32]u8
			n: int
			n, read_err = platform.file_read(file, probe[:min(len(probe), limit - len(read))])
			append(&read, ..probe[:n])
		} else {
			start := len(read)
			non_zero_resize(&read, min(cap(read), limit))
			n: int
			n, read_err = platform.file_read(file, read[start:])
			non_zero_resize(&read, start + n)
		}
		if read_err == .EOF {
			break
		}
		if read_err != nil {
			delete(read)
			return nil, read_err
		}
	}
	return read[:], nil
}

// The entry of `bytes_` under `key`, if it fits in `MAX_ENTRY_BYTES`.
// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
encode :: proc(key: []u8, bytes_: []u8, allocator := context.allocator) -> (entry: []u8, ok: bool) {
	with_key, key_overflow := intrinsics.overflow_add(HEADER_LEN, len(key))
	if key_overflow {
		return nil, false
	}
	len_, overflow := intrinsics.overflow_add(with_key, len(bytes_))
	if overflow || u64(len_) > MAX_ENTRY_BYTES {
		return nil, false
	}
	key_len := support.try_int_cast(u32, len(key)) or_return
	written := make([dynamic]u8, 0, len_, allocator)
	magic := MAGIC
	append(&written, ..magic[:])
	append_le(&written, u64(FORMAT_VERSION), 4)
	append_le(&written, u64(key_len), 4)
	append_le(&written, u64(len(bytes_)), 8)
	append_le(&written, checksum([][]u8{key, bytes_}), 8)
	append(&written, ..key)
	append(&written, ..bytes_)
	return written[:], true
}

// Appends the low `width` bytes of `value`, little endian.
@(private = "file")
append_le :: proc(entry: ^[dynamic]u8, value: u64, width: int) {
	for i in 0 ..< width {
		append(entry, u8(value >> (8 * uint(i))))
	}
}

// The bytes of `entry`, or what is wrong with it: a header of another
// layout, a length that isn't the entry's, another key, or a checksum that
// doesn't match. The bytes are a part of `entry`.
@(private = "file")
decode :: proc(entry: []u8, key: []u8) -> (bytes_: []u8, problem: Maybe(string)) {
	if len(entry) < HEADER_LEN {
		return nil, "truncated header"
	}
	header := entry[:HEADER_LEN]
	field :: proc(header: []u8, start, len_: int) -> u64 {
		bytes_: [8]u8
		copy(bytes_[:len_], header[start:start + len_])
		return endian.unchecked_get_u64le(bytes_[:])
	}
	magic := MAGIC
	if string(header[:8]) != string(magic[:]) || field(header, 8, 4) != u64(FORMAT_VERSION) {
		return nil, "another format"
	}
	key_len, bytes_len, stored_checksum := int(field(header, 12, 4)), field(header, 16, 8), field(header, 24, 8)
	expected_len := intrinsics.saturating_add(intrinsics.saturating_add(u64(HEADER_LEN), u64(key_len)), bytes_len)
	if expected_len != u64(len(entry)) {
		return nil, "truncated or overlong"
	}
	rest := entry[HEADER_LEN:]
	if key_len > len(rest) {
		return nil, "truncated or overlong"
	}
	stored_key, stored_bytes := rest[:key_len], rest[key_len:]
	if string(stored_key) != string(key) {
		return nil, "another key"
	}
	if checksum([][]u8{stored_key, stored_bytes}) != stored_checksum {
		return nil, "checksum mismatch"
	}
	return stored_bytes, nil
}

// FNV-1a over `parts` and their lengths, a word at a time: it detects any
// change of one word, and costs little next to reading the file. It is not
// cryptographic.
@(private = "file")
checksum :: proc(parts: [][]u8) -> u64 {
	OFFSET_BASIS :: u64(0xcbf2_9ce4_8422_2325)
	PRIME :: u64(0x0000_0100_0000_01b3)
	mix :: #force_inline proc(hash_: ^u64, word: u64) {
		hash_^ = (hash_^ ~ word) * PRIME
	}
	hash_ := OFFSET_BASIS
	for part in parts {
		mix(&hash_, u64(len(part)))
		words := len(part) / 8
		for i in 0 ..< words {
			mix(&hash_, endian.unchecked_get_u64le(part[i * 8:]))
		}
		for b in part[words * 8:] {
			mix(&hash_, u64(b))
		}
	}
	return hash_
}
