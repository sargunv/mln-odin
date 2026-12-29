#+test
#+private file
package mln_engine

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:unicode/utf8"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// The caller releases it.
asset_file_source :: proc() -> ^Asset_File_Source {
	return asset_file_source_create(fixture("storage/assets"), storage_tests_pool())
}

// The data of a response, as text, or its error's reason.
Outcome :: union #no_nil {
	string,
	Reason,
}

// The data of `res`, or its error's reason. Borrowed: valid while `res` is.
outcome :: proc(res: ^Response, loc := #caller_location) -> Outcome {
	#partial switch body in res.body {
	case Response_Body_Data:
		text := string(body.bytes[:])
		assert(utf8.valid_string(text), "the data is UTF-8", loc)
		return text
	case Resource_Error:
		return body.reason
	}
	fmt.panicf("%v", res^, loc = loc)
}

// `outcome(&answer(&fs, resource))`, which copies the data into temp memory.
answer_outcome :: proc(fs: ^Asset_File_Source, resource: ^Resource, loc := #caller_location) -> Outcome {
	res := answer(&fs.file_source, resource)
	defer response_destroy(&res)
	actual := outcome(&res, loc)
	if text, ok := actual.(string); ok {
		return strings.clone(text, context.temp_allocator)
	}
	return actual
}

@(test)
storage__tests__asset_file_source__it_loads_asset_urls :: proc(t: ^testing.T) {
	testkit.begin(t)
	fs := asset_file_source()
	defer support.arc_release(fs)
	for url in ([]string{"asset://empty", "asset:///test"}) {
		resource := resource_style(url, context.temp_allocator)
		testing.expectf(t, file_source_can_request(&fs.file_source, &resource), "%s", url)
	}
	for url in ([]string{"assds://foo", "asset:", "style.json", ""}) {
		resource := resource_style(url, context.temp_allocator)
		testing.expectf(t, !file_source_can_request(&fs.file_source, &resource), "%s", url)
	}
}

// An asset's bytes, or the range of them asked for; or an error.
@(test)
storage__tests__asset_file_source__an_asset_url_answers_with_the_assets_bytes_or_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		url:      string,
		range:    Maybe([2]u64),
		expected: Outcome,
	}
	cases := [20]Case {
		{"asset://empty", nil, ""},
		{"asset://nonempty", nil, "content is here\n"},
		{"asset:///nonempty", nil, "content is here\n"},
		{"asset://./nonempty", nil, "content is here\n"},
		{"asset://%6eonempty", nil, "content is here\n"},
		{"asset://nonempty?v=1#frag", nil, "content is here\n"},
		{"asset://nonempty", [2]u64{4, 12}, "ent is he"},
		{"asset://nonempty", [2]u64{12, 4}, Reason.Other},
		{"asset://does_not_exist", nil, Reason.Not_Found},
		{"asset://directory", nil, Reason.Not_Found},
		{"test://wrong-scheme", nil, Reason.Other},
		{"asset://", nil, Reason.Other},
		{"asset:///", nil, Reason.Other},
		// Paths that try to leave the asset directory, even to a file that exists.
		{"asset://../mbtiles/geography-class-png.mbtiles", nil, Reason.Other},
		{"asset://%2e%2e/mbtiles/geography-class-png.mbtiles", nil, Reason.Other},
		{"asset://directory/../../mbtiles/geography-class-png.mbtiles", nil, Reason.Other},
		{"asset://..%2fmbtiles/geography-class-png.mbtiles", nil, Reason.Other},
		{"asset://..%5cmbtiles%5cgeography-class-png.mbtiles", nil, Reason.Other},
		{"asset://nonempty%00", nil, Reason.Other},
		{"asset://%2fetc/passwd", nil, Reason.Other},
	}
	fs := asset_file_source()
	defer support.arc_release(fs)
	for c in cases {
		resource := resource_make(.Unknown, c.url, context.temp_allocator)
		resource.data_range = c.range
		actual := answer_outcome(fs, &resource)
		testing.expectf(t, c.expected == actual, "%s %v: %v, not %v", c.url, c.range, actual, c.expected)
	}
}

// Nested, percent-encoded, and non-ASCII resource paths (such as Compose
// Multiplatform `composeResources/` and fontstack/sprite URLs) load under
// the asset directory, while an empty or missing root fails.
@(test)
storage__tests__asset_file_source__nested_encoded_resource_paths_load_and_missing_root_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	temp := temp_path("asset-nested")
	defer temp_path_destroy(&temp)
	root := temp.path
	paths := [][2]string {
		{"composeResources/org.maplibre.compose.demoapp.generated.resources/files/styles/colorful.json", "{}"},
		{"glyphs/Noto Sans Regular/0-255.pbf", "glyphs"},
		{"ké 地図/スタイル.json", "unicode"},
	}
	for path in paths {
		rel, body := path[0], path[1]
		full := support.path_join(root, rel, context.temp_allocator)
		made := platform.path_make_directories(full[:strings.last_index_byte(full, '/')])
		testing.expectf(t, made == nil, "%s: %v", full, made)
		written := os.write_entire_file(full, body)
		testing.expectf(t, written == nil, "%s: %v", full, written)
	}

	fs := asset_file_source_create(root, storage_tests_pool())
	defer support.arc_release(fs)
	cases := [][2]string {
		{"asset://composeResources/org.maplibre.compose.demoapp.generated.resources/files/styles/colorful.json", "{}"},
		{"asset://glyphs/Noto%20Sans%20Regular/0-255.pbf", "glyphs"},
		{"asset://k%C3%A9%20%E5%9C%B0%E5%9B%B3/%E3%82%B9%E3%82%BF%E3%82%A4%E3%83%AB.json?v=1", "unicode"},
	}
	for c in cases {
		url, expected := c[0], c[1]
		resource := resource_style(url, context.temp_allocator)
		actual := answer_outcome(fs, &resource)
		testing.expectf(t, actual == Outcome(expected), "%s: %v", url, actual)
	}

	// An empty or nonexistent asset_path does not resolve against `/`.
	empty_root := asset_file_source_create("", storage_tests_pool())
	defer support.arc_release(empty_root)
	{
		resource := resource_style("asset://nonempty", context.temp_allocator)
		testing.expect_value(t, answer_outcome(empty_root, &resource), Outcome(Reason.Not_Found))
	}
	existing := support.path_join(root, "glyphs/Noto Sans Regular/0-255.pbf", context.temp_allocator)
	encoded, _ := strings.replace_all(existing, " ", "%20", context.temp_allocator)
	url := strings.concatenate({"asset://", encoded}, context.temp_allocator)
	{
		resource := resource_style(url, context.temp_allocator)
		_, is_err := answer_outcome(empty_root, &resource).(Reason)
		testing.expectf(t, is_err, "%s", url)
	}

	no_such_dir := support.path_join(root, "no_such_dir", context.temp_allocator)
	missing_root := asset_file_source_create(no_such_dir, storage_tests_pool())
	defer support.arc_release(missing_root)
	{
		resource := resource_style("asset://style.json", context.temp_allocator)
		testing.expect_value(t, answer_outcome(missing_root, &resource), Outcome(Reason.Not_Found))
	}
}

// A symlink staying within the asset directory loads; one pointing outside it
// is rejected.
@(test)
storage__tests__asset_file_source__symlinks_stay_confined_to_the_asset_directory :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_ok :: proc(t: ^testing.T, err: os.Error, loc := #caller_location) {
		testing.expectf(t, err == nil, "%v", err, loc = loc)
	}
	temp := temp_path("asset-symlinks")
	defer temp_path_destroy(&temp)
	base := temp.path
	root := support.path_join(base, "assets", context.temp_allocator)
	expect_ok(t, platform.path_make_directories(root))
	inside := support.path_join(root, "inside.txt", context.temp_allocator)
	outside := support.path_join(base, "secret.txt", context.temp_allocator)
	expect_ok(t, os.write_entire_file(inside, "inside"))
	expect_ok(t, os.write_entire_file(outside, "secret"))
	expect_ok(t, testkit.symlink("inside.txt", support.path_join(root, "ok_link", context.temp_allocator)))
	expect_ok(t, testkit.symlink(outside, support.path_join(root, "escape_link", context.temp_allocator)))

	fs := asset_file_source_create(root, storage_tests_pool())
	defer support.arc_release(fs)
	ok_link := resource_style("asset://ok_link", context.temp_allocator)
	testing.expect_value(t, answer_outcome(fs, &ok_link), Outcome("inside"))
	escape_link := resource_style("asset://escape_link", context.temp_allocator)
	testing.expect_value(t, answer_outcome(fs, &escape_link), Outcome(Reason.Other))
}

// A symlink into a directory whose name only starts with the asset directory's
// is rejected: paths compare by whole components.
@(test)
port__storage__asset_file_source__a_symlink_to_a_sibling_with_the_same_prefix_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	temp := temp_path("asset-sibling")
	defer temp_path_destroy(&temp)
	root := support.path_join(temp.path, "assets", context.temp_allocator)
	sibling := support.path_join(temp.path, "assets-private", context.temp_allocator)
	secret := support.path_join(sibling, "secret.txt", context.temp_allocator)
	testing.expect(t, platform.path_make_directories(root) == nil)
	testing.expect(t, platform.path_make_directories(sibling) == nil)
	testing.expect(t, os.write_entire_file(secret, "secret") == nil)
	testing.expect(t, testkit.symlink(secret, support.path_join(root, "link", context.temp_allocator)) == nil)

	fs := asset_file_source_create(root, storage_tests_pool())
	defer support.arc_release(fs)
	resource := resource_style("asset://link", context.temp_allocator)
	testing.expect_value(t, answer_outcome(fs, &resource), Outcome(Reason.Other))
}

@(test)
storage__tests__asset_file_source__android_asset_name_maps_paths_under_app_assets_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		name, ok := android_asset_name("/android_asset", "composeResources/files/style.json", context.temp_allocator)
		testing.expect(t, ok)
		testing.expect_value(t, string(name[:]), "composeResources/files/style.json")
	}
	{
		name, ok := android_asset_name("/android_asset/maps/", "style.json", context.temp_allocator)
		testing.expect(t, ok)
		testing.expect_value(t, string(name[:]), "maps/style.json")
	}
	{
		_, ok := android_asset_name("/data/user/0/app/files", "style.json", context.temp_allocator)
		testing.expect(t, !ok)
	}
}

responses_destroy :: proc(self: ^[dynamic]Response) {
	support.destroy_all(self[:], response_destroy)
	delete(self^)
	self^ = nil
}

// A chain of requests for an asset, each made by the answer to the one
// before, on the thread that answered it.
Chain :: struct {
	using arc:     support.Arc,
	fs:            ^Asset_File_Source, // Strong.
	left_mutex:    sync.Mutex,
	left:          u32, // guarded by left_mutex
	request_mutex: sync.Mutex,
	request:       Maybe(Request), // guarded by request_mutex. Owned.
	done:          support.Sender([dynamic]Response), // Owned.
	wrong_mutex:   sync.Mutex,
	wrong:         [dynamic]Response, // guarded by wrong_mutex. Owned.
}

// For the last `arc_release`.
chain_destroy :: proc(self: ^Chain) {
	support.arc_release(self.fs)
	if request, ok := self.request.?; ok {
		request_destroy(&request)
	}
	support.sender_destroy(&self.done)
	responses_destroy(&self.wrong)
}

chain_request :: proc(self: ^Chain) {
	allocator := self.arc.allocator
	this := support.arc_clone(self)
	// Held while the request starts, so that its answer's next request
	// takes its place only after it is stored.
	sync.guard(&self.request_mutex)
	resource := resource_make(.Unknown, "asset://nonempty", allocator)
	defer resource_destroy(&resource)
	request := file_source_ext_request(
		&self.fs.file_source,
		&resource,
		support.closure_create(
			this,
			proc(env: rawptr, response: Response) {
				// The next request drops this one, whose callback holds `env`.
				this := (^^Chain)(env)^
				res := response
				if data := response_data(&res); data == nil || string(data.bytes[:]) != "content is here\n" {
					sync.guard(&this.wrong_mutex)
					append(&this.wrong, res)
				} else {
					response_destroy(&res)
				}
				sync.mutex_lock(&this.left_mutex)
				this.left -= 1
				if this.left == 0 {
					sync.mutex_lock(&this.wrong_mutex)
					wrong := take_all(&this.wrong)
					sync.mutex_unlock(&this.wrong_mutex)
					support.sender_send(this.done, wrong)
					sync.mutex_unlock(&this.left_mutex)
				} else {
					sync.mutex_unlock(&this.left_mutex)
					chain_request(this)
				}
			},
			proc(env: ^^Chain) {
				support.arc_release(env^)
			},
			allocator,
		),
		allocator,
	)
	old := self.request
	self.request = request
	if old_request, ok := old.?; ok {
		request_destroy(&old_request)
	}
}

@(test)
storage__tests__asset_file_source__requests_from_many_threads_and_from_answers_are_all_answered :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fs := asset_file_source()
	defer support.arc_release(fs)
	done, finished := support.channel_make([dynamic]Response, responses_destroy)
	defer support.receiver_destroy(&finished)
	defer support.sender_destroy(&done)
	chains: [8]^Chain
	for &chain in chains {
		chain = support.arc_create(
			Chain {
				fs = support.arc_clone(fs),
				left = 50,
				done = support.sender_clone(done),
				wrong = make([dynamic]Response),
			},
			chain_destroy,
		)
	}
	defer for chain in chains {
		support.arc_release(chain)
	}
	threads: [8]^thread.Thread
	for chain, i in chains {
		threads[i] = thread.create_and_start_with_poly_data(chain, chain_request, init_context = context)
	}
	for thread_ in threads {
		thread.join(thread_)
		thread.destroy(thread_)
	}
	for _ in chains {
		wrong, ok := support.receiver_recv(finished)
		defer responses_destroy(&wrong)
		testing.expect(t, ok)
		testing.expectf(t, len(wrong) == 0, "%v", wrong)
	}
	for chain in chains {
		sync.mutex_lock(&chain.request_mutex)
		request := chain.request
		chain.request = nil
		sync.mutex_unlock(&chain.request_mutex)
		if request_, ok := request.?; ok {
			request_destroy(&request_)
		}
	}
}
