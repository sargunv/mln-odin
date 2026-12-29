#+test
#+private file
package mln_tools_render_test

import "core:os"
import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

expect_url_path :: proc(t: ^testing.T, url, expected: string, loc := #caller_location) {
	path, ok := url_path(url, context.temp_allocator)
	testing.expectf(t, ok, "%s names no file", url, loc = loc)
	testing.expect_value(t, path, expected, loc = loc)
}

@(test)
file_source__tests__urls_name_files_of_the_assets :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_url_path(t, "local://glyphs/Noto%20Sans%20Regular/0-255.pbf", "glyphs/Noto Sans Regular/0-255.pbf")
	expect_url_path(t, "http://localhost:2900/tiles/0-0-0.mvt", "tiles/0-0-0.mvt")
	expect_url_path(t, "local://glyphs/NotoCJK/0-255.pbf?ignore=x#y", "glyphs/NotoCJK/0-255.pbf")
	expect_url_path(
		t,
		"https://demotiles.maplibre.org/debug-tiles/number/3.png",
		"demotiles.maplibre.org/debug-tiles/number/3.png",
	)
	expect_url_path(t, "http://localhost:2901/nepal/13-1-2.mvt", "localhost/nepal/13-1-2.mvt")
	_, relative := url_path("./image/marker.png", context.temp_allocator)
	testing.expect(t, !relative)
	_, empty := url_path("local://", context.temp_allocator)
	testing.expect(t, !empty)
}

@(test)
file_source__tests__a_missing_sparse_tile_has_no_content :: proc(t: ^testing.T) {
	testkit.begin(t)
	sparse_tile := mln_engine.resource_image("local://tiles/sparse204/1-0-0.png")
	defer mln_engine.resource_destroy(&sparse_tile)
	sparse := response({}, &sparse_tile)
	defer mln_engine.response_destroy(&sparse)
	testing.expect(t, mln_engine.response_is_no_content(&sparse) && !mln_engine.response_is_error(&sparse))
	missing_tile := mln_engine.resource_image("local://tiles/sparse204/2-0-0.png")
	defer mln_engine.resource_destroy(&missing_tile)
	missing := response({}, &missing_tile)
	defer mln_engine.response_destroy(&missing)
	error := mln_engine.response_error_ref(&missing)
	if !testing.expect(t, error != nil) {
		return
	}
	testing.expect_value(t, error.reason, mln_engine.Reason.Not_Found)
}

@(test)
file_source__tests__the_first_directory_with_the_file_wins :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second := testkit.temp_dir(t), testkit.temp_dir(t)
	first_a := support.path_join(first, "a.json", context.temp_allocator)
	second_a := support.path_join(second, "a.json", context.temp_allocator)
	second_b := support.path_join(second, "b.json", context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(second_a, "second"), nil)
	testing.expect_value(t, os.write_entire_file(second_b, "second"), nil)
	testing.expect_value(t, os.write_entire_file(first_a, "first"), nil)
	dirs := []string{first, second}
	a, a_found := asset_path(dirs, "local://a.json", context.temp_allocator)
	testing.expect(t, a_found)
	testing.expect_value(t, a, first_a)
	b, b_found := asset_path(dirs, "local://b.json", context.temp_allocator)
	testing.expect(t, b_found)
	testing.expect_value(t, b, second_b)
	_, c_found := asset_path(dirs, "local://c.json", context.temp_allocator)
	testing.expect(t, !c_found)
}

// The drops that answer or cancel a request, of the asset file source and of
// the video player.

// What the requests of a test answered with.
Received :: struct {
	count:     int,
	not_found: int,
	text:      [dynamic]u8, // Owned.
}

receive :: proc(env: rawptr, answer: mln_engine.Response) {
	received := (^Received)(env)
	answer := answer
	defer mln_engine.response_destroy(&answer)
	received.count += 1
	if error := mln_engine.response_error_ref(&answer); error != nil && error.reason == .Not_Found {
		received.not_found += 1
	}
	if data := mln_engine.response_data(&answer); data != nil {
		append(&received.text, ..data.bytes[:])
	}
}

// The assets of `dir`, whose loads run as `pool` runs its tasks.
assets_of :: proc(dir: string, pool: ^mln_engine.Pool) -> ^Asset_File_Source {
	dirs := make([dynamic]string)
	append(&dirs, strings.clone(dir))
	return asset_file_source_create(dirs, mln_engine.pool_clone(pool))
}

@(test)
port__file_source__a_load_answers_unless_it_was_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	path := support.path_join(dir, "a.json", context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(path, "text"), nil)
	pool := mln_engine.pool_local()
	defer mln_engine.pool_destroy(&pool)
	assets := assets_of(dir, &pool)
	source := &assets.file_source
	received: Received
	defer delete(received.text)
	callback := mln_engine.Callback {
		call = receive,
		env  = &received,
	}

	found := mln_engine.resource_image("local://a.json")
	defer mln_engine.resource_destroy(&found)
	testing.expect(t, mln_engine.file_source_can_request(source, &found))
	missing := mln_engine.resource_image("local://b.json")
	defer mln_engine.resource_destroy(&missing)

	// The second and the third byte: both ends are inclusive.
	part := mln_engine.resource_image("local://a.json")
	defer mln_engine.resource_destroy(&part)
	part.data_range = [2]u64{1, 2}

	cancelled := mln_engine.file_source_ext_request(source, &found, callback)
	whole := mln_engine.file_source_ext_request(source, &found, callback)
	defer mln_engine.request_destroy(&whole)
	ranged := mln_engine.file_source_ext_request(source, &part, callback)
	defer mln_engine.request_destroy(&ranged)
	absent := mln_engine.file_source_ext_request(source, &missing, callback)
	defer mln_engine.request_destroy(&absent)
	mln_engine.request_destroy(&cancelled)
	// The loads share the directories, and outlive the file source.
	support.arc_release(assets)
	testing.expect_value(t, received.count, 0)
	mln_engine.pool_run_all(&pool)
	testing.expect_value(t, received.count, 3)
	testing.expect_value(t, received.not_found, 1)
	testing.expect_value(t, string(received.text[:]), "textex")
}

// Opens the video at `url` with the runner's players; `url` nil is a video
// without URLs, and `source`, borrowed, nil a map without a file source.
open_video :: proc(
	source: ^mln_engine.File_Source,
	url: Maybe(string),
	slot: ^mln_engine.Frame_Slot,
) -> (
	player: ^mln_engine.Video_Player,
	err: Maybe(string),
) {
	players_ := players()
	defer mln_engine.video_players_release(players_)
	urls := make([dynamic]string)
	if text, ok := url.?; ok {
		append(&urls, strings.clone(text), strings.clone("local://unused.mp4"))
	}
	request := mln_engine.Open_Request {
		urls = urls,
		file_source = mln_engine.file_source_retain(source),
		frames = mln_engine.Frame_Sink{slot = support.arc_clone(slot)},
	}
	return mln_engine.video_players_open(players_, request)
}

@(test)
port__video__a_video_is_the_still_beside_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	still := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 1})
	defer mln_style.bitmap_image_destroy(&still)
	png_ := mln_engine.encode_png(&still)
	defer delete(png_)
	path := support.path_join(dir, "clip.v2.png", context.temp_allocator)
	testing.expect_value(t, os.write_entire_file(path, png_[:]), nil)
	pool := mln_engine.pool_local()
	defer mln_engine.pool_destroy(&pool)
	assets := assets_of(dir, &pool)
	defer support.arc_release(assets)
	slot := mln_engine.frame_slot_create()
	defer support.arc_release(slot)

	player, err := open_video(&assets.file_source, "local://clip.v2.mp4", slot)
	if !testing.expect_value(t, err, nil) do return
	defer player.vtable.destroy(player)
	mln_engine.pool_run_all(&pool)
	testing.expect_value(t, mln_engine.frame_slot_failure(slot, context.temp_allocator), nil)
	newest, ok := mln_engine.frame_slot_newest(slot)
	if !testing.expect(t, ok) do return
	defer mln_engine.newest_destroy(&newest)
	testing.expect_value(t, newest.frame.size, {2, 1})
	testing.expect_value(t, newest.frame.time, Maybe(f64)(0.0))
	_, in_memory := newest.frame.pixels.(mln_engine.Video_Pixels_Image)
	testing.expect(t, in_memory)
}

@(test)
port__video__a_video_without_a_still_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := mln_engine.pool_local()
	defer mln_engine.pool_destroy(&pool)
	assets := assets_of(testkit.temp_dir(t), &pool)
	defer support.arc_release(assets)
	slot := mln_engine.frame_slot_create()
	defer support.arc_release(slot)

	_, no_source := open_video(nil, "local://clip.mp4", slot)
	testing.expect_value(t, no_source, "the map has no file source")
	_, no_urls := open_video(&assets.file_source, nil, slot)
	testing.expect_value(t, no_urls, "the video has no URLs")

	// The dot of a directory is no extension.
	player, err := open_video(&assets.file_source, "local://a.b/clip", slot)
	if !testing.expect_value(t, err, nil) do return
	defer player.vtable.destroy(player)
	mln_engine.pool_run_all(&pool)
	failure := mln_engine.frame_slot_failure(slot, context.temp_allocator)
	testing.expect_value(t, failure, "No asset of the test has local://a.b/clip.png")
}

@(test)
port__video__dropping_the_player_cancels_its_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool := mln_engine.pool_local()
	defer mln_engine.pool_destroy(&pool)
	assets := assets_of(testkit.temp_dir(t), &pool)
	defer support.arc_release(assets)
	slot := mln_engine.frame_slot_create()
	defer support.arc_release(slot)
	player, err := open_video(&assets.file_source, "local://clip.mp4", slot)
	if !testing.expect_value(t, err, nil) do return
	player.vtable.destroy(player)
	mln_engine.pool_run_all(&pool)
	testing.expect(t, !mln_engine.frame_slot_is_settled(slot))
}
