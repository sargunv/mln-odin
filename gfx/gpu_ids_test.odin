#+test
#+private file
package mln_gfx

import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
gpu__ids__tests__a_map_finds_only_its_own_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := slot_map_make(Buffer_Id, string, nil)
	defer slot_map_destroy(&first)
	second := slot_map_make(Buffer_Id, string, nil)
	defer slot_map_destroy(&second)
	a := slot_map_insert(&first, "a")
	b := slot_map_insert(&second, "b")
	expect_entry(t, slot_map_get(&first, a), "a")
	testing.expect(t, slot_map_get(&first, b) == nil, "the first slot of another map")
	_, removed_from_second := slot_map_remove(&second, a)
	testing.expect_value(t, removed_from_second, false)
	expect_entry(t, slot_map_get(&second, b), "b")
	testing.expect(t, slot_map_get(&first, Buffer_Id{}) == nil)
	removed, removed_from_first := slot_map_remove(&first, a)
	testing.expect(t, removed_from_first && removed == "a")
	testing.expect(t, slot_map_get(&first, a) == nil)
}

expect_entry :: proc(t: ^testing.T, entry: ^string, value: string, loc := #caller_location) {
	if testing.expect(t, entry != nil, loc = loc) {
		testing.expect_value(t, entry^, value, loc = loc)
	}
}

@(test)
port__gpu__ids__resource_id_debug_format_writes_rusts_derived_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	resource_id_debug_format(&b, Texture_Id{slot = {idx = 1, gen = 1}, map_ = 2})
	testing.expect_value(t, strings.to_string(b), "Texture(TextureId(IdData { slot: 1v1, map: 2 }))")
	strings.builder_reset(&b)
	resource_id_debug_format(&b, Readback_Id{slot = {idx = 4, gen = 3}, map_ = 7})
	testing.expect_value(t, strings.to_string(b), "Readback(ReadbackId(IdData { slot: 4v5, map: 7 }))")
	strings.builder_reset(&b)
	resource_id_debug_format(&b, Buffer_Id{})
	testing.expect_value(t, strings.to_string(b), "Buffer(BufferId(IdData { slot: null, map: 0 }))")
}

// A drained map yields each value with its id, and a cleared one destroys each value; both are empty after it, and the ids
// that they gave out name nothing, also once the slots are used again.
@(test)
port__gpu__ids__a_drained_or_cleared_map_forgets_its_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	Counted :: struct {
		destroyed: ^int,
		number:    int,
	}
	destroyed := 0
	values := slot_map_make(Buffer_Id, Counted, proc(value: ^Counted) {value.destroyed^ += 1})
	defer slot_map_destroy(&values)
	first := slot_map_insert(&values, Counted{&destroyed, 1})
	second := slot_map_insert(&values, Counted{&destroyed, 2})

	drain := slot_map_drain(&values)
	id, value, ok := slot_map_drain_next(&drain)
	testing.expect(t, ok && id == first && value.number == 1)
	id, value, ok = slot_map_drain_next(&drain)
	testing.expect(t, ok && id == second && value.number == 2)
	_, _, ok = slot_map_drain_next(&drain)
	testing.expect(t, !ok)
	_, _, ok = slot_map_drain_next(&drain)
	testing.expect(t, !ok)
	testing.expect(t, slot_map_is_empty(&values))
	testing.expect_value(t, destroyed, 0)

	third := slot_map_insert(&values, Counted{&destroyed, 3})
	testing.expect(t, slot_map_get(&values, first) == nil)
	testing.expect(t, slot_map_get(&values, second) == nil)
	slot_map_clear(&values)
	testing.expect_value(t, destroyed, 1)
	testing.expect(t, slot_map_is_empty(&values))
	_ = slot_map_insert(&values, Counted{&destroyed, 4})
	testing.expect(t, slot_map_get(&values, third) == nil)
}
