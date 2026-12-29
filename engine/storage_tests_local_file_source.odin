#+test
#+private file
package mln_engine

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// A `file://` URL for `path`, percent-encoding everything but unreserved
// characters, '/' and ':'. In temp memory.
file_url :: proc(path: string) -> string {
	HEX := "0123456789ABCDEF"
	encoded := strings.builder_make(context.temp_allocator)
	for i in 0 ..< len(path) {
		switch byte_ := path[i]; byte_ {
		case '0' ..= '9', 'A' ..= 'Z', 'a' ..= 'z', '-', '.', '_', '~', '/', ':':
			strings.write_byte(&encoded, byte_)
		case:
			strings.write_byte(&encoded, '%')
			strings.write_byte(&encoded, HEX[byte_ >> 4])
			strings.write_byte(&encoded, HEX[byte_ & 0xF])
		}
	}

	encoded_path := strings.to_string(encoded)
	slash := "" if strings.has_prefix(encoded_path, "/") else "/"
	return strings.concatenate({FILE_PROTOCOL, slash, encoded_path}, context.temp_allocator)
}

// In temp memory.
assets :: proc() -> string {
	return fixture("storage/assets")
}

// The `file://` URL of the asset fixture `file_name`. In temp memory.
asset_url :: proc(file_name: string) -> string {
	return file_url(strings.concatenate({assets(), "/", file_name}, context.temp_allocator))
}

// The caller releases it.
local_file_source :: proc() -> ^Local_File_Source {
	return local_file_source_create(storage_tests_pool())
}

// The data of a response, as text, or its error.
Outcome :: union #no_nil {
	string,
	Outcome_Error,
}

Outcome_Error :: struct {
	reason:  Reason,
	message: string,
}

// The data of `res`, or its error's reason and message. Borrowed: valid while
// `res` is.
outcome :: proc(res: ^Response, loc := #caller_location) -> Outcome {
	#partial switch body in res.body {
	case Response_Body_Data:
		return string(body.bytes[:])
	case Resource_Error:
		return Outcome_Error{body.reason, body.message}
	}
	fmt.panicf("%v", res^, loc = loc)
}

@(test)
storage__tests__local_file_source__it_loads_file_urls :: proc(t: ^testing.T) {
	testkit.begin(t)
	fs := local_file_source()
	defer support.arc_release(fs)
	for url in ([]string{"file://empty", "file:///test"}) {
		resource := resource_style(url, context.temp_allocator)
		testing.expectf(t, file_source_can_request(&fs.file_source, &resource), "%s", url)
	}
	for url in ([]string{"flie://foo", "file:", "style.json", ""}) {
		resource := resource_style(url, context.temp_allocator)
		testing.expectf(t, !file_source_can_request(&fs.file_source, &resource), "%s", url)
	}
}

// A file's bytes, or the range of them asked for, or an error that says
// why there are none.
@(test)
storage__tests__local_file_source__a_file_url_answers_with_the_files_bytes_or_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		url:      string,
		range:    Maybe([2]u64),
		// The data, or the error's reason and the start of its message.
		expected: Outcome,
	}
	content :: "content is here\n"
	directory := asset_url("directory")
	missing := asset_url("does_not_exist")
	percent_encoded := strings.concatenate({asset_url(""), "%6eonempty"}, context.temp_allocator)
	// PATH_MAX on Linux.
	too_long := asset_url(strings.repeat("x", 4096 - len(asset_url("")), context.temp_allocator))
	// A path that isn't UTF-8 isn't found, and on Windows is none.
	invalid_utf8 := "file:///C:/%FF.json"
	no_path: Reason = .Other when ODIN_OS == .Windows else .Not_Found
	cases := [13]Case {
		{asset_url("empty"), nil, ""},
		{asset_url("nonempty"), nil, content},
		{percent_encoded, nil, content},
		{asset_url("nonempty"), [2]u64{4, 12}, "ent is he"},
		// A range that runs past the end is the bytes up to the end.
		{asset_url("nonempty"), [2]u64{12, 20}, "ere\n"},
		{asset_url("nonempty"), [2]u64{4, max(u64)}, "ent is here\n"},
		// One that starts at or past the end, or ends before it starts,
		// fails.
		{asset_url("nonempty"), [2]u64{16, 20}, Outcome_Error{.Other, "Cannot read file "}},
		{asset_url("nonempty"), [2]u64{12, 4}, Outcome_Error{.Other, "Cannot read file "}},
		{missing, nil, Outcome_Error{.Not_Found, "Cannot find file "}},
		{directory, nil, Outcome_Error{.Not_Found, "Cannot read directory "}},
		{"test://wrong-scheme", nil, Outcome_Error{.Other, "Invalid file URL"}},
		{too_long, nil, Outcome_Error{.Other, ""}},
		{invalid_utf8, nil, Outcome_Error{no_path, ""}},
	}
	fs := local_file_source()
	defer support.arc_release(fs)
	for c in cases {
		resource := resource_make(.Unknown, c.url, context.temp_allocator)
		resource.data_range = c.range
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		switch actual in outcome(&res) {
		case string:
			testing.expectf(t, c.expected == Outcome(actual), "%s %v: %q, not %v", c.url, c.range, actual, c.expected)
		case Outcome_Error:
			expected, is_error := c.expected.(Outcome_Error)
			if !testing.expectf(t, is_error, "%s %v: %v, not %v", c.url, c.range, actual, c.expected) {
				continue
			}
			testing.expectf(t, expected.reason == actual.reason, "%s %v: %v", c.url, c.range, actual.reason)
			testing.expectf(
				t,
				strings.has_prefix(actual.message, expected.message),
				"%s %v: %s",
				c.url,
				c.range,
				actual.message,
			)
		}
	}
	resource := resource_make(.Unknown, missing, context.temp_allocator)
	res := answer(&fs.file_source, &resource)
	defer response_destroy(&res)
	error := response_error_ref(&res)
	if testing.expect(t, error != nil) {
		testing.expect(t, strings.has_suffix(error.message, "does_not_exist"))
	}
}

@(test)
storage__tests__local_file_source__a_path_of_any_script_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	temp := temp_path("non-ascii")
	defer temp_path_destroy(&temp)
	directory := support.path_join(temp.path, "ké 地図", context.temp_allocator)
	made := platform.path_make_directories(directory)
	testing.expect(t, made == nil)
	file := support.path_join(directory, "スタイル.json", context.temp_allocator)
	written := os.write_entire_file(file, "content is here\n")
	testing.expect(t, written == nil)

	fs := local_file_source()
	defer support.arc_release(fs)
	resource := resource_style(file_url(file), context.temp_allocator)
	res := answer(&fs.file_source, &resource)
	defer response_destroy(&res)
	testing.expect_value(t, outcome(&res), Outcome("content is here\n"))
}

// A path that holds a NUL is an error, and doesn't open the file that a C
// string of it names; an empty path isn't found.
@(test)
port__storage__local_file_source__a_nul_ends_no_path_and_an_empty_path_is_not_found :: proc(t: ^testing.T) {
	testkit.begin(t)
	fs := local_file_source()
	defer support.arc_release(fs)
	{
		url := strings.concatenate({asset_url("nonempty"), "%00.json"}, context.temp_allocator)
		resource := resource_make(.Unknown, url, context.temp_allocator)
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		error, is_error := outcome(&res).(Outcome_Error)
		testing.expect(t, is_error)
		testing.expect_value(t, error.reason, Reason.Other)
		testing.expect(
			t,
			strings.has_suffix(error.message, ": file name contained an unexpected NUL byte"),
			error.message,
		)
	}
	{
		resource := resource_make(.Unknown, "file://", context.temp_allocator)
		res := answer(&fs.file_source, &resource)
		defer response_destroy(&res)
		testing.expect_value(t, outcome(&res), Outcome(Outcome_Error{.Not_Found, "Cannot find file "}))
	}
}

// A ranged read tells the file's size, one past the end included, and an
// error's message is checked to the last word.
@(test)
port__storage__local_file_source__sizes_and_messages_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		source:     ^File_Source,
		url:        string,
		range:      Maybe([2]u64),
		total_size: Maybe(u64),
		reason:     Reason,
		message:    string, // "" for data.
	}
	files := local_file_source()
	defer support.arc_release(files)
	asset_files := asset_file_source_create(assets(), storage_tests_pool())
	defer support.arc_release(asset_files)
	no_assets := asset_file_source_create("/no such directory", storage_tests_pool())
	defer support.arc_release(no_assets)
	local, asset := &files.file_source, &asset_files.file_source
	file := strings.concatenate({assets(), "/nonempty"}, context.temp_allocator)
	when ODIN_OS == .Windows {
		// What is below a file is a path that isn't found.
		below := Reason.Not_Found
		below_file := fmt.tprintf("Cannot find file %s/x", file)
		below_asset := "Cannot find asset nonempty/x: " + testkit.MISSING_DIRECTORY_TEXT
		invalid, invalid_message := Reason.Other, "Invalid UTF-8 in path"
	} else {
		below := Reason.Other
		below_file := fmt.tprintf("Cannot read file %s/x: Not a directory (os error 20)", file)
		below_asset := "Cannot find asset nonempty/x: Not a directory (os error 20)"
		invalid, invalid_message := Reason.Not_Found, "Cannot find file /no\ufffdsuch"
	}
	cases := []Case {
		{local, asset_url("nonempty"), nil, nil, .Other, ""},
		{local, asset_url("nonempty"), [2]u64{4, 12}, 16, .Other, ""},
		{local, asset_url("nonempty"), [2]u64{4, max(u64)}, 16, .Other, ""},
		{
			local,
			asset_url("nonempty"),
			[2]u64{16, 20},
			16,
			.Other,
			fmt.tprintf("Cannot read file %s: the range 16-20 starts past the end, 16 bytes", file),
		},
		{
			local,
			asset_url("nonempty"),
			[2]u64{12, 4},
			nil,
			.Other,
			fmt.tprintf("Cannot read file %s: the range 12-4 is inverted", file),
		},
		{local, asset_url("nonempty/x"), nil, nil, below, below_file},
		{local, "file:///no%ffsuch", nil, nil, invalid, invalid_message},
		{asset, "asset://nonempty", [2]u64{4, 12}, 16, .Other, ""},
		{asset, "asset://nonempty#frag", nil, nil, .Other, ""},
		{
			asset,
			"asset://nonempty",
			[2]u64{16, 20},
			16,
			.Other,
			"Cannot read asset nonempty: the range 16-20 starts past the end, 16 bytes",
		},
		{asset, "asset://directory/", nil, nil, .Not_Found, "Cannot read directory directory"},
		{
			asset,
			"asset://no/.//such",
			nil,
			nil,
			.Not_Found,
			"Cannot find asset no/such: " + testkit.MISSING_DIRECTORY_TEXT,
		},
		{asset, "asset://nonempty/x", nil, nil, below, below_asset},
		{asset, "asset://a/../nonempty", nil, nil, .Other, "Asset URL leaves the asset directory"},
		{asset, "asset://nonempty%00", nil, nil, .Other, "Asset URL leaves the asset directory"},
		{asset, "test://a", nil, nil, .Other, "Invalid asset URL"},
		{
			&no_assets.file_source,
			"asset://nonempty",
			nil,
			nil,
			.Not_Found,
			"Cannot open asset directory /no such directory: " + testkit.MISSING_FILE_TEXT,
		},
	}
	for c in cases {
		resource := resource_make(.Unknown, c.url, context.temp_allocator)
		resource.data_range = c.range
		res := answer(c.source, &resource)
		defer response_destroy(&res)
		testing.expectf(t, res.total_size == c.total_size, "%s %v: %v", c.url, c.range, res.total_size)
		error := response_error_ref(&res)
		if c.message == "" {
			testing.expectf(t, error == nil, "%s %v: %v", c.url, c.range, res)
		} else if testing.expectf(t, error != nil, "%s %v: %v", c.url, c.range, res) {
			testing.expectf(t, error.reason == c.reason, "%s %v: %v", c.url, c.range, error.reason)
			testing.expectf(t, error.message == c.message, "%s, not %s", error.message, c.message)
		}
	}
}

// For the local, asset and mbtiles file sources: a load whose requester
// cancelled before the pool ran it, and one the pool drops unrun, answer
// nothing, and both let go of the responder, which releases the callback.
@(test)
port__storage__local_file_source__cancelled_and_unrun_loads_drop_their_responder :: proc(t: ^testing.T) {
	testkit.begin(t)
	Counts :: struct {
		answered: int,
		dropped:  int,
	}
	request_ :: proc(source: ^File_Source, url: string, counts: ^Counts) -> Request {
		resource := resource_make(.Unknown, url, context.temp_allocator)
		return file_source_ext_request(
			source,
			&resource,
			support.closure_create(counts, proc(env: rawptr, response: Response) {
					response := response
					response_destroy(&response)
					(^^Counts)(env)^.answered += 1
				}, proc(env: ^^Counts) {
					env^.dropped += 1
				}),
		)
	}
	// Takes ownership of `source`, a strong reference, which holds the only
	// other handle to `pool`, and of `pool`.
	check :: proc(t: ^testing.T, source: ^File_Source, pool: Pool, url: string) {
		pool := pool
		cancelled: Counts
		request := request_(source, url, &cancelled)
		request_destroy(&request)
		pool_run_all(&pool)
		testing.expectf(t, cancelled == Counts{answered = 0, dropped = 1}, "%s: %v", url, cancelled)

		unrun: Counts
		request = request_(source, url, &unrun)
		defer request_destroy(&request)
		file_source_release(source)
		pool_destroy(&pool)
		testing.expectf(t, unrun == Counts{answered = 0, dropped = 1}, "%s: %v", url, unrun)
	}
	{
		pool := pool_local()
		source := local_file_source_create(pool_clone(&pool))
		check(t, &source.file_source, pool, asset_url("nonempty"))
	}
	{
		pool := pool_local()
		source := asset_file_source_create(assets(), pool_clone(&pool))
		check(t, &source.file_source, pool, "asset://nonempty")
	}
	when HAS_CACHE_DATABASE {
		pool := pool_local()
		source := mb_tiles_file_source_create(pool_clone(&pool))
		check(t, &source.file_source, pool, "mbtiles:///archive.mbtiles")
	}
}
