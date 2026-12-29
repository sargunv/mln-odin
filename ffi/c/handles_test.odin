#+test
#+private file
package mln_ffi_c

import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

Shared_Int :: struct {
	using arc: support.Arc,
	value:     int,
}

shared_int :: proc(value: int) -> ^Shared_Int {
	return support.arc_create(Shared_Int{value = value})
}

Shared_Unit :: struct {
	using arc: support.Arc,
}

// Expects `expected` in `object`, and lets go of the reference.
expect_int :: proc(t: ^testing.T, object: ^Shared_Int, err: Error, expected: int, loc := #caller_location) {
	defer support.arc_release(object)
	if !testing.expect(t, err == nil && object != nil, "the handle names no object", loc = loc) {
		return
	}
	testing.expect_value(t, object.value, expected, loc = loc)
}

@(test)
handles__tests__handles_carry_their_kind_and_never_repeat :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := Handle_Table(Shared_Int) {
		kind      = .Map,
		allocator = context.allocator,
	}
	defer handle_table_destroy(&table)
	first, first_err := handle_table_insert(&table, shared_int(1))
	testing.expect(t, first_err == nil)
	testing.expect_value(t, first >> 56, 2)
	got, get_err := handle_table_get(&table, first)
	expect_int(t, got, get_err, 1)
	removed, remove_err := handle_table_remove(&table, first)
	expect_int(t, removed, remove_err, 1)

	// The freed slot comes back with the next generation.
	second, second_err := handle_table_insert(&table, shared_int(2))
	testing.expect(t, second_err == nil)
	testing.expect(t, first != second)
	testing.expect_value(t, index_of(first), index_of(second))
	got, get_err = handle_table_get(&table, second)
	expect_int(t, got, get_err, 2)

	_, stale := handle_table_get(&table, first)
	if !testing.expect(t, stale != nil) {
		return
	}
	testing.expect_value(t, error_status(stale), mln_status.INVALID_STATE)
	testing.expect(t, strings.contains(stale.message, "stale"), stale.message)
	_, stale = handle_table_remove(&table, first)
	if !testing.expect(t, stale != nil) {
		return
	}
	testing.expect_value(t, error_status(stale), mln_status.INVALID_STATE)

	_, ahead := handle_table_get(&table, second + 1)
	if !testing.expect(t, ahead != nil) {
		return
	}
	testing.expect_value(t, error_status(ahead), mln_status.INVALID_ARGUMENT)
	testing.expect(t, strings.contains(ahead.message, "never created"), ahead.message)
}

@(test)
handles__tests__faults_name_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := Handle_Table(Shared_Unit) {
		kind      = .Map,
		allocator = context.allocator,
	}
	defer handle_table_destroy(&table)
	_, null := handle_table_get(&table, 0)
	if !testing.expect(t, null != nil) {
		return
	}
	testing.expect_value(t, error_status(null), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, null.message, "mln_map handle must not be null")

	runtime_ := encode(.Runtime, 0, 1)
	_, wrong := handle_table_get(&table, runtime_)
	if !testing.expect(t, wrong != nil) {
		return
	}
	testing.expect_value(t, error_status(wrong), mln_status.INVALID_ARGUMENT)
	testing.expect(
		t,
		strings.contains(wrong.message, "mln_runtime") && strings.contains(wrong.message, "mln_map"),
		wrong.message,
	)

	_, unissued := handle_table_get(&table, 0x0200_000F_FFFF_FFFF)
	if !testing.expect(t, unissued != nil) {
		return
	}
	testing.expect_value(t, error_status(unissued), mln_status.INVALID_ARGUMENT)
	testing.expect(t, strings.contains(unissued.message, "never created"), unissued.message)

	_, malformed := handle_table_get(&table, 0xDEAD_BEEF_DEAD_BEEF)
	if !testing.expect(t, malformed != nil) {
		return
	}
	testing.expect_value(t, error_status(malformed), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, malformed.message, "0xdeadbeefdeadbeef is not a valid mln_map handle")
}

@(test)
handles__tests__an_exhausted_slot_is_retired :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := Handle_Table(Shared_Unit) {
		kind      = .Map,
		allocator = context.allocator,
	}
	defer handle_table_destroy(&table)
	handle, err := handle_table_insert(&table, support.arc_create(Shared_Unit{}))
	testing.expect(t, err == nil)
	if sync.guard(&table.slots_mutex) {
		table.slots.slots[0].generation = MAX_GENERATION
	}
	last := encode(.Map, 0, MAX_GENERATION)
	removed, remove_err := handle_table_remove(&table, last)
	testing.expect(t, remove_err == nil)
	support.arc_release(removed)
	if sync.guard(&table.slots_mutex) {
		testing.expect_value(t, len(table.slots.free), 0)
	}
	next, next_err := handle_table_insert(&table, support.arc_create(Shared_Unit{}))
	testing.expect(t, next_err == nil)
	testing.expect_value(t, index_of(next), 1)
	_, stale := handle_table_get(&table, last)
	if !testing.expect(t, stale != nil) {
		return
	}
	testing.expect_value(t, error_status(stale), mln_status.INVALID_STATE)
	testing.expect(t, handle != next)
}

@(test)
handles__tests__an_out_handle_must_start_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := u64(0)
	testing.expect(t, out_handle(&empty, "out_map") == nil)
	occupied := mln_map(5)
	error := out_handle(&occupied, "out_map")
	if !testing.expect(t, error != nil) {
		return
	}
	testing.expect_value(t, error.message, "out_map must point to the null handle")
	testing.expect(t, out_handle((^u64)(nil), "out_map") != nil)
}

// An object that counts its destroy.
Counted :: struct {
	using arc: support.Arc,
	drops:     ^int, // Borrowed: valid for the test.
}

counted :: proc(drops: ^int) -> ^Counted {
	return support.arc_create(Counted{drops = drops}, proc(self: ^Counted) {
		self.drops^ += 1
	})
}

// What the references that a table gives out keep alive, and what `find` and
// `retire` make of a retired handle.
@(test)
port__handles__a_table_keeps_one_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	table := Handle_Table(Counted) {
		kind      = .Runtime,
		allocator = context.allocator,
	}
	first, _ := handle_table_insert(&table, counted(&drops))
	second, _ := handle_table_insert(&table, counted(&drops))

	found, err := handle_table_find(&table, first)
	testing.expect(t, err == nil)
	testing.expect_value(t, support.arc_strong_count(found), 2)
	retired, retire_err := handle_table_retire(&table, first)
	testing.expect(t, retire_err == nil)
	testing.expect(t, retired == found)
	support.arc_release(retired)
	testing.expect_value(t, drops, 0)
	support.arc_release(found)
	testing.expect_value(t, drops, 1)

	// A retired handle finds and retires nothing; one that was never issued is
	// an error.
	found, err = handle_table_find(&table, first)
	testing.expect(t, found == nil && err == nil)
	retired, retire_err = handle_table_retire(&table, first)
	testing.expect(t, retired == nil && retire_err == nil)
	_, err = handle_table_find(&table, second + 1)
	testing.expect(t, err != nil)
	_, err = handle_table_retire(&table, NULL)
	testing.expect(t, err != nil)

	handle_table_destroy(&table)
	testing.expect_value(t, drops, 2)
	handle_table_destroy(&table)
}

// The whole texts of the faults, and the order that freed slots come back in.
@(test)
port__handles__faults_and_slots_follow_the_last_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	table := Handle_Table(Shared_Int) {
		kind      = .Map,
		allocator = context.allocator,
	}
	defer handle_table_destroy(&table)
	handles: [3]u64
	for &handle, i in handles {
		handle, _ = handle_table_insert(&table, shared_int(i))
		testing.expect_value(t, handle, encode(.Map, u64(i), 1))
	}
	for i in ([?]int{0, 2}) {
		removed, err := handle_table_remove(&table, handles[i])
		expect_int(t, removed, err, i)
	}
	// The slot released last is filled first.
	again, _ := handle_table_insert(&table, shared_int(3))
	testing.expect_value(t, again, encode(.Map, 2, 2))
	again, _ = handle_table_insert(&table, shared_int(4))
	testing.expect_value(t, again, encode(.Map, 0, 2))
	kept, kept_err := handle_table_get(&table, handles[1])
	expect_int(t, kept, kept_err, 1)

	Case :: struct {
		handle:   u64,
		status:   mln_status,
		expected: string,
	}
	cases := [?]Case {
		{
			handles[2],
			.INVALID_STATE,
			"mln_map handle 0x200002000000001 is stale; the object it named has been released",
		},
		{0x200002000000003, .INVALID_ARGUMENT, "mln_map handle 0x200002000000003 was never created by this process"},
		{0x200003000000001, .INVALID_ARGUMENT, "mln_map handle 0x200003000000001 was never created by this process"},
		// A generation of 0 is never issued.
		{0x200000000000000, .INVALID_ARGUMENT, "mln_map handle 0x200000000000000 was never created by this process"},
		{
			encode(.Gpu_Texture, 0, 1),
			.INVALID_ARGUMENT,
			"handle 0x2000000000000001 is an mln_gpu_texture handle, not an mln_map handle",
		},
	}
	for c in cases {
		_, err := handle_table_get(&table, c.handle)
		if !testing.expect(t, err != nil) {
			return
		}
		testing.expect_value(t, error_status(err), c.status)
		testing.expect_value(t, err.message, c.expected)
	}
}

// Every kind's top byte and C type, which hosts see in handles and messages.
@(test)
port__handles__each_kind_names_its_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	Kind :: struct {
		byte: u64,
		kind: Handle_Kind,
		name: string,
	}
	kinds := [?]Kind {
		{1, .Runtime, "mln_runtime"},
		{2, .Map, "mln_map"},
		{12, .Resource_Request, "mln_resource_request"},
		{13, .Resource_Transform_Request, "mln_resource_transform_request"},
		{20, .Acquired_Frame, "mln_acquired_frame"},
		{21, .Render_Frame_Batch, "mln_render_frame_batch"},
		{23, .Delivery_Queue, "mln_delivery_queue"},
		{25, .Style_Expression, "mln_style_expression"},
		{26, .Gpu_Device, "mln_gpu_device"},
		{27, .Gesture_Recognizer, "mln_gesture_recognizer"},
		{28, .Registry_Builder, "mln_registry_builder"},
		{29, .Registry, "mln_registry"},
		{31, .Tile_Request, "mln_tile_request"},
		{32, .Gpu_Texture, "mln_gpu_texture"},
	}
	testing.expect_value(t, len(kinds), len(Handle_Kind))
	for k in kinds {
		testing.expect_value(t, testkit.maybe(handle_kind_of(k.byte << 56 | 1)), k.kind)
		testing.expect_value(t, handle_kind_name(k.kind), k.name)
	}
	testing.expect_value(t, testkit.maybe(handle_kind_of(3 << 56 | 1)), nil)
}
