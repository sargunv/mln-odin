#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Takes ownership of `image_`.
shared_style_image :: proc(image_: mln_style.Style_Image) -> ^mln_style.Style_Image {
	return support.arc_create(image_, mln_style.style_image_destroy)
}

// A strong reference.
image :: proc(id: string, size: u32, pixel_ratio: f32, sdf: bool) -> ^mln_style.Style_Image {
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {size, size})
	image_, err := mln_style.style_image_make(strings.clone(id), pixels, pixel_ratio, sdf, {}, {}, nil, nil, nil)
	assert(err == nil, "an image")
	return shared_style_image(image_)
}

// The map is in temp memory and borrows its ids.
icons_of :: proc(ids_: []string) -> Image_Dependencies {
	wants := make(Image_Dependencies, context.temp_allocator)
	for id in ids_ {
		wants[id] = image_request(.Icon)
	}
	return wants
}

// The set is in temp memory and borrows its ids.
ids :: proc(ids_: []string) -> map[string]struct{} {
	set := make(map[string]struct{}, context.temp_allocator)
	for id in ids_ {
		set[id] = {}
	}
	return set
}

// Frees what the store reported.
destroy_events :: proc(events: [dynamic]Renderer_Event) {
	support.destroy_all(events[:], renderer_event_destroy)
	delete(events)
}

// The images the store asked the app for since the last call. In temp memory.
missing :: proc(store: ^Image_Store) -> []string {
	events := take_all(&store.events)
	defer destroy_events(events)
	missing_ := make([dynamic]string, context.temp_allocator)
	for event in events {
		if id, ok := event.(string); ok {
			append(&missing_, strings.clone(id, context.temp_allocator))
		}
	}
	return missing_[:]
}

// The images the store asks the app to remove once no tile uses any of
// `used`, sorted. In temp memory.
unused :: proc(store: ^Image_Store, used: []string) -> []string {
	destroy_events(take_all(&store.events))
	used_ids := ids(used)
	image_store_reduce_memory_use(store, &used_ids)
	events := take_all(&store.events)
	defer destroy_events(events)
	unused_ := make([dynamic]string, context.temp_allocator)
	for event in events {
		if event_ids, ok := event.([dynamic]string); ok {
			for id in event_ids {
				append(&unused_, strings.clone(id, context.temp_allocator))
			}
		}
	}
	slice.sort(unused_[:])
	return unused_[:]
}

// The icons a resolve answered with, sorted, or false while it waits. In temp
// memory.
resolved_icons :: proc(
	store: ^Image_Store,
	wants: ^Image_Dependencies,
	wait: ^Image_Wait,
) -> (
	icons: []string,
	ok: bool,
) {
	resolved := image_store_resolve(store, wants, wait) or_return
	defer resolved_images_destroy(&resolved)
	icons_ := make([dynamic]string, context.temp_allocator)
	for id in mln_style.sorted_map_keys(&resolved.icons) {
		append(&icons_, strings.clone(id, context.temp_allocator))
	}
	return icons_[:], true
}

// Whether `wants` resolves; frees what it resolves to.
resolves :: proc(store: ^Image_Store, wants: ^Image_Dependencies, wait: ^Image_Wait) -> bool {
	resolved, ok := image_store_resolve(store, wants, wait)
	resolved_images_destroy(&resolved)
	return ok
}

expect_ids :: proc(t: ^testing.T, got, expected: []string, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, expected), "expected %v, got %v", expected, got, loc = loc)
}

// Added images are there until removed, and an id can be added again
// after its removal; every change moves the revision, so waiting tiles
// resolve again.
@(test)
image__image_store__tests__added_images_stay_until_removed :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	revision := store.revision
	changed :: proc(revision: ^u64, store: ^Image_Store) -> bool {
		before := revision^
		revision^ = store.revision
		return before != store.revision
	}

	for id in ([]string{"one", "two", "three"}) {
		image_store_add_image(&store, image(id, 16, 2.0, false))
		testing.expect(t, changed(&revision, &store))
	}
	image_store_remove_image(&store, "one")
	testing.expect(t, changed(&revision, &store))
	image_store_remove_image(&store, "two")

	testing.expect(t, image_store_image(&store, "three") != nil)
	testing.expect(t, image_store_image(&store, "two") == nil)
	testing.expect(t, image_store_image(&store, "four") == nil)
	available := store.available_images
	expect_ids(t, mln_style.sorted_set_iter(&available.sorted_set), {"three"})

	image_store_add_image(&store, image("one", 32, 1.0, false))
	one := image_store_image(&store, "one")
	if testing.expect(t, one != nil, "added again") {
		testing.expect_value(t, mln_style.style_image_size(one), {32, 32})
	}

	quiet := store.revision
	image_store_begin_update(&store)
	testing.expect(t, store.revision == quiet, "an update that asked for nothing changes nothing")
}

// An update to an image says whether the tiles that use it lay out again:
// when it changes anything a layout keeps of the image besides its pixels.
// Otherwise the atlas patches its pixels.
an_update_lays_out_again_when_it_changes_more_than_pixels :: proc(
	t: ^testing.T,
	change: proc(image: ^mln_style.Style_Image),
	lays_out: bool,
) {
	store := image_store_default()
	defer image_store_destroy(&store)
	old := image("one", 16, 2.0, false)
	defer support.arc_release(old)
	image_store_add_image(&store, support.arc_clone(old))
	changed := mln_style.style_image_clone(old)
	change(&changed)
	new_ := shared_style_image(changed)
	defer support.arc_release(new_)
	testing.expect_value(t, image_store_update_image(&store, support.arc_clone(new_)), lays_out)
	testing.expect(t, image_store_image(&store, "one") == new_)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_01_pixels :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			if pixels, ok := &image.source.(mln_style.Premultiplied_Image); ok {
				mln_style.bitmap_image_fill(pixels, 255)
			}
		}, false)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_02_keep_unused :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			image.keep_unused = true
		}, false)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_03_size :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			mln_style.style_image_source_destroy(&image.source)
			image.source = mln_style.bitmap_image_make(mln_style.Premultiplied, {32, 32})
		}, true)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_04_sdf :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			image.sdf = true
		}, true)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_05_pixel_ratio :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			image.pixel_ratio = 3.0
		}, true)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_06_stretch_x :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			delete(image.stretch_x)
			image.stretch_x = slice.clone_to_dynamic([]mln_style.Image_Stretch{{4.0, 12.0}})
		}, true)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_07_stretch_y :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			delete(image.stretch_y)
			image.stretch_y = slice.clone_to_dynamic([]mln_style.Image_Stretch{{4.0, 12.0}})
		}, true)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_08_content :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			image.content = mln_style.Image_Content {
				left   = 2.0,
				top    = 2.0,
				right  = 14.0,
				bottom = 14.0,
			}
		}, true)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_09_text_fit_width :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			image.text_fit_width = .Stretch_Only
		}, true)
}

@(test)
image__image_store__tests__an_update_lays_out_again_when_it_changes_more_than_pixels__case_10_text_fit_height :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	an_update_lays_out_again_when_it_changes_more_than_pixels(t, proc(image: ^mln_style.Style_Image) {
			image.text_fit_height = .Proportional
		}, true)
}

@(test)
image__image_store__tests__a_wait_for_images_that_are_there_resolves_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	image_store_add_image(&store, image("one", 16, 2.0, false))
	wants := icons_of({"one"})
	wait: Image_Wait
	resolved, ok := resolved_icons(&store, &wants, &wait)
	testing.expect(t, ok)
	expect_ids(t, resolved, {"one"})
}

// Before the sprite loads, a missing image may still come with it: the
// store waits without asking the app. Once it loads, the store asks for
// each missing image once per update, and the wait resolves without them
// in the next update.
@(test)
image__image_store__tests__missing_images_are_asked_for_once_the_sprite_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	first_wait: Image_Wait
	wants := icons_of({"pre"})

	image_store_begin_update(&store)
	testing.expect(t, !resolves(&store, &wants, &first_wait), "the sprite may still bring it")
	expect_ids(t, missing(&store), {})

	revision := store.revision
	image_store_set_loaded(&store, true)
	testing.expect(t, store.revision != revision, "a waiting tile asks again")
	testing.expect(t, !resolves(&store, &wants, &first_wait), "the app gets an update to add it")
	expect_ids(t, missing(&store), {"pre"})

	image_store_begin_update(&store)
	icons, ok := resolved_icons(&store, &wants, &first_wait)
	testing.expect(t, ok)
	expect_ids(t, icons, {})
	expect_ids(t, missing(&store), {})

	// A new wait for more images asks for all it lacks.
	wants["post"] = image_request(.Icon)
	wait: Image_Wait
	testing.expect(t, !resolves(&store, &wants, &wait))
	expect_ids(t, missing(&store), {"post", "pre"})

	// Another wait in the same update doesn't ask again, and waits as long.
	another: Image_Wait
	testing.expect(t, !resolves(&store, &wants, &another))
	expect_ids(t, missing(&store), {})
	image_store_begin_update(&store)
	testing.expect(t, resolves(&store, &wants, &another))
}

// The app adds the image it is asked for before the next update: the wait
// resolves with it.
@(test)
image__image_store__tests__an_image_the_app_adds_when_asked_resolves_the_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	image_store_set_loaded(&store, true)
	image_store_begin_update(&store)

	wait: Image_Wait
	wants := icons_of({"late"})
	testing.expect(t, !resolves(&store, &wants, &wait))
	expect_ids(t, missing(&store), {"late"})

	image_store_add_image(&store, image("late", 16, 1.0, false))
	image_store_begin_update(&store)
	icons, ok := resolved_icons(&store, &wants, &wait)
	testing.expect(t, ok)
	expect_ids(t, icons, {"late"})
}

// The store asks the app to remove the images it asked for and the app
// added once no tile uses them, never the sprite's; the bytes of those
// images, at their latest size, are what count against the cache's size.
@(test)
image__image_store__tests__requested_images_no_tile_uses_are_reported_unused :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	image_store_set_loaded(&store, true)
	image_store_add_image(&store, image("sprite", 16, 1.0, false))

	// Asks for the images, which the app adds.
	request :: proc(t: ^testing.T, store: ^Image_Store, ids_: []string, size: u32) {
		image_store_begin_update(store)
		wants := icons_of(ids_)
		wait: Image_Wait
		testing.expect(t, !resolves(store, &wants, &wait))
		for id in ids_ {
			if image_store_image(store, id) == nil {
				image_store_add_image(store, image(id, size, 1.0, false))
			}
		}
	}

	request(t, &store, {"missing"}, 16)
	testing.expect(t, !image_store_exceeds_cache_size_limit(&store))
	// An update counts the image's new size.
	image_store_update_image(&store, image("missing", 1024, 1.0, false))
	testing.expect(t, image_store_exceeds_cache_size_limit(&store))
	image_store_update_image(&store, image("missing", 16, 1.0, false))
	testing.expect(t, !image_store_exceeds_cache_size_limit(&store))
	expect_ids(t, unused(&store, {"missing"}), {})
	expect_ids(t, unused(&store, {}), {"missing"})
	image_store_remove_image(&store, "missing")

	request(t, &store, {"1024px"}, 1024)
	testing.expect(t, image_store_exceeds_cache_size_limit(&store))
	expect_ids(t, unused(&store, {}), {"1024px"})
	image_store_remove_image(&store, "1024px")
	testing.expect(t, !image_store_exceeds_cache_size_limit(&store))

	request(t, &store, {"missing", "1024px"}, 16)
	expect_ids(t, unused(&store, {"missing", "1024px"}), {})
	expect_ids(t, unused(&store, {"missing"}), {"1024px"})
}

// In temp memory; the keys are borrowed from `wants`.
keys :: proc(wants: Image_Dependencies) -> []string {
	keys_ := make([dynamic]string, context.temp_allocator)
	for id in wants {
		append(&keys_, id)
	}
	return keys_[:]
}

// Requested images over the cache's size stay while tiles use them, beside
// the sprite's that the same tiles use.
@(test)
image__image_store__tests__requested_images_in_use_stay_past_the_cache_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	COUNT :: 6
	SIDE :: 256
	#assert(COUNT * (SIDE * SIDE * 4) > DEFAULT_ON_DEMAND_IMAGES_CACHE_SIZE)

	store := image_store_default()
	defer image_store_destroy(&store)
	image_store_set_loaded(&store, true)
	image_store_add_image(&store, image("sprite", 16, 1.0, false))
	wants := icons_of({"sprite"})
	for i in 0 ..< COUNT {
		wants[fmt.tprintf("a%d", i)] = image_request(.Icon)
	}

	// One tile's wait: asks for the missing images, which the app adds, and
	// resolves with all of them in the next update.
	request :: proc(t: ^testing.T, store: ^Image_Store, wants: ^Image_Dependencies) {
		image_store_begin_update(store)
		wait: Image_Wait
		if !resolves(store, wants, &wait) {
			for id in missing(store) {
				image_store_add_image(store, image(id, SIDE, 3.0, false))
			}
			image_store_begin_update(store)
		}
		icons, ok := resolved_icons(store, wants, &wait)
		testing.expect(t, ok, "resolved")
		testing.expect_value(t, len(icons), len(wants^))
	}

	request(t, &store, &wants)
	expect_ids(t, unused(&store, keys(wants)), {})

	for i in 0 ..< COUNT {
		wants[fmt.tprintf("b%d", i)] = image_request(.Icon)
	}
	request(t, &store, &wants)
	testing.expect(t, image_store_exceeds_cache_size_limit(&store))
	expect_ids(t, unused(&store, keys(wants)), {})

	unused_ := unused(&store, {})
	testing.expect_value(t, len(unused_), 2 * COUNT)
	testing.expect(t, !slice.contains(unused_, "sprite"))
}

@(test)
image__image_store__tests__images_version_tracks_mutations_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	testing.expect_value(t, store.images_version, 0)

	// Non-image state updates do not bump images_version.
	image_store_begin_update(&store)
	image_store_set_loaded(&store, true)
	testing.expect_value(t, store.images_version, 0)

	image_store_add_image(&store, image("a", 8, 1.0, false))
	testing.expect_value(t, store.images_version, 1)

	image_store_update_image(&store, image("a", 8, 1.0, false))
	testing.expect_value(t, store.images_version, 2)

	image_store_remove_image(&store, "a")
	testing.expect_value(t, store.images_version, 3)

	image_store_clear(&store)
	testing.expect_value(t, store.images_version, 4)
}

// A layout's patterns and icons come back apart, each a reference of its own,
// and a missing one in neither.
@(test)
port__image__image_store__a_resolve_keeps_patterns_and_icons_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	image_store_set_loaded(&store, true)
	for id in ([]string{"icon", "pattern"}) {
		image_store_add_image(&store, image(id, 16, 1.0, false))
	}
	wants := icons_of({"icon", "missing"})
	wants["pattern"] = image_request(.Pattern)
	wait: Image_Wait
	testing.expect(t, !resolves(&store, &wants, &wait))
	image_store_begin_update(&store)
	resolved, ok := image_store_resolve(&store, &wants, &wait)
	defer resolved_images_destroy(&resolved)
	testing.expect(t, ok)
	expect_ids(t, mln_style.sorted_map_keys(&resolved.icons), {"icon"})
	expect_ids(t, mln_style.sorted_map_keys(&resolved.patterns), {"pattern"})
	pattern := image_store_image(&store, "pattern")
	testing.expect(t, mln_style.sorted_map_values(&resolved.patterns)[0] == pattern)
	testing.expect_value(t, support.arc_strong_count(&pattern.arc), 2)
}

// The update after one that asked for an image moves the revision, once, so
// that the waiting tiles resolve without it; and what was asked for and never
// added is not reported unused.
@(test)
port__image__image_store__an_update_that_asked_is_followed_by_a_new_revision :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	image_store_set_loaded(&store, true)
	revision := store.revision
	image_store_set_loaded(&store, true)
	testing.expect_value(t, store.revision, revision)

	wants := icons_of({"b", "a"})
	wait: Image_Wait
	testing.expect(t, !resolves(&store, &wants, &wait))
	testing.expect(t, !resolves(&store, &wants, &wait), "still in the update that asked")
	expect_ids(t, missing(&store), {"a", "b"})
	testing.expect_value(t, store.revision, revision)
	image_store_begin_update(&store)
	testing.expect_value(t, store.revision, revision + 1)
	image_store_begin_update(&store)
	testing.expect_value(t, store.revision, revision + 1)

	used := ids({})
	image_store_reduce_memory_use(&store, &used)
	events := take_all(&store.events)
	testing.expect_value(t, len(events), 0)
	destroy_events(events)
	image_store_add_image(&store, image("b", 16, 1.0, false))
	expect_ids(t, unused(&store, {}), {"b"})

	// Another update asks for what is still missing again.
	again: Image_Wait
	testing.expect(t, !resolves(&store, &wants, &again))
	expect_ids(t, missing(&store), {"a"})
}

// The ids that a layout holds stay as they were when the store's change, and
// `clear` empties all but the revisions.
@(test)
port__image__image_store__held_ids_and_frames_outlive_a_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	store := image_store_default()
	defer image_store_destroy(&store)
	image_store_set_loaded(&store, true)
	image_store_add_image(&store, image("a", 16, 1.0, false))
	held := support.arc_clone(store.available_images)
	defer support.arc_release(held)
	image_store_add_image(&store, image("b", 16, 1.0, false))
	image_store_remove_image(&store, "a")
	expect_ids(t, mln_style.sorted_set_iter(&held.sorted_set), {"a"})
	expect_ids(t, mln_style.sorted_set_iter(&store.available_images.sorted_set), {"b"})
	alone := store.available_images
	image_store_add_image(&store, image("c", 16, 1.0, false))
	testing.expect(t, store.available_images == alone, "no copy of ids that no one else holds")

	frames := make(Image_Frames)
	frames[strings.clone("dynamic")] = shared_image_frame_create(
		Image_Frame(mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})),
	)
	shared := shared_image_frames_create(frames)
	defer support.arc_release(shared)
	image_store_set_frames(&store, shared)
	testing.expect_value(t, support.arc_strong_count(&shared.arc), 2)
	image_store_clear_frames(&store)
	testing.expect_value(t, support.arc_strong_count(&shared.arc), 1)
	testing.expect_value(t, len(store.frames.image_frames), 0)
	image_store_set_frames(&store, shared)

	wants := icons_of({"large"})
	wait: Image_Wait
	testing.expect(t, !resolves(&store, &wants, &wait))
	expect_ids(t, missing(&store), {"large"})
	image_store_add_image(&store, image("large", 1024, 1.0, false))
	testing.expect(t, image_store_exceeds_cache_size_limit(&store))
	revision := store.revision
	image_store_clear(&store)
	testing.expect_value(t, store.revision, revision + 1)
	testing.expect(t, !store.loaded)
	testing.expect(t, !image_store_exceeds_cache_size_limit(&store))
	testing.expect(t, image_store_image(&store, "b") == nil)
	expect_ids(t, mln_style.sorted_set_iter(&store.available_images.sorted_set), {})
	testing.expect_value(t, support.arc_strong_count(&shared.arc), 1)
	// Nothing was asked for: the sprite's image of the same id isn't the app's,
	// and a wait asks for a missing one in the same update.
	image_store_set_loaded(&store, true)
	testing.expect_value(t, mln_style.sorted_set_len(&store.requested), 0)
	image_store_add_image(&store, image("large", 1024, 1.0, false))
	testing.expect(t, !image_store_exceeds_cache_size_limit(&store))
	image_store_remove_image(&store, "large")
	wait = {}
	testing.expect(t, !resolves(&store, &wants, &wait))
	expect_ids(t, missing(&store), {"large"})
}

@(test)
image__image_store__tests__needs_sprite_only_matches_owned_collections :: proc(t: ^testing.T) {
	testkit.begin(t)
	Dummy :: struct {}
	@(static) dummy_type := mln_plugin.Sprite_Plugin_Type(Dummy, struct {}) {
		name = "test.dummy",
		prepare = proc(
			_plugin: ^Dummy,
			_request: ^mln_plugin.Sprite_Request,
			allocator: runtime.Allocator,
		) -> (
			mln_plugin.Prepared_Sprite,
			mln_plugin.Error,
		) {
			info := mln_plugin.Style_Image_Info {
				width       = 1,
				height      = 1,
				pixel_ratio = 1.0,
			}
			return mln_plugin.Prepared_Sprite_Pixels{info, make([]u8, 4, allocator)}, nil
		},
	}
	builder := registry_builder_make()
	testing.expect(t, registry_builder_add_sprite_plugin(&builder, Dummy{}, &dummy_type) == nil)
	registry := registry_builder_build(builder)
	defer support.arc_release(registry)

	collection := mln_style.Sprite_Collection {
		kind               = strings.clone("test.dummy"),
		assets             = make(map[string]mln_style.Sprite_Asset),
		contents_allocator = context.allocator,
	}
	collection.assets[strings.clone("a")] = {
		options = strings.clone("{}"),
	}
	sprite := mln_style.Sprite {
		id     = strings.clone("icons"),
		source = support.arc_create(collection, mln_style.sprite_collection_destroy),
	}
	defer mln_style.sprite_destroy(&sprite)

	store := image_store_default()
	defer image_store_destroy(&store)
	changed := image_store_set_sprites(&store, {sprite}, registry)
	defer image_names_destroy(&changed)
	testing.expect(t, image_store_owns_sprite(&store, "icons:a"))
	testing.expect(t, image_store_needs_sprite(&store, "icons:a", 1, true))
	for id in ([?]string{"other:a", "plain"}) {
		testing.expect(t, !image_store_owns_sprite(&store, id))
		testing.expect(t, !image_store_needs_sprite(&store, id, 1, true))
	}
}
