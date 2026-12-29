#+test
#+private file
package mln_gfx

import "core:encoding/endian"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// The directory lives until the test ends, when testkit removes it; the test
// destroys the cache.
cache :: proc(t: ^testing.T) -> (dir: string, cache: Disk_Cache) {
	dir = testkit.temp_dir(t)
	path, _ := os.join_path({dir, "nested", "cache"}, context.allocator)
	cache = disk_cache_at(path)
	return
}

bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

// Ends the test on an error.
expect_no_os_error :: proc(t: ^testing.T, err: os.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, os.error_string(err), loc)
	}
}

entries_contain :: proc(entries: [][]u8, bytes_: []u8) -> bool {
	for entry in entries {
		if slice.equal(entry, bytes_) {
			return true
		}
	}
	return false
}

@(test)
disk_cache__tests__stored_entries_load_under_their_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	odd: [8 * 3 + 5]u8
	slice.fill(odd[:], 7)
	Case :: struct {
		name:  string,
		key:   []u8,
		bytes: []u8,
	}
	cases := [?]Case {
		{"a.bin", bytes_of("key"), bytes_of("some bytes")},
		{"empty.bin", bytes_of(""), bytes_of("")},
		{"odd.bin", bytes_of("k"), odd[:]},
	}
	for c_ in cases {
		testing.expectf(t, disk_cache_store(&cache, c_.name, c_.key, c_.bytes), "%s", c_.name)
		loaded, ok := disk_cache_load(&cache, c_.name, c_.key)
		testing.expectf(t, ok && slice.equal(loaded, c_.bytes), "%s", c_.name)
		delete(loaded, context.allocator)
	}
}

@(test)
disk_cache__tests__a_store_replaces_the_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	testing.expect(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("old")))
	testing.expect(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("new and longer")))
	loaded, ok := disk_cache_load(&cache, "a.bin", bytes_of("key"))
	defer delete(loaded, context.allocator)
	testing.expect(t, ok && string(loaded) == "new and longer")
}

@(test)
disk_cache__tests__missing_entries_and_other_keys_miss :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	loaded, ok := disk_cache_load(&cache, "a.bin", bytes_of("key"))
	testing.expect(t, !ok)
	delete(loaded, context.allocator)
	testing.expect(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("bytes")))
	loaded, ok = disk_cache_load(&cache, "a.bin", bytes_of("another key"))
	testing.expect(t, !ok)
	delete(loaded, context.allocator)
	loaded, ok = disk_cache_load(&cache, "a.bin", bytes_of("ke"))
	testing.expect(t, !ok)
	delete(loaded, context.allocator)
}

@(test)
disk_cache__tests__damaged_entries_miss_and_are_replaced :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	testing.expect(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("the bytes of the entry")))
	path, _ := os.join_path({cache.directory, "a.bin"}, context.allocator)
	defer delete(path)
	whole, read_err := os.read_entire_file(path, context.allocator)
	expect_no_os_error(t, read_err)
	defer delete(whole)
	flipped := slice.clone(whole)
	defer delete(flipped)
	flipped[len(flipped) - 1] ~= 1
	bad_magic := slice.clone(whole)
	defer delete(bad_magic)
	bad_magic[0] ~= 1
	bad_version := slice.clone(whole)
	defer delete(bad_version)
	bad_version[8] ~= 1
	huge_key := slice.clone(whole)
	defer delete(huge_key)
	endian.put_u32(huge_key[12:16], .Little, max(u32))
	extended := slice.clone_to_dynamic(whole)
	defer delete(extended)
	append(&extended, 0)
	Case :: struct {
		name:     string,
		contents: []u8,
	}
	cases := [?]Case {
		{"empty", {}},
		{"truncated header", whole[:HEADER_LEN - 1]},
		{"truncated bytes", whole[:len(whole) - 1]},
		{"extended", extended[:]},
		{"flipped bit", flipped},
		{"bad magic", bad_magic},
		{"bad version", bad_version},
		{"huge key length", huge_key},
	}
	for c_ in cases {
		expect_no_os_error(t, os.write_entire_file(path, c_.contents))
		loaded, ok := disk_cache_load(&cache, "a.bin", bytes_of("key"))
		testing.expectf(t, !ok, "%s", c_.name)
		delete(loaded, context.allocator)
		testing.expectf(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("fresh")), "%s", c_.name)
		loaded, ok = disk_cache_load(&cache, "a.bin", bytes_of("key"))
		testing.expectf(t, ok && string(loaded) == "fresh", "%s", c_.name)
		delete(loaded, context.allocator)
	}
}

@(test)
disk_cache__tests__oversized_entries_are_neither_stored_nor_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	too_large := make([]u8, int(MAX_ENTRY_BYTES))
	defer delete(too_large)
	testing.expect(t, !disk_cache_store(&cache, "a.bin", bytes_of("key"), too_large))
	loaded, ok := disk_cache_load(&cache, "a.bin", bytes_of("key"))
	testing.expect(t, !ok)
	delete(loaded, context.allocator)

	expect_no_os_error(t, platform.path_make_directories(cache.directory))
	b_path, _ := os.join_path({cache.directory, "b.bin"}, context.allocator)
	defer delete(b_path)
	file, create_err := os.create(b_path)
	expect_no_os_error(t, create_err)
	defer os.close(file)
	expect_no_os_error(t, os.truncate(file, i64(MAX_ENTRY_BYTES + 1)))
	loaded, ok = disk_cache_load(&cache, "b.bin", bytes_of("key"))
	testing.expect(t, !ok)
	delete(loaded, context.allocator)
}

@(test)
disk_cache__tests__stores_leave_no_temporary_files :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	testing.expect(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("one")))
	testing.expect(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("two")))
	infos, err := os.read_all_directory_by_path(cache.directory, context.allocator)
	expect_no_os_error(t, err)
	defer os.file_info_slice_delete(infos, context.allocator)
	names := make([dynamic]string, context.temp_allocator)
	for info in infos {
		append(&names, info.name)
	}
	testing.expect(t, slice.equal(names[:], []string{"a.bin"}))
}

@(test)
disk_cache__tests__a_store_that_fails_keeps_the_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	testing.expect(t, disk_cache_store(&cache, "a.bin", bytes_of("key"), bytes_of("kept")))
	// A cache whose directory is a file, which can't be made.
	blocked_path, _ := os.join_path({cache.directory, "a.bin"}, context.allocator)
	blocked := disk_cache_at(blocked_path)
	defer disk_cache_destroy(&blocked)
	testing.expect(t, !disk_cache_store(&blocked, "b.bin", bytes_of("key"), bytes_of("lost")))
	loaded, ok := disk_cache_load(&cache, "a.bin", bytes_of("key"))
	defer delete(loaded, context.allocator)
	testing.expect(t, ok && string(loaded) == "kept")
}

Writer :: struct {
	cache: ^Disk_Cache,
	bytes: []u8,
}

Reader :: struct {
	cache:   ^Disk_Cache,
	entries: [][]u8,
	// Loads that were not one of `entries`, which the test checks on its own
	// thread.
	strays:  int, // atomic
}

@(test)
disk_cache__tests__concurrent_writers_and_readers_see_whole_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, cache := cache(t)
	defer disk_cache_destroy(&cache)
	entries: [4][]u8
	for &bytes_, i in entries {
		bytes_ = make([]u8, 4096 + i)
		slice.fill(bytes_, u8(i))
	}
	defer for bytes_ in entries {
		delete(bytes_)
	}
	writers: [len(entries)]Writer
	readers: [2]Reader
	threads := make([dynamic]^thread.Thread, context.temp_allocator)
	for bytes_, i in entries {
		writers[i] = {&cache, bytes_}
		append(
			&threads,
			thread.create_and_start_with_poly_data(
				&writers[i],
				proc(w: ^Writer) {
					for _ in 0 ..< 50 {
						// A platform may refuse a rename while another is
						// under way; a refused store leaves the entry whole.
						disk_cache_store(w.cache, "shared.bin", bytes_of("key"), w.bytes)
					}
				},
			),
		)
	}
	for &r in readers {
		r = {
			cache   = &cache,
			entries = entries[:],
		}
		append(&threads, thread.create_and_start_with_poly_data(&r, proc(r: ^Reader) {
				for _ in 0 ..< 200 {
					if bytes_, ok := disk_cache_load(r.cache, "shared.bin", bytes_of("key")); ok {
						if !entries_contain(r.entries, bytes_) {
							sync.atomic_add_explicit(&r.strays, 1, .Relaxed)
						}
						delete(bytes_, context.allocator)
					}
				}
			}))
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	for &r in readers {
		testing.expect_value(t, sync.atomic_load_explicit(&r.strays, .Relaxed), 0)
	}
	last, ok := disk_cache_load(&cache, "shared.bin", bytes_of("key"))
	defer delete(last, context.allocator)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, entries_contain(entries[:], last))
}

@(test)
disk_cache__tests__entry_names_depend_on_the_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		entry_name("p", bytes_of("key"), context.temp_allocator),
		entry_name("p", bytes_of("key"), context.temp_allocator),
	)
	testing.expect(
		t,
		entry_name("p", bytes_of("key"), context.temp_allocator) !=
		entry_name("p", bytes_of("kez"), context.temp_allocator),
	)
	testing.expect(t, strings.has_prefix(entry_name("p", bytes_of("key"), context.temp_allocator), "p-"))
}

@(test)
disk_cache__tests__the_directory_follows_set_directory :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	fallback := testkit.temp_dir(t)
	set_fallback_directory(fallback)
	// Explicit `set_directory` always wins over fallback and default.
	set_directory(dir)
	chosen, chosen_ok := directory(context.temp_allocator)
	testing.expect(t, chosen_ok && chosen == dir)
	sub := support.path_join(dir, "sub", context.temp_allocator)
	opened, opened_ok := disk_cache_open("sub")
	testing.expect(t, opened_ok && opened.directory == sub)
	disk_cache_destroy(&opened)
	set_directory(nil)
	_, off_ok := directory(context.temp_allocator)
	testing.expect(t, !off_ok)
	none, none_ok := disk_cache_open("sub")
	testing.expect(t, !none_ok)
	disk_cache_destroy(&none)
	// With no explicit choice, fallback applies whenever the platform has no default.
	directory_lock := &process_directory
	sync.mutex_lock(&directory_lock.mutex)
	previous := directory_lock.state.chosen
	directory_lock.state.chosen = Directory_Default{}
	sync.mutex_unlock(&directory_lock.mutex)
	directory_destroy(&previous, support.process_allocator())
	expected, expected_ok := default_directory(context.temp_allocator)
	if !expected_ok {
		expected, expected_ok = fallback, true
	}
	got, got_ok := directory(context.temp_allocator)
	testing.expect(t, got_ok == expected_ok && got == expected)
	set_fallback_directory(nil)
}

@(test)
port__disk_cache__every_io_error_differs_from_success :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, Io_Error(os.Error(nil)) == nil)
	testing.expect(t, Io_Error(os.Error(os.General_Error.Exist)) != nil)
	testing.expect(t, Io_Error(Maybe(Io_Error_Invalid_Data)("")) != nil)
}
