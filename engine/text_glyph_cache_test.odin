#+test
#+private file
package mln_engine

import "core:slice"
import "core:sync"
import "core:testing"
import "core:thread"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import buffa "mln:third_party/buffa"

glyph_id :: proc(id: rune) -> Glyph_ID {
	found, ok := glyph_id_from_char(id)
	assert(ok, "a character of the BMP")
	return found
}

// A 4 by 4 glyph of `id` whose pixels are `value`. The caller owns it.
glyph :: proc(id: rune, value: u8) -> Glyph {
	bitmap := mln_style.bitmap_image_make(mln_style.Exclusive, {4, 4})
	mln_style.bitmap_image_fill(&bitmap, value)
	return {id = glyph_id(id), metrics = Glyph_Metrics{width = 4, height = 4}, bitmap = bitmap}
}

// Takes ownership of `glyphs`.
glyphs_of :: proc(glyphs: ..Glyph) -> [dynamic]Glyph {
	return slice.clone_to_dynamic(glyphs)
}

// The glyph of `range` with `id`, borrowed; nil, failing the test, when it has
// none.
get :: proc(t: ^testing.T, range: ^Shared_Glyph_Cache_Range, id: rune, loc := #caller_location) -> ^Glyph {
	found, ok := mln_style.sorted_map_index(&range.glyph_cache_range, glyph_id(id))
	if !testing.expect(t, ok, "no entry found for key", loc = loc) {
		return nil
	}
	return found^
}

// Equal glyphs are one glyph, in one range or several, and ranges of equal
// glyphs are one range.
@(test)
text__glyph_cache__tests__equal_glyphs_and_ranges_intern_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := glyph_cache_default()
	defer glyph_cache_destroy(&cache)
	ab := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 1), glyph('b', 1)))
	defer support.arc_release(ab)
	again := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 1), glyph('b', 1)))
	defer support.arc_release(again)
	testing.expect(t, ab == again)
	ac := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 1), glyph('c', 1)))
	defer support.arc_release(ac)
	testing.expect(t, ab != ac)
	testing.expect(t, get(t, ab, 'a') == get(t, ac, 'a'))
}

// Glyphs that differ in their id, metrics or bitmap stay apart, and so do
// ranges of different glyphs.
@(test)
text__glyph_cache__tests__glyphs_that_differ_stay_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := glyph_cache_default()
	defer glyph_cache_destroy(&cache)
	a := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 1)))
	defer support.arc_release(a)
	shifted := glyph('a', 1)
	shifted.metrics.left = 1.0
	for case_ in ([]Glyph{glyph('b', 1), shifted, glyph('a', 2)}) {
		id := case_.id
		other := glyph_cache_intern_range(&cache, glyphs_of(case_))
		defer support.arc_release(other)
		testing.expectf(t, a != other, "%v", other.glyph_cache_range)
		of_id, found := mln_style.sorted_map_index(&other.glyph_cache_range, id)
		if !testing.expect(t, found, "no entry found for key") {
			continue
		}
		for value in mln_style.sorted_map_values(&a.glyph_cache_range) {
			testing.expectf(t, value != of_id^, "%v", other.glyph_cache_range)
		}
	}
}

@(test)
text__glyph_cache__tests__glyphs_and_ranges_go_with_their_last_owner :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := glyph_cache_default()
	defer glyph_cache_destroy(&cache)
	range := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 1)))
	kept := support.arc_clone(get(t, range, 'a'))
	defer support.arc_release(kept)
	weak := support.arc_downgrade(range)
	defer support.weak_release(&weak)
	support.arc_release(range)
	support.arc_release(glyph_cache_intern_range(&cache, glyphs_of(glyph('b', 1))))
	testing.expect_value(t, support.arc_strong_count(weak.header), 0)
	testing.expect_value(t, glyph_cache_live_glyphs(&cache), 1)
	again := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 1)))
	defer support.arc_release(again)
	testing.expect(t, kept == get(t, again, 'a'))
}

// The table drops the entries of glyphs gone as it grows, so a cache that
// glyphs pass through stays as large as the glyphs alive.
@(test)
text__glyph_cache__tests__the_entries_of_glyphs_gone_are_swept :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := glyph_cache_default()
	defer glyph_cache_destroy(&cache)
	kept := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 0)))
	defer support.arc_release(kept)
	for value in 1 ..= 255 {
		glyphs := make([dynamic]Glyph)
		for id in 'b' ..= 'z' {
			append(&glyphs, glyph(id, u8(value)))
		}
		support.arc_release(glyph_cache_intern_range(&cache, glyphs))
	}
	entries := 0
	if sync.mutex_guard(&cache.mutex) {
		for _, bucket in cache.inner.glyphs.buckets {
			entries += len(bucket)
		}
	}
	testing.expectf(t, entries < MIN_SWEEP, "%d entries", entries)
	again := glyph_cache_intern_range(&cache, glyphs_of(glyph('a', 0)))
	defer support.arc_release(again)
	testing.expect(t, kept == again, "the live range stays")
}

// Two threads that parse the same glyph PBF get the same glyphs.
@(test)
text__glyph_cache__tests__a_range_parsed_on_two_threads_interns_the_same_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := glyph_cache_default()
	defer glyph_cache_destroy(&cache)
	data := testdata("test/fixtures/resources/glyphs.pbf")
	defer delete(data)
	// One thread's `intern`: what it reads, borrowed until the threads are
	// joined, and its answer.
	Intern :: struct {
		cache: ^Glyph_Cache,
		data:  []u8,
		range: ^Shared_Glyph_Cache_Range, // Strong.
		err:   buffa.Decode_Error,
	}
	interns := [2]Intern{{cache = &cache, data = data[:]}, {cache = &cache, data = data[:]}}
	threads: [2]^thread.Thread
	for &th, i in threads {
		th = thread.create_and_start_with_poly_data(&interns[i], proc(intern: ^Intern) {
				parsed: [dynamic]Glyph
				parsed, intern.err = parse_glyph_pbf(
					Glyph_Range{first = 0, second = 255, font = Glyph_Font_Font_PBF},
					intern.data,
				)
				if intern.err == nil {
					intern.range = glyph_cache_intern_range(intern.cache, parsed)
				}
			}, init_context = context)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	first, second := interns[0].range, interns[1].range
	defer support.arc_release(first)
	defer support.arc_release(second)

	testing.expect(t, interns[0].err == nil && interns[1].err == nil)
	if !testing.expect(t, first != nil) {
		return
	}
	testing.expect(t, !mln_style.sorted_map_is_empty(&first.glyph_cache_range))
	testing.expect(t, first == second)
}

// Of two glyphs with one id the last stays; the other is freed (the run fails
// on a leak).
@(test)
port__text__glyph_cache__the_last_glyph_of_an_id_stays :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := glyph_cache_default()
	defer glyph_cache_destroy(&cache)
	range := glyph_cache_intern_range(&cache, glyphs_of(glyph('b', 1), glyph('a', 1), glyph('a', 2)))
	defer support.arc_release(range)
	testing.expect_value(t, mln_style.sorted_map_len(&range.glyph_cache_range), 2)
	testing.expect_value(t, get(t, range, 'a').bitmap.data[0], 2)
	testing.expect_value(t, get(t, range, 'b').bitmap.data[0], 1)
	testing.expect_value(t, glyph_cache_live_glyphs(&cache), 2)
}

// A sweep that finds its entries alive waits until the table has doubled.
@(test)
port__text__glyph_cache__the_next_sweep_waits_for_twice_the_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := glyph_cache_default()
	defer glyph_cache_destroy(&cache)
	glyphs := make([dynamic]Glyph)
	for i in 0 ..< MIN_SWEEP {
		append(&glyphs, glyph(rune(0x4E00 + i), 1))
	}
	range := glyph_cache_intern_range(&cache, glyphs)
	testing.expect_value(t, cache.inner.glyphs.len, MIN_SWEEP)
	testing.expect_value(t, cache.inner.glyphs.next_sweep, 2 * MIN_SWEEP)
	testing.expect_value(t, cache.inner.ranges.next_sweep, MIN_SWEEP)
	support.arc_release(range)

	glyphs = make([dynamic]Glyph)
	for i in 0 ..< MIN_SWEEP {
		append(&glyphs, glyph(rune(0x4E00 + i), 2))
	}
	range = glyph_cache_intern_range(&cache, glyphs)
	defer support.arc_release(range)
	testing.expect_value(t, len(cache.inner.glyphs.buckets), MIN_SWEEP)
	testing.expect_value(t, cache.inner.glyphs.len, MIN_SWEEP)
	testing.expect_value(t, cache.inner.glyphs.next_sweep, 2 * MIN_SWEEP)
	testing.expect_value(t, glyph_cache_live_glyphs(&cache), MIN_SWEEP)
}
