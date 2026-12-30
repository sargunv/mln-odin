#+test
#+private file
package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

store :: proc() -> (Store(Vertices_Key, u32), ^Release_Queue) {
	return store_default(Vertices_Key, u32, nil), support.arc_create(release_queue_default(), release_queue_destroy)
}

// A slot an entry left takes the next entry, whose key isn't the key of
// the one before.
@(test)
draw__store__tests__a_removed_entrys_key_names_no_later_entry :: proc(t: ^testing.T) {
	testkit.begin(t)
	values, released := store()
	defer support.arc_release(released)
	defer store_destroy(&values)
	kept := store_add(&values, 0, released)
	defer store_shared_destroy(&kept)
	first := store_add(&values, 1, released)
	key := first.holder.key
	store_shared_destroy(&first)
	removed, was_there := store_remove(&values, key)
	testing.expect(t, was_there)
	testing.expect_value(t, removed, 1)
	second := store_add(&values, 2, released)
	defer store_shared_destroy(&second)
	testing.expect_value(t, second.holder.key.slot, key.slot)
	testing.expect(t, !store_contains(&values, key))
	second_value := store_get(&values, &second)
	testing.expect(t, second_value != nil && second_value^ == 2)
	kept_value := store_get(&values, &kept)
	testing.expect(t, kept_value != nil && kept_value^ == 0)
	_, still_there := store_remove(&values, key)
	testing.expect(t, !still_there)
}

// Entries take the lowest vacant slots, and a store frees its chunks
// past its last entry.
@(test)
draw__store__tests__a_store_frees_its_empty_last_chunks :: proc(t: ^testing.T) {
	testkit.begin(t)
	values, released := store()
	defer support.arc_release(released)
	defer store_destroy(&values)
	handles: [100]Store_Shared(Vertices_Key)
	for &handle, value in handles {
		handle = store_add(&values, u32(value), released)
	}
	keys: [100]Vertices_Key
	for &handle, i in handles {
		keys[i] = handle.holder.key
	}
	for &handle in handles {
		store_shared_destroy(&handle)
	}
	testing.expect_value(t, len(values.chunks), 4)
	for key in keys[10:] {
		store_remove(&values, key)
	}
	testing.expect_value(t, len(values.chunks), 1)
	store_remove(&values, keys[2])
	next := store_add(&values, 100, released)
	defer store_shared_destroy(&next)
	testing.expect_value(t, next.holder.key.slot, 2)
	after := store_add(&values, 101, released)
	defer store_shared_destroy(&after)
	testing.expect_value(t, after.holder.key.slot, 10)
	for key, at in keys[:10] {
		testing.expect(t, (at == 2) != store_contains(&values, key))
	}
	for key in keys[:10] {
		store_remove(&values, key)
	}
	store_remove(&values, next.holder.key)
	testing.expect_value(t, len(values.chunks), 1)
	store_remove(&values, after.holder.key)
	testing.expect_value(t, len(values.chunks), 0)
}

// The last strong handle releases its entry, once, whatever weak handles there
// are, and an upgraded handle counts as one.
@(test)
port__draw__store__the_last_handle_releases_its_entry_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	values, released := store()
	defer support.arc_release(released)
	defer store_destroy(&values)
	handle := store_add(&values, 7, released)
	key := handle.holder.key
	clone := store_shared_clone(&handle)
	testing.expect(t, store_shared_equal(&handle, &clone))
	weak := store_shared_downgrade(&handle)
	defer weak_shared_destroy(&weak)

	batch := make([dynamic]Draw_Release)
	defer delete(batch)
	store_shared_destroy(&handle)
	upgraded, held := weak_shared_upgrade(&weak)
	testing.expect(t, held)
	store_shared_destroy(&clone)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 0)
	testing.expect(t, weak_shared_is_held(&weak))

	store_shared_destroy(&upgraded)
	store_shared_destroy(&upgraded)
	testing.expect(t, !weak_shared_is_held(&weak))
	_, held = weak_shared_upgrade(&weak)
	testing.expect(t, !held)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 1)
	if len(batch) == 1 {
		testing.expect(t, batch[0] == Store_Key(key))
	}
}

// When owned bindings or geometry are destroyed, the id goes to the queue
// before what it was made of.
@(test)
port__draw__owned__a_dropped_id_is_released_before_what_it_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	values, released := store()
	defer support.arc_release(released)
	defer store_destroy(&values)
	handle := store_add(&values, 7, released)
	key := handle.holder.key
	held := make([dynamic]Held)
	append(&held, handle)
	id := mln_gfx.Bindings_Id {
		map_ = 3,
	}
	owned := owned_make(id, held, released)
	testing.expect_value(t, owned.id, id)

	batch := make([dynamic]Draw_Release)
	defer delete(batch)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 0)
	owned_destroy(&owned)
	owned_destroy(&owned)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 2)
	if len(batch) == 2 {
		testing.expect(t, batch[0] == mln_gfx.Resource_Id(id))
		testing.expect(t, batch[1] == Store_Key(key))
	}
}

// What an attribute array owns when its attributes are replaced: a name it has
// keeps its slot, what goes gives up its vertices, and the layout changes only
// with the names.
@(test)
port__draw__vertex_attribute__replaced_attributes_keep_their_slots_and_drop_the_others :: proc(t: ^testing.T) {
	testkit.begin(t)
	released := support.arc_create(release_queue_default(), release_queue_destroy)
	defer support.arc_release(released)
	vertex_store := vertex_store_default()
	defer vertex_store_destroy(&vertex_store)
	batch := make([dynamic]Draw_Release)
	defer delete(batch)

	positions := make([dynamic][2]i16)
	append(&positions, [2]i16{1, 2}, [2]i16{3, 4})
	first := vertex_store_add(&vertex_store, positions, released)
	first_key := vertex_buffer_key(&first)
	second := vertex_store_add_dynamic(&vertex_store, [][2]f32{{1, 2}, {3, 4}, {5, 6}}, released)
	testing.expect(t, !vertex_buffer_equal(&first, &second))

	@(static, rodata)
	layout := [2]Vertex_Attribute{{"pos", .Short2, 0}, {"data", .Short2, 4}}
	owned := make([dynamic]Vertex_Attribute)
	append(&owned, Vertex_Attribute{"data", .Float2, 0}, Vertex_Attribute{"extra", .Float, 4})

	from_first := vertex_binding_starting_at(vertex_binding_make(&first, 4, layout[:]), 1)
	from_second := vertex_binding_make(&second, 8, owned)
	clone := vertex_binding_clone(&from_second)
	vertex_binding_destroy(&from_second)
	defer vertex_binding_destroy(&clone)
	testing.expect_value(t, len(vertex_binding_attributes(&clone)), 2)
	extra := vertex_binding_attribute(&clone, "extra")
	testing.expect(t, extra != nil && extra.offset == 4)
	testing.expect(t, vertex_binding_attribute(&clone, "pos") == nil)

	attrs := attributes_of([]Vertex_Binding{from_first})
	defer vertex_attribute_array_destroy(&attrs)
	vertex_binding_destroy(&from_first)
	vertex_buffer_destroy(&first)
	vertex_buffer_destroy(&second)
	testing.expect_value(t, vertex_attribute_array_min_count(&attrs), 2)
	testing.expect_value(t, testkit.maybe(vertex_attribute_array_slot_of(&attrs, "data")), 1)
	before := attrs.layout
	own := make([dynamic]u8, 24)
	vertex_attribute_array_set_own(&attrs, "pos", .Float2, own)
	testing.expect_value(t, attrs.layout, before)
	testing.expect(t, vertex_attribute_array_has_own(&attrs))
	source := vertex_attribute_array_at(&attrs, 0)
	testing.expect(t, source != nil && attribute_source_count(source) == 3)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 0)

	replace_attributes(&attrs, {&clone})
	testing.expect(t, attrs.layout != before)
	testing.expect(t, !vertex_attribute_array_has_own(&attrs))
	testing.expect_value(t, testkit.maybe(vertex_attribute_array_slot_of(&attrs, "data")), 1)
	testing.expect_value(t, testkit.maybe(vertex_attribute_array_slot_of(&attrs, "extra")), 2)
	testing.expect_value(t, testkit.maybe(vertex_attribute_array_slot_of(&attrs, "pos")), nil)
	testing.expect_value(t, vertex_attribute_array_min_count(&attrs), 3)
	release_queue_take_into(released, &batch)
	testing.expect_value(t, len(batch), 1)
	if len(batch) == 1 {
		testing.expect(t, batch[0] == Store_Key(first_key))
	}
}

// More attributes than an array has slots are dropped.
@(test)
port__draw__vertex_attribute__attributes_past_the_last_slot_are_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := [?]string{"0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15"}
	attrs := vertex_attribute_array_make()
	defer vertex_attribute_array_destroy(&attrs)
	for name in names {
		vertex_attribute_array_set_own(&attrs, name, .Byte, make([dynamic]u8, 4))
	}
	testing.expect_value(t, testkit.maybe(vertex_attribute_array_slot_of(&attrs, "14")), 14)
	testing.expect_value(t, testkit.maybe(vertex_attribute_array_slot_of(&attrs, "15")), nil)
	testing.expect_value(t, vertex_attribute_array_min_count(&attrs), 4)

	uniforms := uniforms_from_iter(names[:])
	testing.expect(t, uniforms_contains(&uniforms, "14"))
	testing.expect(t, !uniforms_contains(&uniforms, "15"))
}

// What an update of dynamic vertices with a buffer leaves for the next upload:
// the bounding span that changed, in runs of 64 bytes, and all of them after a
// failed submission.
@(test)
port__draw__vertices__an_update_marks_the_span_that_changed :: proc(t: ^testing.T) {
	testkit.begin(t)
	released := support.arc_create(release_queue_default(), release_queue_destroy)
	defer support.arc_release(released)
	vertex_store := vertex_store_default()
	defer vertex_store_destroy(&vertex_store)
	data: [200]u8
	handle := vertex_store_add_dynamic(&vertex_store, data[:], released)
	defer vertex_buffer_destroy(&handle)
	vertices := vertex_store_get(&vertex_store, &handle)
	vertices.buffer = buffer_make(mln_gfx.Buffer_Id{map_ = 3}, .Vertex, len(data), released)

	testing.expect(t, vertex_store_update(&vertex_store, &handle, data[:]))
	testing.expect(t, vertices.dirty == nil)
	data[70] = 1
	testing.expect(t, vertex_store_update(&vertex_store, &handle, data[:]))
	testing.expect_value(t, vertices.dirty, support.Range(int){64, 128})
	data[199] = 1
	testing.expect(t, vertex_store_update(&vertex_store, &handle, data[:]))
	testing.expect_value(t, vertices.dirty, support.Range(int){64, 200})
	testing.expect_value(t, string(vertices_bytes(vertices)), string(data[:]))
	testing.expect(t, !vertex_store_update(&vertex_store, &handle, data[1:]))
	vertex_store_write_dynamic_again(&vertex_store)
	testing.expect_value(t, vertices.dirty, support.Range(int){0, 200})
	testing.expect(t, vertices_needs_upload(vertices))
}

// A store drops the entries it still has, and only those, with the context's
// allocator set to its own.
@(test)
port__draw__store__a_store_drops_its_entries_with_its_own_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	Entry :: struct {
		dropped: ^int,
		box:     ^int,
	}
	destroy_entry :: proc(entry: ^Entry) {
		entry.dropped^ += 1
		free(entry.box)
	}
	allocator := context.allocator
	released := support.arc_create(release_queue_default(), release_queue_destroy)
	defer support.arc_release(released)
	values := store_default(Vertices_Key, Entry, destroy_entry, allocator)
	dropped := 0
	handles: [40]Store_Shared(Vertices_Key)
	for &handle, i in handles {
		handle = store_add(&values, Entry{&dropped, new_clone(i)}, released)
	}
	key := handles[3].holder.key
	taken, had := store_remove(&values, key)
	testing.expect(t, had && taken.box^ == 3)
	free(taken.box)
	// Its slot is empty, though it still has the key's version.
	testing.expect(t, !store_contains(&values, key))
	_, again := store_remove(&values, key)
	testing.expect(t, !again)
	it := store_values(&values)
	entries, sum := 0, 0
	for entry in store_values_next(&it) {
		entries += 1
		sum += entry.box^
	}
	testing.expect_value(t, entries, 39)
	testing.expect_value(t, sum, 40 * 39 / 2 - 3)

	{
		context.allocator = runtime.panic_allocator()
		store_clear(&values)
	}
	testing.expect_value(t, dropped, 39)
	testing.expect_value(t, len(values.chunks), 0)
	last := store_add(&values, Entry{&dropped, new(int)}, released)
	testing.expect_value(t, last.holder.key.slot, 0)
	{
		context.allocator = runtime.panic_allocator()
		store_destroy(&values)
	}
	testing.expect_value(t, dropped, 40)
	store_shared_destroy(&last)
	for &handle in handles {
		store_shared_destroy(&handle)
	}
}

// A handle prints its key, and the weak handle of no entry upgrades to none.
@(test)
port__draw__store__handles_print_their_keys :: proc(t: ^testing.T) {
	testkit.begin(t)
	values, released := store()
	defer support.arc_release(released)
	defer store_destroy(&values)
	first := store_add(&values, 0, released)
	key := first.holder.key
	store_shared_destroy(&first)
	store_remove(&values, key)
	kept := store_add(&values, 1, released)
	defer store_shared_destroy(&kept)
	second := store_add(&values, 2, released)
	defer store_shared_destroy(&second)
	text := strings.builder_make(context.temp_allocator)
	store_shared_debug_format(&text, &second)
	testing.expect_value(t, strings.to_string(text), "Shared(VerticesKey(EntryKey { slot: 1, version: 2 }))")
	testing.expect(t, kept.holder.id != 0 && kept.holder.id != second.holder.id)

	none: Weak_Shared(Vertices_Key)
	testing.expect(t, !weak_shared_is_held(&none))
	_, held := weak_shared_upgrade(&none)
	testing.expect(t, !held)
	weak_shared_destroy(&none)
}

// The order of a batch, and `release_queue_take_into`, which leaves the batch's
// storage to the queue.
@(test)
port__draw__release__a_batch_goes_dependents_first_and_leaves_its_storage :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, destroy_order(mln_gfx.Bindings_Id{}), 0)
	testing.expect_value(t, destroy_order(mln_gfx.Geometry_Id{}), 0)
	testing.expect_value(t, destroy_order(mln_gfx.Readback_Id{}), 0)
	testing.expect_value(t, destroy_order(mln_gfx.Buffer_Id{}), 1)
	testing.expect_value(t, destroy_order(mln_gfx.Texture_Id{}), 1)
	testing.expect_value(t, destroy_order(mln_gfx.Pipeline_Id{}), 2)
	testing.expect_value(t, destroy_order(mln_gfx.Sampler_Id{}), 3)
	testing.expect_value(t, destroy_order(mln_gfx.Shader_Id{}), 4)

	released := release_queue_default()
	defer release_queue_destroy(&released)
	batch := make([dynamic]Draw_Release)
	defer delete(batch)
	first := Draw_Release_Texture{mln_gfx.Texture_Id{map_ = 3}, 16}
	release_queue_push(&released, first)
	release_queue_push(&released, mln_gfx.Resource_Id(mln_gfx.Sampler_Id{map_ = 4}))
	storage := raw_data(released.releases)
	release_queue_take_into(&released, &batch)
	testing.expect_value(t, len(batch), 2)
	testing.expect(t, len(batch) == 2 && batch[0] == first)
	testing.expect(t, raw_data(batch) == storage)
	clear(&batch)
	release_queue_take_into(&released, &batch)
	testing.expect_value(t, len(batch), 0)
	testing.expect(t, raw_data(released.releases) == storage)
}

// What bindings and geometry hold keeps what others share until each of its
// clones is destroyed.
@(test)
port__draw__owned__what_is_held_is_counted :: proc(t: ^testing.T) {
	testkit.begin(t)
	released := support.arc_create(release_queue_default(), release_queue_destroy)
	defer support.arc_release(released)
	indexes := store_default(Indexes_Key, u32, nil)
	defer store_destroy(&indexes)

	handle := store_add(&indexes, 0, released)
	buffer := support.arc_create(buffer_make(mln_gfx.Buffer_Id{map_ = 3}, .Vertex, 4, released), buffer_destroy)
	defer support.arc_release(buffer)
	texture := support.arc_create(Gpu_Texture{})
	defer support.arc_release(texture)
	counts :: proc(handle: ^Index_Buffer, buffer: ^Buffer, texture: Shared_Gpu_Texture) -> [3]int {
		return {
			support.arc_strong_count(&handle.holder.arc),
			support.arc_strong_count(&buffer.arc),
			support.arc_strong_count(&texture.arc),
		}
	}
	held := [3]Held {
		store_shared_clone(&handle),
		support.arc_clone(buffer),
		Shared_Gpu_Texture(support.arc_clone(texture)),
	}
	testing.expect_value(t, counts(&handle, buffer, texture), [3]int{2, 2, 2})
	clones: [3]Held
	for &clone, i in clones {
		clone = held_clone(&held[i])
	}
	testing.expect_value(t, counts(&handle, buffer, texture), [3]int{3, 3, 3})
	for i in 0 ..< 3 {
		held_destroy(&held[i])
		held_destroy(&clones[i])
	}
	testing.expect_value(t, counts(&handle, buffer, texture), [3]int{1, 1, 1})
	store_shared_destroy(&handle)
}

// How an attribute array holds a binding's attributes: each at its offset in
// the binding's stride, as its format, from the binding's first vertex on.
@(test)
port__draw__vertex__a_binding_gives_each_attribute_its_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	released := support.arc_create(release_queue_default(), release_queue_destroy)
	defer support.arc_release(released)
	vertex_store := vertex_store_default()
	defer vertex_store_destroy(&vertex_store)
	first := vertex_store_add_dynamic(&vertex_store, [][3]f32{{1, 2, 3}, {4, 5, 6}}, released)
	defer vertex_buffer_destroy(&first)
	second := vertex_store_add_dynamic(&vertex_store, [][3]f32{{1, 2, 3}}, released)
	defer vertex_buffer_destroy(&second)
	@(static, rodata)
	layout := [2]Vertex_Attribute{{"pos", .Float2, 0}, {"data", .U_Byte4, 8}}

	binding_ := vertex_binding_of([3]f32, &first, layout[:])
	testing.expect_value(t, binding_.stride, 12)
	testing.expect_value(t, binding_.first_vertex, 0)
	binding_ = vertex_binding_starting_at(binding_, 5)
	binding_ = vertex_binding_with_buffer(binding_, &second)
	defer vertex_binding_destroy(&binding_)
	testing.expect(t, vertex_buffer_equal(&binding_.buffer, &second))
	testing.expect_value(t, support.arc_strong_count(&first.handle.holder.arc), 1)
	testing.expect_value(t, support.arc_strong_count(&second.handle.holder.arc), 2)

	attrs := attributes_of([]Vertex_Binding{binding_})
	defer vertex_attribute_array_destroy(&attrs)
	for &attribute, slot in layout {
		source := vertex_attribute_array_at(&attrs, slot)
		if !testing.expect(t, source != nil) {
			continue
		}
		shared, is_shared := &source.(Shared_Attribute)
		if !testing.expect(t, is_shared) {
			continue
		}
		testing.expect(t, vertex_buffer_equal(&shared.vertices, &second))
		testing.expect_value(t, shared.data_type, attribute.format)
		testing.expect_value(t, shared.offset, attribute.offset)
		testing.expect_value(t, shared.stride, 12)
		testing.expect_value(t, shared.vertex_offset, 5)
	}
	testing.expect(t, vertex_attribute_array_at(&attrs, 2) == nil)
	testing.expect(t, vertex_attribute_array_at(&attrs, mln_gfx.MAX_ATTRIBUTES) == nil)
	testing.expect(t, vertex_attribute_array_at(&attrs, mln_gfx.MAX_ATTRIBUTES) == nil)
}

// An array's layout is its own once it gives a slot a name or takes one away,
// and stays while its names only read other values; its least count is that of
// any slot.
@(test)
port__draw__vertex_attribute__a_layout_changes_with_the_names_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	attrs := vertex_attribute_array_make()
	defer vertex_attribute_array_destroy(&attrs)
	other := vertex_attribute_array_make()
	defer vertex_attribute_array_destroy(&other)
	testing.expect_value(t, attrs.layout, 0)
	testing.expect_value(t, vertex_attribute_array_min_count(&attrs), max(int))
	vertex_attribute_array_set_own(&attrs, "a", .Float, make([dynamic]u8, 8))
	vertex_attribute_array_set_own(&other, "a", .Float, make([dynamic]u8, 8))
	one := attrs.layout
	testing.expect(t, one != 0 && one != other.layout)
	vertex_attribute_array_set_own(&attrs, "b", .Float, make([dynamic]u8, 12))
	two := attrs.layout
	testing.expect(t, two != one)
	testing.expect_value(t, vertex_attribute_array_min_count(&attrs), 2)
	vertex_attribute_array_set_own(&attrs, "a", .Short2, make([dynamic]u8, 16))
	testing.expect_value(t, attrs.layout, two)
	testing.expect_value(t, vertex_attribute_array_min_count(&attrs), 3)
	replace_attributes(&attrs, nil)
	testing.expect(t, attrs.layout != two)
	testing.expect_value(t, vertex_attribute_array_min_count(&attrs), max(int))

	// A name counts once among the uniforms.
	uniforms: Uniforms
	for _ in 0 ..< mln_gfx.MAX_ATTRIBUTES {
		uniforms_insert(&uniforms, "a")
	}
	uniforms_insert(&uniforms, "b")
	testing.expect(t, uniforms_contains(&uniforms, "a") && uniforms_contains(&uniforms, "b"))
}

// Before vertices have a buffer, an update replaces their bytes and marks
// nothing, and neither does a failed submission; with one, the span starts at a
// run of 64 bytes, and vertices of no bytes have none.
@(test)
port__draw__vertices__an_update_marks_no_span_without_a_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	released := support.arc_create(release_queue_default(), release_queue_destroy)
	defer support.arc_release(released)
	vertex_store := vertex_store_default()
	defer vertex_store_destroy(&vertex_store)
	data: [200]u8
	dynamic_ := vertex_store_add_dynamic(&vertex_store, data[:], released)
	defer vertex_buffer_destroy(&dynamic_)
	still := vertex_store_add(&vertex_store, slice.clone_to_dynamic(data[:]), released)
	defer vertex_buffer_destroy(&still)
	data[85] = 1
	for handle in ([?]^Vertex_Buffer{&dynamic_, &still}) {
		vertices := vertex_store_get(&vertex_store, handle)
		testing.expect(t, vertex_store_update(&vertex_store, handle, data[:]))
		testing.expect(t, vertices.dirty == nil)
		testing.expect(t, slice.equal(vertices_bytes(vertices), data[:]))
		testing.expect(t, vertices_needs_upload(vertices))
	}
	vertex_store_write_dynamic_again(&vertex_store)
	vertices := vertex_store_get(&vertex_store, &dynamic_)
	testing.expect(t, vertices.dirty == nil)

	vertices.buffer = buffer_make(mln_gfx.Buffer_Id{map_ = 3}, .Vertex, len(data), released)
	data[85] = 2
	testing.expect(t, vertex_store_update(&vertex_store, &dynamic_, data[:]))
	testing.expect_value(t, vertices.dirty, support.Range(int){64, 128})
	// The bytes past the last 16 that a word compares.
	data[199] = 1
	testing.expect(t, vertex_store_update(&vertex_store, &dynamic_, data[:]))
	testing.expect_value(t, vertices.dirty, support.Range(int){64, 200})
	testing.expect(t, slice.equal(vertices_bytes(vertices), data[:]))

	empty := vertex_store_add_dynamic(&vertex_store, []u8{}, released)
	defer vertex_buffer_destroy(&empty)
	vertices = vertex_store_get(&vertex_store, &empty)
	vertices.buffer = buffer_make(mln_gfx.Buffer_Id{map_ = 4}, .Vertex, 0, released)
	vertex_store_write_dynamic_again(&vertex_store)
	testing.expect(t, vertices.dirty == nil)
}

// The bytes that the writes to `buffer` left in the test's `Fake_Gpu`. Borrowed:
// valid until the buffer is written or destroyed.
written :: proc(gpu: ^mln_gfx.Gpu, buffer: mln_gfx.Buffer_Id) -> []u8 {
	return fake_gpu_buffer_bytes(container_of(gpu, Fake_Gpu, "gpu"), buffer)
}

// The buffer that an upload of `vertices` makes or writes.
upload :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	vertices: ^Vertex_Buffer,
	loc := #caller_location,
) -> mln_gfx.Buffer_Id {
	buffer, some, err := draw_context_upload_vertices(context_, gpu, vertices)
	testing.expectf(t, err == nil && some, "uploads: %v", err, loc = loc)
	return buffer
}

// A draw's own indexes go to a buffer once, which frees them, and nothing else
// holds them; those of the store are held by what is made of them.
@(test)
port__draw__indexes__own_indexes_upload_once_and_shared_ones_are_held :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		values := [3]u16{2, 1, 513}
		own := Draw_Indexes(indexes_make(slice.clone_to_dynamic(values[:])))
		defer draw_indexes_destroy(&own)
		testing.expect(t, draw_indexes_has_data(&own, context_))
		testing.expect(t, testkit.maybe(draw_indexes_buffer(&own, context_)) == nil)
		testing.expect(t, draw_indexes_upload(&own, gpu, context_) == nil)
		buffer, made := draw_indexes_buffer(&own, context_)
		testing.expect(t, made && !draw_indexes_has_data(&own, context_))
		testing.expect_value(t, draw_indexes_len(&own, context_), 3)
		testing.expect(t, slice.equal(written(gpu, buffer)[:6], slice.reinterpret([]u8, values[:])))
		testing.expect(t, draw_indexes_upload(&own, gpu, context_) == nil)
		testing.expect_value(t, testkit.maybe(draw_indexes_buffer(&own, context_)), buffer)
		testing.expect(t, draw_indexes_held(&own) == nil)

		indexes := draw_context_add_indexes(context_, indexes_make(slice.clone_to_dynamic(values[:])))
		shared := Draw_Indexes(store_shared_clone(&indexes))
		defer draw_indexes_destroy(&shared)
		held, ok := draw_indexes_held(&shared).?
		defer held_destroy(&held)
		handle, is_indexes := &held.(Index_Buffer)
		testing.expect(t, ok && is_indexes && store_shared_equal(handle, &indexes))
		testing.expect_value(t, support.arc_strong_count(&indexes.holder.arc), 3)
		store_shared_destroy(&indexes)
	})
}

// Vertices of each alignment, which move into a vector of their own, and of none
// of those, which are copied, upload the bytes they had.
@(test)
port__draw__vertices__vertices_of_each_alignment_upload_their_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			check :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, vertices: []$V) {
				bytes_ := slice.reinterpret([]u8, vertices)
				// A capacity past the length moves too.
				list := make([dynamic]V, 0, len(vertices) + 3)
				append(&list, ..vertices)
				buffer := draw_context_add_vertices(context_, list)
				defer vertex_buffer_destroy(&buffer)
				stored := draw_context_vertices(context_, &buffer)
				testing.expect(t, stored != nil && slice.equal(vertices_bytes(stored), bytes_))
				testing.expect_value(t, stored.count, len(vertices))
				testing.expect_value(t, stored.vertex_size, size_of(V))
				id := upload(t, gpu, context_, &buffer)
				testing.expect(t, slice.equal(written(gpu, id)[:len(bytes_)], bytes_))
				testing.expect(t, !vertices_needs_upload(stored) && len(vertices_bytes(stored)) == 0)
			}
			check(t, gpu, context_, [][4]u8{{1, 2, 3, 4}, {5, 6, 7, 8}})
			check(t, gpu, context_, [][3]i16{{1, 2, 3}, {4, 5, 6}, {7, 8, 9}})
			check(t, gpu, context_, [][2]f32{{1.5, 2.5}, {-3.5, 4.5}})
			check(t, gpu, context_, [][3]f64{{1.5, 2.5, 3.5}, {4.5, 5.5, 6.5}})
			check(t, gpu, context_, []u128{1 << 100, 3})
		},
	)
}

// An update writes over the buffer the first upload made: also one of vertices
// that aren't dynamic, whose bytes that upload freed. Vertices without bytes
// make no buffer, and a handle of none of the store's fails.
@(test)
port__draw__vertices__an_update_writes_over_the_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			still := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{1, 2}, {3, 4}}))
			defer vertex_buffer_destroy(&still)
			made := upload(t, gpu, context_, &still)
			updated := [2][2]i16{{5, 6}, {7, 8}}
			testing.expect(t, draw_context_update_vertices(context_, &still, updated[:]))
			stored := draw_context_vertices(context_, &still)
			testing.expect(t, vertices_needs_upload(stored))
			testing.expect_value(t, upload(t, gpu, context_, &still), made)
			testing.expect(t, slice.equal(written(gpu, made), slice.reinterpret([]u8, updated[:])))
			testing.expect(t, !vertices_needs_upload(stored))

			changing := draw_context_add_dynamic_vertices(context_, [][2]i16{{1, 2}, {3, 4}})
			defer vertex_buffer_destroy(&changing)
			made = upload(t, gpu, context_, &changing)
			testing.expect(t, draw_context_update_vertices(context_, &changing, updated[:]))
			// A range past the bytes.
			vertices := draw_context_vertices(context_, &changing)
			vertices.dirty = support.Range(int){0, 9}
			_, _, err := draw_context_upload_vertices(context_, gpu, &changing)
			testing.expect(t, err == mln_gfx.Gpu_Error_Invalid("a dirty range out of bounds"))
			vertices.dirty = support.Range(int){0, 8}
			testing.expect_value(t, upload(t, gpu, context_, &changing), made)
			testing.expect(t, slice.equal(written(gpu, made), slice.reinterpret([]u8, updated[:])))

			empty := draw_context_add_vertices(context_, make([dynamic][2]i16))
			defer vertex_buffer_destroy(&empty)
			some: bool
			_, some, err = draw_context_upload_vertices(context_, gpu, &empty)
			testing.expect(t, !some && err == nil)
			testing.expect(t, !vertices_needs_upload(draw_context_vertices(context_, &empty)))

			vertex_store_clear(&context_.vertices)
			_, some, err = draw_context_upload_vertices(context_, gpu, &still)
			testing.expect(t, !some && err == mln_gfx.Gpu_Error_Unknown_Id("vertices"))
			testing.expect(t, !draw_context_update_vertices(context_, &still, updated[:]))
		},
	)
}

// A program's attributes, of which Mercator's variant doesn't read "height",
// which stands on terrain.
upload_test_attributes := [4]mln_gfx.Attribute {
	{"pos", .Short2, mln_gfx.Variants_All{}},
	{"height", .Float, mln_gfx.Variants_Standing{}},
	{"data", .Float2, mln_gfx.Variants_All{}},
	{"color", .Float4, mln_gfx.Variants_All{}},
}

upload_test_program := mln_gfx.Program {
	name    = "UploadTestProgram",
	sources = mln_gfx.SOURCES_NONE,
}

// A draw's bindings: those of the attributes its shader's variant reads, from
// what the draw has of their names, or a buffer of default values, which change
// only where the draw reads something else.
@(test)
port__draw__upload__bindings_are_those_the_shader_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			Draw :: struct {
				gpu:       ^mln_gfx.Gpu,
				context_:  ^Draw_Context,
				overrides: Vertex_Attribute_Array,
				slots:     Attribute_Slots,
				bindings:  Attribute_Binding_Array,
			}
			// Whether the draw's update changes a binding.
			update :: proc(t: ^testing.T, draw: ^Draw, loc := #caller_location) -> bool {
				shader := mln_gfx.Shader_Key {
					program = &upload_test_program,
				}
				state := Attribute_Binding_State{&draw.overrides, &draw.slots, &draw.bindings}
				changed, err := update_attribute_bindings(
					draw.gpu,
					draw.context_,
					&shader,
					upload_test_attributes[:],
					2,
					state,
				)
				testing.expectf(t, err == nil, "%v", err, loc = loc)
				testing.expect_value(t, len(draw.bindings), 4, loc = loc)
				testing.expect(t, draw.bindings[1] == nil, "bound what the variant doesn't read", loc = loc)
				return changed
			}
			set_pos :: proc(draw: ^Draw, vertices: ^Vertex_Buffer, shared: Shared_Attribute) {
				shared := shared
				shared.vertices = vertex_buffer_clone(vertices)
				vertex_attribute_array_set(&draw.overrides, "pos", shared)
			}

			first := draw_context_add_dynamic_vertices(context_, [][4]i16{{1, 2, 3, 4}, {5, 6, 7, 8}, {9, 9, 9, 9}})
			defer vertex_buffer_destroy(&first)
			second := draw_context_add_vertices(context_, slice.clone_to_dynamic([][4]i16{{1, 1, 1, 1}, {}, {}}))
			defer vertex_buffer_destroy(&second)
			draw := Draw {
				gpu       = gpu,
				context_  = context_,
				overrides = vertex_attribute_array_make(),
				bindings  = make(Attribute_Binding_Array),
			}
			defer {
				for &bound in draw.bindings {
					if binding_, ok := &bound.?; ok {
						attribute_binding_destroy(binding_)
					}
				}
				delete(draw.bindings)
				vertex_attribute_array_destroy(&draw.overrides)
			}
			place := Shared_Attribute {
				data_type     = .Short2,
				offset        = 4,
				vertex_offset = 1,
				stride        = 8,
			}
			set_pos(&draw, &first, place)
			data := [2][2]f32{{1, 2}, {3, 4}}
			data_bytes := slice.reinterpret([]u8, data[:])
			vertex_attribute_array_set_own(&draw.overrides, "height", .Float, make([dynamic]u8, 8))
			vertex_attribute_array_set_own(&draw.overrides, "data", .Float2, slice.clone_to_dynamic(data_bytes))
			own := vertex_attribute_array_at(&draw.overrides, 2)
			testing.expect(t, attribute_source_needs_upload(own, context_))
			testing.expect(t, attribute_source_needs_upload(vertex_attribute_array_at(&draw.overrides, 0), context_))

			testing.expect(t, update(t, &draw))
			testing.expect(t, !attribute_source_needs_upload(own, context_))
			testing.expect(t, vertex_attribute_array_has_own(&draw.overrides))
			pos, has_pos := &draw.bindings[0].?
			testing.expect(t, has_pos)
			testing.expect_value(t, pos.buffer, upload(t, gpu, context_, &first))
			testing.expect_value(t, pos.attribute, Attribute_Descriptor{.Short2, 4})
			testing.expect_value(t, pos.vertex_stride, 8)
			testing.expect_value(t, pos.vertex_offset, 1)
			held, holds := &pos.held.?
			testing.expect(t, holds)
			vertices, holds_vertices := &held.(Store_Shared(Vertices_Key))
			testing.expect(t, holds_vertices && store_shared_equal(vertices, &first.handle))
			bound, has_bound := &draw.bindings[2].?
			testing.expect(t, has_bound && bound.held == nil)
			testing.expect(t, slice.equal(written(gpu, bound.buffer), data_bytes))
			testing.expect_value(t, bound.attribute, Attribute_Descriptor{.Float2, 0})
			testing.expect_value(t, bound.vertex_stride, 8)
			testing.expect_value(t, bound.vertex_offset, 0)
			color, has_color := &draw.bindings[3].?
			testing.expect(t, has_color && color.held != nil)
			testing.expect_value(t, color.attribute, Attribute_Descriptor{.Float4, 0})
			testing.expect_value(t, color.vertex_stride, 16)
			ones: [8]f32 = 1.0
			testing.expect(t, slice.equal(written(gpu, color.buffer), slice.reinterpret([]u8, ones[:])))

			// Nothing changed; "height", which waits for its upload, isn't read.
			testing.expect(t, !update(t, &draw))
			testing.expect(t, !needs_upload(context_, &draw.overrides, &draw.slots))
			testing.expect(t, draw_context_update_vertices(context_, &first, [][4]i16{{}, {}, {}}))
			testing.expect(t, needs_upload(context_, &draw.overrides, &draw.slots))
			testing.expect(t, !update(t, &draw))
			testing.expect(t, !needs_upload(context_, &draw.overrides, &draw.slots))

			// Each part of a place is another binding, once.
			place.offset = 0
			set_pos(&draw, &first, place)
			testing.expect(t, update(t, &draw))
			place.data_type = .U_Short2
			set_pos(&draw, &first, place)
			testing.expect(t, update(t, &draw))
			place.stride = 4
			set_pos(&draw, &first, place)
			testing.expect(t, update(t, &draw))
			place.vertex_offset = 0
			set_pos(&draw, &first, place)
			testing.expect(t, update(t, &draw))
			set_pos(&draw, &second, place)
			testing.expect(t, update(t, &draw))
			testing.expect(t, !update(t, &draw))
			pos, _ = &draw.bindings[0].?
			testing.expect_value(t, pos.attribute, Attribute_Descriptor{.U_Short2, 0})
			testing.expect_value(t, pos.vertex_stride, 4)
			testing.expect_value(t, pos.vertex_offset, 0)
			testing.expect_value(t, pos.buffer, upload(t, gpu, context_, &second))
			// What the replaced bindings held is given up.
			testing.expect_value(t, support.arc_strong_count(&first.handle.holder.arc), 1)

			// Other names in the slots: "data" is gone, and "unread" has its slot;
			// "color" has no values, which leaves it the default.
			empty := draw_context_add_vertices(context_, make([dynamic][4]f32))
			defer vertex_buffer_destroy(&empty)
			kept := vertex_binding_make(&second, 8, slice.clone_to_dynamic([]Vertex_Attribute{{"pos", .Short2, 0}}))
			defer vertex_binding_destroy(&kept)
			replace_attributes(&draw.overrides, {&kept})
			vertex_attribute_array_set_own(&draw.overrides, "x", .Float, make([dynamic]u8, 8))
			vertex_attribute_array_set_own(&draw.overrides, "unread", .Float, make([dynamic]u8, 8))
			vertex_attribute_array_set(
				&draw.overrides,
				"color",
				shared_attribute_make(vertex_buffer_clone(&empty), .Float3, 0, 16),
			)
			testing.expect_value(t, testkit.maybe(vertex_attribute_array_slot_of(&draw.overrides, "unread")), 2)
			testing.expect(t, update(t, &draw))
			bound, has_bound = &draw.bindings[2].?
			testing.expect(t, has_bound && bound.held != nil)
			testing.expect_value(t, bound.attribute, Attribute_Descriptor{.Float2, 0})
			testing.expect(t, slice.equal(written(gpu, bound.buffer), slice.reinterpret([]u8, ones[:4])))
			color, _ = &draw.bindings[3].?
			testing.expect_value(t, color.attribute, Attribute_Descriptor{.Float4, 0})
			testing.expect(t, color.held != nil)
			testing.expect(t, !update(t, &draw))
		},
	)
}
