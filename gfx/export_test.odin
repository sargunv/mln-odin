#+test
#+private file
package mln_gfx

import "core:encoding/endian"
import "core:slice"
import "core:testing"
import "mln:support/testkit"

// The members of `kinds` in the order a ring prefers them, in temp memory.
collect_kinds :: proc(kinds: Export_Kinds) -> []Export_Kind {
	collected := make([dynamic]Export_Kind, context.temp_allocator)
	for kind in EXPORT_KIND_BY_PREFERENCE {
		if kind in kinds {
			append(&collected, kind)
		}
	}
	return collected[:]
}

// The member of `kinds` that a ring prefers.
first_kind :: proc(kinds: Export_Kinds) -> Maybe(Export_Kind) {
	for kind in EXPORT_KIND_BY_PREFERENCE {
		if kind in kinds {
			return kind
		}
	}
	return nil
}

@(test)
export__tests__kinds_iterate_by_preference :: proc(t: ^testing.T) {
	testkit.begin(t)
	kinds := Export_Kinds{.Opaque_Fd, .Dma_Buf, .Io_Surface}
	collected := collect_kinds(kinds)
	testing.expectf(
		t,
		slice.equal(collected, []Export_Kind{.Io_Surface, .Dma_Buf, .Opaque_Fd}),
		"%v != [Io_Surface, Dma_Buf, Opaque_Fd]",
		collected,
	)
	testing.expect_value(t, first_kind(kinds & {.Opaque_Fd}), Maybe(Export_Kind)(.Opaque_Fd))
	testing.expect(t, first_kind(EXPORT_KINDS_NONE) == nil)
}

format :: proc(fourcc: u32, modifier: u64) -> Dma_Buf_Format {
	return Dma_Buf_Format{fourcc = fourcc, modifier = modifier}
}

// Takes ownership of `got`.
expect_choice :: proc(
	t: ^testing.T,
	got: Dma_Buf_Choice,
	ok: bool,
	fourcc: u32,
	modifiers: []u64,
	loc := #caller_location,
) {
	got := got
	want := Dma_Buf_Choice {
		fourcc    = fourcc,
		modifiers = slice.clone_to_dynamic(modifiers),
	}
	defer dma_buf_choice_destroy(&want)
	testing.expectf(t, ok && dma_buf_choice_equal(&got, &want), "%v, %v != %v, true", got, ok, want, loc = loc)
	dma_buf_choice_destroy(&got)
}

// Takes ownership of `got`.
expect_no_choice :: proc(t: ^testing.T, got: Dma_Buf_Choice, ok: bool, loc := #caller_location) {
	got := got
	testing.expectf(t, !ok, "%v", got, loc = loc)
	dma_buf_choice_destroy(&got)
}

@(test)
export__tests__a_dma_buf_format_follows_the_hosts_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	// NV12, which no renderer draws, comes first.
	nv12 := endian.unchecked_get_u32le(transmute([]u8)string("NV12"))
	formats := [?]Dma_Buf_Format {
		format(nv12, 0),
		format(DRM_FORMAT_ARGB8888, 7),
		format(DRM_FORMAT_ABGR8888, 0),
		format(DRM_FORMAT_ARGB8888, 0),
	}
	// Whether the device takes `fourcc`.
	takes :: proc(format: ^Dma_Buf_Format, fourccs: []u32) -> bool {return slice.contains(fourccs, format.fourcc)}
	all := []u32{nv12, DRM_FORMAT_ABGR8888, DRM_FORMAT_ARGB8888}
	expect_choice(t, choose_dma_buf_format(formats[:], takes, all), DRM_FORMAT_ARGB8888, []u64{7, 0})
	// A fourcc whose modifiers the device lacks gives way to the next.
	expect_choice(
		t,
		choose_dma_buf_format(formats[:], takes, []u32{DRM_FORMAT_ABGR8888}),
		DRM_FORMAT_ABGR8888,
		[]u64{0},
	)
	expect_no_choice(t, choose_dma_buf_format(formats[:], takes, []u32{}))
	expect_no_choice(t, choose_dma_buf_format([]Dma_Buf_Format{format(nv12, 0)}, takes, all))
}

// Expects no generation for a nil `want`.
expect_generation :: proc(t: ^testing.T, got: ^string, want: Maybe(string), loc := #caller_location) {
	if w, ok := want.?; ok {
		testing.expectf(t, got != nil && got^ == w, "%v != Some(%q)", got^ if got != nil else "None", w, loc = loc)
	} else {
		testing.expectf(t, got == nil, "Some(%q) != None", got^ if got != nil else "", loc = loc)
	}
}

expect_gone :: proc(t: ^testing.T, gone: [dynamic]string, want: []string, loc := #caller_location) {
	testing.expectf(t, slice.equal(gone[:], want), "%v != %v", gone, want, loc = loc)
}

// Appends a generation that the test was handed, if any, to `gone`.
note_gone :: proc(gone: ^[dynamic]string, released: string, ok: bool) {
	if ok {
		append(gone, released)
	}
}

// Gives `slot` back, noting the generation that goes.
give_back :: proc(generations: ^Generations(string), slot: int, gone: ^[dynamic]string) -> bool {
	released, retired := generations_give_back(generations, slot)
	if generation, ok := released.?; ok {
		append(gone, generation)
	}
	return retired
}

@(test)
export__tests__a_generation_stays_until_its_held_slots_come_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	generations := generations_make("first", nil)
	defer generations_destroy(&generations)
	gone := make([dynamic]string)
	defer delete(gone)
	note_gone(&gone, generations_replace(&generations, "second", []int{0, 2}))
	expect_generation(t, generations_current(&generations), "second")
	expect_generation(t, generations_retired(&generations, 0), "first")
	expect_generation(t, generations_retired(&generations, 1), nil)
	// Slot 0 is still held at the next resize, in the first generation.
	note_gone(&gone, generations_replace(&generations, "third", []int{0, 1}))
	expect_generation(t, generations_retired(&generations, 0), "first")
	expect_generation(t, generations_retired(&generations, 1), "second")
	testing.expect(t, give_back(&generations, 0, &gone))
	expect_generation(t, generations_retired(&generations, 2), "first")
	testing.expect(t, len(gone) == 0)
	testing.expect(t, give_back(&generations, 2, &gone))
	expect_generation(t, generations_retired(&generations, 2), nil)
	expect_gone(t, gone, []string{"first"})
	testing.expect(t, !give_back(&generations, 2, &gone))
	testing.expect(t, give_back(&generations, 1, &gone))
	// Nothing held: the previous generation goes at once.
	note_gone(&gone, generations_replace(&generations, "fourth", []int{}))
	expect_generation(t, generations_retired(&generations, 0), nil)
	expect_gone(t, gone, []string{"first", "second", "third"})
	// Taken, the current generation goes, and the next replaces none.
	note_gone(&gone, generations_take_current(&generations))
	expect_generation(t, generations_current(&generations), nil)
	note_gone(&gone, generations_replace(&generations, "fifth", []int{}))
	expect_gone(t, gone, []string{"first", "second", "third", "fourth"})
}
