#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

@(test)
tile_store__dem__tests__non_wrapping_world_does_not_wrap_dem_neighbors_across_horizontal_edges :: proc(t: ^testing.T) {
	testkit.begin(t)
	Neighbor :: struct {
		offset: Offset,
		id:     Data_Tile_ID,
	}
	collect :: proc(id: Data_Tile_ID, wraps: bool) -> []Neighbor {
		found := make([dynamic]Neighbor, context.temp_allocator)
		it := neighbors(id, wraps)
		for offset, neighbor in neighbors_next(&it) {
			append(&found, Neighbor{offset, neighbor})
		}
		return found[:]
	}
	// Whether a neighbour is at `dx`, and at column `x` if that is given.
	any_at :: proc(found: []Neighbor, dx: i8, x: Maybe(u32)) -> bool {
		for n in found {
			if n.offset.dx == dx && (x == nil || n.id.canonical.x == x.?) {
				return true
			}
		}
		return false
	}

	west_edge := data_tile_id_from_zxy(2, 0, 1)
	wrapped := collect(west_edge, true)
	bounded := collect(west_edge, false)
	testing.expect(t, any_at(wrapped, -1, 3))
	testing.expect(t, !any_at(bounded, -1, nil))
	for n in bounded {
		testing.expect(t, n.id.canonical.x <= 1)
	}

	east_edge := data_tile_id_from_zxy(2, 3, 1)
	testing.expect(t, any_at(collect(east_edge, true), 1, 0))
	testing.expect(t, !any_at(collect(east_edge, false), 1, nil))
}

// The neighbours row by row from the north-west, at the tile's overscaled zoom.
@(test)
port__tile_store__dem__neighbors_go_row_by_row :: proc(t: ^testing.T) {
	testkit.begin(t)
	Neighbor :: struct {
		dx, dy: i8,
		x, y:   u32,
	}
	Case :: struct {
		id:       Data_Tile_ID,
		wraps:    bool,
		expected: []Neighbor,
	}
	west := data_tile_id_with_zxy(5, 2, 0, 1)
	// What a source with a `minzoom` past 32 can make a view need.
	deep := Data_Tile_ID {
		overscaled_z = 40,
		canonical = {z = 40, x = 7, y = 0},
	}
	cases := [?]Case {
		{
			west,
			true,
			{
				{-1, -1, 3, 0},
				{0, -1, 0, 0},
				{1, -1, 1, 0},
				{-1, 0, 3, 1},
				{1, 0, 1, 1},
				{-1, 1, 3, 2},
				{0, 1, 0, 2},
				{1, 1, 1, 2},
			},
		},
		{west, false, {{0, -1, 0, 0}, {1, -1, 1, 0}, {1, 0, 1, 1}, {0, 1, 0, 2}, {1, 1, 1, 2}}},
		{
			data_tile_id_from_zxy(1, 1, 1),
			true,
			{{-1, -1, 0, 0}, {0, -1, 1, 0}, {1, -1, 0, 0}, {-1, 0, 0, 1}, {1, 0, 0, 1}},
		},
		{data_tile_id_from_zxy(0, 0, 0), true, {}},
		{deep, true, {{-1, 0, 6, 0}, {1, 0, 8, 0}, {-1, 1, 6, 1}, {0, 1, 7, 1}, {1, 1, 8, 1}}},
	}
	for c_ in cases {
		it := neighbors(c_.id, c_.wraps)
		count := 0
		for offset, id in neighbors_next(&it) {
			if testing.expect(t, count < len(c_.expected)) {
				want := c_.expected[count]
				testing.expect_value(t, offset, Offset{want.dx, want.dy})
				canonical := mln_style.Canonical_Tile_ID {
					z = c_.id.canonical.z,
					x = want.x,
					y = want.y,
				}
				testing.expect_value(t, id, Data_Tile_ID{c_.id.overscaled_z, canonical})
			}
			count += 1
		}
		testing.expect_value(t, count, len(c_.expected))
	}
}

// Two DEMs trade their facing edges, and count it only when a pixel changed.
@(test)
port__tile_store__dem__a_pair_fills_each_others_border :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem_of :: proc(t: ^testing.T, value: u8) -> Contents {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
		defer mln_style.bitmap_image_destroy(&image)
		for &byte_ in image.data {
			byte_ = value
		}
		dem, err := dem_data_make(&image, mln_style.Raster_Encoding_Mapbox{})
		testing.expect(t, err == nil)
		return dem_contents_make(dem)
	}
	// The first byte of a pixel, by its place in the tile without its border.
	pixel_at :: proc(contents: ^Dem_Contents, x, y: int) -> u8 {
		image := &contents.dem.image.premultiplied_image
		return image.data[((y + 2) * int(image.size.width) + x + 2) * 4]
	}
	// The west tile, and its neighbour to the south-east.
	low, high := dem_of(t, 1), dem_of(t, 2)
	defer contents_destroy(&low)
	defer contents_destroy(&high)
	low_dem, high_dem := &low.(Dem_Contents), &high.(Dem_Contents)
	testing.expect(t, Image_Id(low_dem.id) != Image_Id(high_dem.id))
	testing.expect(t, dem_contents_has_data(low_dem))
	low_pixel, high_pixel := pixel_at(low_dem, 0, 0), pixel_at(high_dem, 0, 0)
	testing.expect(t, low_pixel != high_pixel)

	for _ in 0 ..< 2 {
		backfill_pair(&low, &high, {dx = 1, dy = 1})
		testing.expect_value(t, low_dem.generation, 1)
		testing.expect_value(t, high_dem.generation, 1)
	}
	testing.expect_value(t, pixel_at(low_dem, 4, 4), high_pixel)
	testing.expect_value(t, pixel_at(low_dem, -1, -1), low_pixel)
	testing.expect_value(t, pixel_at(low_dem, 4, 0), low_pixel)
	testing.expect_value(t, pixel_at(high_dem, -1, -1), low_pixel)
	testing.expect_value(t, pixel_at(high_dem, 4, 4), high_pixel)
	whole: Tile_Mask = Tile_Mask_Whole{}
	empty: Tile_Mask = Tile_Mask_Empty{}
	testing.expect_value(t, contents_stamp(&low, View_Place_Own{}, &whole), Made_From{low_dem.id, {0, 1}})
	testing.expect_value(t, contents_stamp(&low, View_Place_Own{}, &empty), Made_From{low_dem.id, {1, 1}})
	testing.expect_value(t, contents_stamp(&low, int(0), &whole), nil)

	// A tile without data has no edge to give.
	none: Contents = Contents_Empty{}
	backfill_pair(&low, &none, {dx = 0, dy = 1})
	backfill_pair(&none, &low, {dx = 0, dy = 1})
	testing.expect_value(t, low_dem.generation, 1)
}

// The tests from here on are of the tile store's other files: what a proc that
// replaces a union variant destroys and keeps.

in_flight :: proc(superseded: ^In_Flight_Superseded) -> In_Flight {
	return {id = Job_Id_Tile{generation = 1}, superseded = support.arc_clone(superseded)}
}

@(test)
port__tile_store__loading__parent_zooms_count_down_to_the_lowest :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		stand_in:      Stand_In,
		zoom:          u8,
		source_min:    u8,
		max_overscale: Maybe(u8),
		// The first and the last zoom, and their number.
		first, last:   u8,
		count:         int,
	}
	for c_ in ([?]Case{{Stand_In_Normal{}, 5, 2, nil, 4, 2, 3}, {Stand_In_Normal{}, 5, 2, 1, 4, 4, 1}, {Stand_In_Normal{}, 5, 2, 9, 4, 2, 3}, {Stand_In_Missing{}, 5, 0, nil, 4, 0, 5}, {Stand_In_Missing{lowest_zoom = 3}, 5, 2, nil, 4, 3, 2}, {Stand_In_Missing{lowest_zoom = 1}, 5, 2, nil, 4, 2, 3}, {Stand_In_Missing{lowest_zoom = 7}, 5, 2, nil, 0, 0, 0}, {Stand_In_Normal{}, 2, 2, nil, 0, 0, 0}}) {
		it := stand_in_parent_zooms(c_.stand_in, c_.zoom, c_.source_min, c_.max_overscale)
		first, last: u8
		count := 0
		for zoom in stand_in_parent_zooms_next(&it) {
			if count == 0 {
				first = zoom
			}
			last = zoom
			count += 1
		}
		testing.expect_value(t, [3]int{int(first), int(last), count}, [3]int{int(c_.first), int(c_.last), c_.count})
	}
}

@(test)
port__tile_store__loading__load_starts_unwanted_and_settles :: proc(t: ^testing.T) {
	testkit.begin(t)
	load := tile_store_loading_load_make()
	defer tile_store_loading_load_destroy(&load)
	testing.expect_value(t, request_order_get(&load.order), max(u32))
	tile_store_loading_load_set_order(&load, tile_load_order_ideal(max(int)))
	testing.expect_value(t, request_order_get(&load.order), u32(3 << 24) - 1)
	tile_store_loading_load_set_order(&load, tile_load_order_coarse(7))
	testing.expect_value(t, request_order_get(&load.order), u32(1 << 24) + 7)
	testing.expect_value(t, tile_store_loading_load_necessity(&load), Tile_Necessity.Optional)
	testing.expect(t, !tile_store_loading_load_awaits(&load, 0))
	load.current = 3
	testing.expect(t, tile_store_loading_load_awaits(&load, 3) && !tile_store_loading_load_awaits(&load, 4))
	testing.expect(t, !tile_store_loading_load_is_settled(&load))
	load.status = Load_Status_Failed {
		retrying = true,
	}
	testing.expect(t, tile_store_loading_load_is_settled(&load))
	testing.expect(t, tile_store_loading_load_is_failed_retrying(&load))
	load.status = Load_Status_Ready{}
	testing.expect(t, !tile_store_loading_load_is_failed_retrying(&load))
	testing.expect(t, tile_times_is_usable(&load.times, 10))
	load.times.usable_until = Timestamp(10)
	testing.expect(t, tile_times_is_usable(&load.times, 9) && !tile_times_is_usable(&load.times, 10))
}

@(test)
port__tile_store__pipeline__decode_keeps_the_job_in_flight_and_drops_its_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_wire.shared_bytes_create(make([dynamic]u8, 4))
	defer support.arc_release(image)
	superseded := support.arc_create(In_Flight_Superseded{})
	defer support.arc_release(superseded)

	pipeline := pipeline_make(.Dem, mln_style.Raster_Encoding_Terrarium{}, 1, {})
	defer pipeline_destroy(&pipeline)
	testing.expect(t, pipeline_layout(&pipeline) == nil && !pipeline_is_active(&pipeline))
	decode := &pipeline.(Decode)
	testing.expect(t, decode.dem == mln_style.Raster_Encoding(mln_style.Raster_Encoding_Terrarium{}))

	decode_queue(decode, 2, support.arc_clone(image))
	testing.expect_value(t, pipeline_generation(&pipeline), 2)
	testing.expect(t, pipeline_has_work(&pipeline) && pipeline_is_active(&pipeline))
	testing.expect(t, pipeline_in_flight(&pipeline) == nil)
	// A new image drops the one that waited.
	decode_queue(decode, 3, support.arc_clone(image))
	testing.expect_value(t, support.arc_strong_count(image), 2)

	decode_work_destroy(&decode.work)
	decode.work = Decode_Work_Running {
		job   = in_flight(superseded),
		image = support.arc_clone(image),
	}
	testing.expect(t, !pipeline_has_work(&pipeline) && pipeline_is_active(&pipeline))
	decode_queue(decode, 4, support.arc_clone(image))
	testing.expect(t, sync.atomic_load_explicit(&superseded.superseded, .Relaxed))
	testing.expect_value(t, support.arc_strong_count(superseded), 2)
	testing.expect_value(t, support.arc_strong_count(image), 2)
	testing.expect_value(t, pipeline_in_flight(&pipeline).superseded, superseded)
	testing.expect(t, pipeline_is_active(&pipeline))
	decode_clear_work(decode, 5)
	testing.expect_value(t, support.arc_strong_count(image), 1)
	testing.expect(t, pipeline_in_flight(&pipeline) != nil && !pipeline_is_active(&pipeline))

	pipeline_destroy(&pipeline)
	testing.expect_value(t, support.arc_strong_count(superseded), 1)
}

@(test)
port__tile_store__pipeline__layout_keeps_the_job_in_flight_and_drops_its_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	superseded := support.arc_create(In_Flight_Superseded{})
	defer support.arc_release(superseded)

	pipeline := pipeline_make(.Geometry, {}, 1, {})
	defer pipeline_destroy(&pipeline)
	layout := pipeline_layout(&pipeline)
	layout_queue(layout, 2)
	testing.expect_value(t, pipeline_generation(&pipeline), 2)
	// Without data and a style, a layout waits for them.
	testing.expect(t, pipeline_is_active(&pipeline) && !pipeline_has_work(&pipeline))
	testing.expect(t, layout_dependencies(layout) == nil)
	style_ := support.arc_create(Source_Style{})
	layout.style = style_
	testing.expect(t, !pipeline_has_work(&pipeline))
	layout.data = Loaded_Geometry {
		data = mvt_tile_create(mln_wire.shared_bytes_create(make([dynamic]u8, 1))),
	}
	testing.expect(t, pipeline_has_work(&pipeline))
	layout.style = nil
	testing.expect(t, !pipeline_has_work(&pipeline))
	layout.style = style_

	layout.work = Running {
		job      = in_flight(superseded),
		known    = dependencies_default(),
		answer   = answer_default(),
		aux_keys = make([dynamic]Data_Key, 1),
	}
	running := &layout.work.(Running)
	testing.expect(t, layout_dependencies(layout) == &running.known.?)
	layout_clear_work(layout, 3)
	testing.expect(t, sync.atomic_load_explicit(&superseded.superseded, .Relaxed))
	testing.expect_value(t, support.arc_strong_count(superseded), 2)
	testing.expect(t, !pipeline_is_active(&pipeline) && pipeline_in_flight(&pipeline) != nil)
	testing.expect(t, layout_dependencies(layout) == nil)
	layout_queue(layout, 4)
	testing.expect(t, pipeline_is_active(&pipeline))
	testing.expect_value(t, pipeline_in_flight(&pipeline).superseded, superseded)
	layout_clear_work(layout, 5)
	testing.expect(t, !pipeline_is_active(&pipeline) && pipeline_in_flight(&pipeline) != nil)

	layout_work_destroy(&layout.work)
	testing.expect_value(t, support.arc_strong_count(superseded), 1)
	layout.work = Running {
		job = in_flight(superseded),
	}
	layout_queue(layout, 6)
	testing.expect(t, pipeline_is_active(&pipeline) && !pipeline_has_work(&pipeline))
	testing.expect_value(t, support.arc_strong_count(superseded), 2)
	layout_work_destroy(&layout.work)
	layout.work = Resume {
		known  = dependencies_default(),
		answer = answer_default(),
	}
	testing.expect(t, pipeline_has_work(&pipeline) && layout_dependencies(layout) != nil)
	layout_clear_work(layout, 7)
	testing.expect(t, !pipeline_is_active(&pipeline) && pipeline_in_flight(&pipeline) == nil)
}

@(test)
port__tile_store__pipeline__outdated_by_images_that_came_or_went :: proc(t: ^testing.T) {
	testkit.begin(t)
	set_of :: proc(ids: ..string) -> mln_style.Sorted_Set(string) {
		return mln_style.sorted_set_from_slice(ids, nil, nil, context.temp_allocator)
	}
	none, a, ab := set_of(), set_of("a"), set_of("a", "b")
	deps := dependencies_default()
	deps.images[strings.clone("a")] = image_request(.Icon)
	mln_style.sorted_set_insert(&deps.unavailable_images, strings.clone("b"))
	needs: Job_Result = deps
	defer dependencies_destroy(&needs.(Dependencies))
	testing.expect(t, !outdated_by(&needs, &a, &a))
	testing.expect(t, outdated_by(&needs, &a, &ab)) // b came
	testing.expect(t, outdated_by(&needs, &a, &none)) // a went
	testing.expect(t, !outdated_by(&needs, &none, &none))
	missed: Job_Result = Job_Result_Needs_Data{}
	testing.expect(t, !outdated_by(&missed, &a, &none))
}

@(test)
port__tile_store__inbox__drops_what_no_one_takes_and_wakes_for_the_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	Counts :: struct {
		dropped, woken: int, // atomic
	}
	counts: Counts
	load :: proc(counts: ^Counts) -> Tile_Event {
		return Tile_Event_Load{load = 1, reply = support.erased_make(counts, proc(value: ^^Counts) {
					sync.atomic_add_explicit(&value^.dropped, 1, .Relaxed)
				}, support.process_allocator())}
	}
	expect_counts :: proc(t: ^testing.T, counts: ^Counts, dropped, woken: int, loc := #caller_location) {
		testing.expect_value(t, sync.atomic_load_explicit(&counts.dropped, .Relaxed), dropped, loc = loc)
		testing.expect_value(t, sync.atomic_load_explicit(&counts.woken, .Relaxed), woken, loc = loc)
	}
	inbox := inbox_make(support.arc_closure_create(&counts, proc(env: rawptr) {
			sync.atomic_add_explicit(&(^^Counts)(env)^.woken, 1, .Relaxed)
		}))
	defer inbox_destroy(&inbox)
	sender := inbox_sender_clone(&inbox.sender)
	defer inbox_sender_destroy(&sender)

	inbox_sender_send(&sender, load(&counts))
	inbox_sender_send(&sender, Tile_Workers_Lane(3))
	inbox_sender_send(&sender, load(&counts))
	expect_counts(t, &counts, 0, 3)
	event, ok := inbox_next(&inbox)
	testing.expect(t, ok)
	tile_event_destroy(&event)
	tile_event_destroy(&event)
	expect_counts(t, &counts, 1, 3)
	event, ok = inbox_next(&inbox)
	lane, is_lane := event.(Tile_Workers_Lane)
	testing.expect(t, ok && is_lane && lane == 3)

	// The inbox drops the event it still has; an event sent after wakes no one.
	inbox_destroy(&inbox)
	expect_counts(t, &counts, 2, 3)
	inbox_sender_send(&sender, load(&counts))
	expect_counts(t, &counts, 3, 3)
}

@(test)
port__tile_store__raster__crosses_and_rejects_unknown_tags :: proc(t: ^testing.T) {
	testkit.begin(t)
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 1})
	pixels.data[3] = 7
	image := raster_image_from_premultiplied_image(pixels)
	defer raster_image_destroy(&image)
	shared := image.(^mln_style.Shared_Premultiplied_Image)
	w := mln_wire.writer_make()
	raster_image_write(&image, &w)
	bytes_, write_err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect(t, write_err == nil && bytes_[0] == 0)

	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := raster_image_read(Raster_Image, &r)
	defer raster_image_destroy(&read)
	testing.expect(t, ok && read != image && raster_image_equal(&read, &image))
	testing.expect_value(t, raster_image_size(&read), mln_style.Size{2, 1})
	testing.expect_value(t, raster_image_pixels(&read).data[3], 7)

	bytes_[0] = 2
	bad := mln_wire.Reader {
		bytes = bytes_[:],
	}
	_, ok = raster_image_read(Raster_Image, &bad)
	testing.expect(t, !ok)

	contents: Contents = raster_contents_make(raster_image_clone(&image))
	testing.expect_value(t, support.arc_strong_count(shared), 2)
	whole: Tile_Mask = Tile_Mask_Whole{}
	empty: Tile_Mask = Tile_Mask_Empty{}
	id := contents.(Raster_Contents).id
	testing.expect_value(t, contents_stamp(&contents, View_Place_Own{}, &whole), Made_From{id, {0, 0}})
	testing.expect_value(t, contents_stamp(&contents, View_Place_Own{}, &empty), Made_From{id, {1, 0}})
	testing.expect_value(t, contents_stamp(&contents, int(0), &whole), nil)
	testing.expect(t, contents_geometry(&contents) == nil)
	contents_destroy(&contents)
	contents_destroy(&contents)
	testing.expect_value(t, support.arc_strong_count(shared), 1)
}

// What `answer_trimmed` keeps, whose leases hold only the bins it names.
@(test)
port__tile_store__contents__trimmed_keeps_what_the_dependencies_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	font_stack := make(Font_Stack)
	defer font_stack_destroy(&font_stack)
	append(&font_stack, strings.clone("Font"))

	stack_glyphs := glyphs_default()
	for code in ([?]u16{65, 66}) {
		glyph := support.arc_create(
			Glyph {
				id = Glyph_ID{code = code},
				bitmap = mln_style.bitmap_image_make(mln_style.Exclusive, {8, 8}),
				metrics = {width = 8, height = 8},
			},
			glyph_destroy,
		)
		mln_style.sorted_map_insert(&stack_glyphs, glyph.id, glyph)
	}
	glyphs := glyph_map_default()
	defer mln_style.sorted_map_destroy(&glyphs)
	mln_style.sorted_map_insert(&glyphs, font_stack_hash(&font_stack), stack_glyphs)
	glyph_page := atlas_pack_glyphs(&atlas, &glyphs)
	defer glyph_page_destroy(&glyph_page)

	images := image_map_make()
	defer mln_style.sorted_map_destroy(&images)
	for id in ([?]string{"a", "b"}) {
		image, err := mln_style.style_image_make(
			strings.clone(id),
			mln_style.bitmap_image_make(mln_style.Premultiplied, {16, 16}),
			1.0,
			false,
			{},
			{},
			nil,
			nil,
			nil,
		)
		testing.expect(t, err == nil)
		mln_style.sorted_map_insert(
			&images,
			strings.clone(id),
			support.arc_create(image, mln_style.style_image_destroy),
		)
	}
	image_page := dynamic_texture_atlas_pack_images(&atlas, &images, &images)
	defer image_page_destroy(&image_page)

	resolved := resolved_default()
	resolved_destroy(&resolved)
	resolved = resolved_default()
	delete(resolved.icons)
	delete(resolved.patterns)
	glyph_positions_destroy(&resolved.glyphs)
	resolved.glyphs, glyph_page.positions = glyph_page.positions, {}
	resolved.icons, image_page.icons = image_page.icons, nil
	resolved.patterns, image_page.patterns = image_page.patterns, nil
	for id in ([?]string{"gone", "other"}) {
		mln_style.sorted_set_insert(&resolved.missing_images, strings.clone(id))
	}
	answer := answer_default()
	defer answer_destroy(&answer)
	support.arc_release(answer.resolved)
	answer.resolved = support.arc_create(resolved, resolved_destroy)

	deps := dependencies_default()
	defer dependencies_destroy(&deps)
	// Without atlases there is nothing to cut down.
	_, ok := answer_trimmed(&answer, &deps, &atlas)
	testing.expect(t, !ok)
	answer.atlases = support.arc_create(
		Tile_Atlases{glyphs = glyph_page.lease, images = image_page.lease, contents_allocator = context.allocator},
		tile_atlases_destroy,
	)
	glyph_page.lease, image_page.lease = {}, {}

	// The second is not among the resolved.
	glyph_dependencies_record_pbf_glyphs(&deps.glyphs, &font_stack, 0, {{code = 66}, {code = 67}})
	deps.images[strings.clone("a")] = image_request(.Icon)
	deps.images[strings.clone("gone")] = image_request(.Icon)

	trimmed, cut := answer_trimmed(&answer, &deps, &atlas)
	if !testing.expect(t, cut) {
		return
	}
	defer answer_destroy(&trimmed)
	kept_glyphs, has_stack := mln_style.sorted_map_get(&trimmed.resolved.glyphs.glyphs, font_stack_hash(&font_stack))
	testing.expect(t, has_stack && mln_style.sorted_map_len(kept_glyphs) == 1)
	testing.expect(t, mln_style.sorted_map_contains_key(kept_glyphs, Glyph_ID{code = 66}))
	testing.expect(t, len(trimmed.resolved.icons) == 1 && "a" in trimmed.resolved.icons)
	testing.expect(t, len(trimmed.resolved.patterns) == 0 && len(trimmed.atlases.pattern_positions) == 0)
	testing.expect_value(t, mln_style.sorted_set_len(&trimmed.resolved.missing_images), 1)
	testing.expect_value(t, len(trimmed.atlases.glyphs.uses), 1)
	testing.expect_value(t, len(trimmed.atlases.images.uses), 1)
	testing.expect_value(t, trimmed.atlases.images.page, answer.atlases.images.page)

	clone := answer_clone(&trimmed)
	defer answer_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(trimmed.resolved), 2)
	// It holds nothing else, so there is nothing more to cut.
	_, cut = answer_trimmed(&clone, &deps, &atlas)
	testing.expect(t, !cut)
}

// The features of a source query are those of the layers it names, each with its
// layer; without any it warns.
@(test)
port__tile_store__contents__source_query_names_its_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	data := Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes()))))
	contents := Geometry_Contents {
		result = {
			feature_index = support.arc_create(
				feature_index_feature_index_builder_finish(feature_index_builder_make(data)),
				query_feature_index_destroy,
			),
		},
	}
	defer support.arc_release(contents.result.feature_index)
	layer, some, layer_err := tile_tile_data_layer(&data, "water")
	defer tile_layer_destroy(&layer)
	if !testing.expect(t, layer_err == nil && some && tile_layer_len(&layer) > 0) {
		return
	}

	query :: proc(
		contents: ^Geometry_Contents,
		names: Maybe([dynamic]string),
		filter: Maybe(mln_style.Filter) = nil,
	) -> (
		[dynamic]Tile_Feature,
		bool,
	) {
		result := make([dynamic]Tile_Feature)
		options := Source_Query_Options {
			source_layers = names,
			filter        = filter,
		}
		id := data_tile_id_from_zxy(0, 0, 0)
		err := geometry_contents_query_source_features(contents, id, &result, &options, nil, &mln_style.mercator)
		return result, err == nil
	}
	features_destroy :: proc(features: ^[dynamic]Tile_Feature) {
		support.destroy_all(features[:], tile_feature_destroy)
		delete(features^)
	}
	names := make([dynamic]string, context.temp_allocator)
	append(&names, "no such layer", "water")
	found, ok := query(&contents, names)
	defer features_destroy(&found)
	testing.expect(t, ok)
	testing.expect_value(t, len(found), tile_layer_len(&layer))
	for feature in found {
		testing.expect_value(t, feature.source_layer, "water")
	}
	testing.expect_value(
		t,
		log_capture_count(&logs, .Warn, LOG_TARGET_GENERAL, "At least one sourceLayer required"),
		0,
	)
	json_, parse_err := serde_json.from_str(`["==", ["geometry-type"], "Raster"]`, context.temp_allocator)
	testing.expect(t, parse_err == nil)
	convertible := mln_style.convertible_from_t(&json_)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	error: mln_style.Convertible_Error
	nothing, converted := mln_style.convert_filter(&convertible, functions, &error)
	testing.expect(t, converted, error.message)
	defer mln_style.filter_destroy(&nothing)
	filtered, filtered_ok := query(&contents, names, nothing)
	defer features_destroy(&filtered)
	testing.expect(t, filtered_ok && len(filtered) == 0)

	// Data of one layer gives its features whatever the options name.
	list := make([dynamic]Geo_Json_Feature)
	append(
		&list,
		Geo_Json_Feature {
			geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(0), 0)),
			properties = mln_style.shared_property_map_create(mln_style.value_object_make()),
			id = u64(8),
			destroy_p = mln_style.shared_property_map_release,
		},
	)
	one_layer := Geometry_Contents {
		result = {
			feature_index = support.arc_create(
				feature_index_feature_index_builder_finish(
					feature_index_builder_make(Tile_Tile_Data(shared_geo_json_features_create(list))),
				),
				query_feature_index_destroy,
			),
		},
	}
	defer support.arc_release(one_layer.result.feature_index)
	for asked in ([?]Maybe([dynamic]string){nil, names}) {
		points, points_ok := query(&one_layer, asked)
		defer features_destroy(&points)
		testing.expect(t, points_ok && len(points) == 1)
	}
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)

	none, none_ok := query(&contents, nil)
	defer features_destroy(&none)
	testing.expect(t, none_ok && len(none) == 0)
	testing.expect_value(
		t,
		log_capture_count(&logs, .Warn, LOG_TARGET_GENERAL, "At least one sourceLayer required"),
		1,
	)
}

// A bucket that counts what is asked of it.
Fake_Bucket :: struct {
	erased_bucket: Erased_Bucket,
	id:            Simple_Identity,
	uploads:       int,
	fresh:         bool, // It needs an upload.
	repaints:      bool,
	stateful:      bool, // It reads feature state.
	states:        [dynamic]string, // Owned; the ids are borrowed.
	dropped:       ^int, // Borrowed: valid while the test runs.
}

fake_bucket_of :: proc(self: ^Erased_Bucket) -> ^Fake_Bucket {
	return container_of(self, Fake_Bucket, "erased_bucket")
}

@(rodata)
fake_bucket_vtable := Erased_Bucket_VTable {
	id = proc(self: ^Erased_Bucket) -> Simple_Identity {
		return fake_bucket_of(self).id
	},
	needs_upload = proc(self: ^Erased_Bucket) -> bool {
		return fake_bucket_of(self).fresh
	},
	upload = proc(self: ^Erased_Bucket, _: ^Bucket_Geometry, _: ^Draw_Context) {
		fake_bucket_of(self).fresh = false
		fake_bucket_of(self).uploads += 1
	},
	set_feature_state = proc(
		self: ^Erased_Bucket,
		states: ^Feature_States,
		layer_: ^Tile_Layer,
		layer_id: string,
	) -> bool {
		assert(len(states) == 1 && tile_layer_name(layer_) == "water")
		append(&fake_bucket_of(self).states, layer_id)
		return fake_bucket_of(self).stateful
	},
	repaint = proc(
		self: ^Erased_Bucket,
		layer_id: string,
		paint: any,
		tile: ^Repaint_Tile,
		_: ^Bucket_Geometry,
	) -> bool {
		assert(tile_layer_name(tile.layer) == "water" && tile.zoom == 0 && paint != nil)
		return fake_bucket_of(self).repaints
	},
	destroy = proc(self: ^Erased_Bucket) {
		bucket := fake_bucket_of(self)
		bucket.dropped^ += 1
		delete(bucket.states)
		free(bucket)
	},
}

// The buckets' box is the `Layout_Buckets`' that takes it.
fake_bucket :: proc(dropped: ^int) -> ^Fake_Bucket {
	return new_clone(
		Fake_Bucket {
			erased_bucket = {vtable = &fake_bucket_vtable},
			id = simple_identity_make(),
			states = make([dynamic]string),
			dropped = dropped,
		},
	)
}

// A layer `id` of the source layer `water`; `rest` adds to its JSON. A strong
// reference.
water_layer :: proc(id: string, type := "circle", rest := "") -> ^Erased_Evaluated_Layer {
	text := fmt.tprintf(`{{"id": "%s", "type": "%s", "source-layer": "water"%s}}`, id, type, rest)
	json_, err := serde_json.from_str(text)
	fmt.assertf(err == nil, "%s is JSON", text)
	return layer(json_)
}

@(test)
port__tile_store__contents__each_layer_keeps_its_first_bucket :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := 0
	a, b, c := water_layer("a"), water_layer("b"), water_layer("c")
	defer erased_evaluated_layer_release(a)
	defer erased_evaluated_layer_release(b)
	defer erased_evaluated_layer_release(c)
	buckets := layout_buckets_with_capacity(5)
	defer layout_buckets_destroy(&buckets)
	first, second, third := fake_bucket(&dropped), fake_bucket(&dropped), fake_bucket(&dropped)

	layout_buckets_add(&buckets, &first.erased_bucket, {{"a", a}, {"b", b}})
	// Its layers have buckets, so it goes at once.
	layout_buckets_add(&buckets, &second.erased_bucket, {{"b", b}, {"a", a}})
	testing.expect_value(t, dropped, 1)
	layout_buckets_add(&buckets, &third.erased_bucket, {{"b", c}, {"c", c}})
	layout_buckets_shrink_to_fit(&buckets)
	testing.expect_value(t, dropped, 1)
	testing.expect_value(t, layout_buckets_len(&buckets), 3)
	testing.expect_value(t, len(buckets.buckets), 2)
	testing.expect_value(t, support.arc_strong_count(a.owner), 2)
	testing.expect_value(t, support.arc_strong_count(c.owner), 2)

	Case :: struct {
		id:     string,
		bucket: ^Fake_Bucket,
		index:  int,
		layer:  ^Erased_Evaluated_Layer,
	}
	cases := [?]Case{{"a", first, 0, a}, {"b", first, 0, b}, {"c", third, 1, c}}
	for c_, place in cases {
		index, found := buckets.layers[c_.id]
		testing.expect(t, found && index == place)
		laid, ok := layout_buckets_get(&buckets, c_.id)
		testing.expect(t, ok && laid.bucket == &c_.bucket.erased_bucket && laid.layer == c_.layer)
		testing.expect_value(t, laid.bucket_index, c_.index)
		testing.expect(t, layout_buckets_bucket(&buckets, c_.index) == laid.bucket)
		testing.expect(t, buckets.laid[buckets.layers[c_.id]].layer == c_.layer)
		testing.expect(t, layout_buckets_contains_key(&buckets, c_.id))
	}
	_, ok := layout_buckets_get(&buckets, "d")
	testing.expect(t, !ok && !layout_buckets_contains_key(&buckets, "d"))
	_, ok = layout_buckets_laid(&buckets, 3)
	testing.expect(t, !ok && layout_buckets_bucket(&buckets, 2) == nil)
	testing.expect(t, "d" not_in buckets.layers)
	count := 0
	for laid in buckets.laid {
		id := laid.id
		bucket := laid.bucket
		layer_ := laid.layer
		c_ := cases[count]
		testing.expect(t, id == c_.id && bucket == c_.index && layer_ == c_.layer)
		count += 1
	}
	for &laid in buckets.laid {
		id := laid.id
		bucket := layout_buckets_layer_bucket(&buckets, &laid)
		count -= 1
		testing.expect(t, bucket.layer == cases[2 - count].layer && id == cases[2 - count].id)
	}
	testing.expect_value(t, count, 0)

	layout_buckets_destroy(&buckets)
	testing.expect_value(t, dropped, 3)
	testing.expect_value(t, support.arc_strong_count(a.owner), 1)
}

// The contents of a geometry tile whose layers `a` and `b` share `first`, and
// whose layer `c` has `second`: circles of the source layer `water`.
Circles :: struct {
	contents:      Contents, // Owned.
	first, second: ^Fake_Bucket, // Borrowed: the contents'.
	a, b, c:       ^Erased_Evaluated_Layer, // Strong.
	dropped:       int,
}

// Sets up `self`, which stays where it is until `circles_destroy`.
circles_init :: proc(self: ^Circles) {
	self.first, self.second = fake_bucket(&self.dropped), fake_bucket(&self.dropped)
	self.a, self.b, self.c = water_layer("a"), water_layer("b"), water_layer("c")
	buckets := layout_buckets_with_capacity(3)
	layout_buckets_add(&buckets, &self.first.erased_bucket, {{"a", self.a}, {"b", self.b}})
	layout_buckets_add(&buckets, &self.second.erased_bucket, {{"c", self.c}})
	data := Tile_Tile_Data(mvt_tile_create(mln_wire.shared_bytes_create(slice.clone_to_dynamic(mvt_bytes()))))
	builder := feature_index_builder_make(data)
	for id in ([?]string{"a", "c"}) {
		feature_index_builder_set_bucket_layer_ids(&builder, id, {id})
	}
	points := make([dynamic]mln_style.Geometry_Coordinates)
	ring := make(mln_style.Geometry_Coordinates)
	append(&ring, mln_style.Geometry_Coordinate{100, 100})
	append(&points, ring)
	geometries := mln_style.Tile_Feature_Geometry_Collection {
		rings = points,
	}
	defer mln_style.tile_feature_geometry_collection_destroy(&geometries)
	feature_index_builder_insert(&builder, &geometries, 0, "water", "a")
	index := support.arc_create(feature_index_feature_index_builder_finish(builder), query_feature_index_destroy)
	result := Layout_Result {
		layer_render_data = buckets,
		feature_index     = index,
	}
	self.contents = new_clone(geometry_contents_make(result, answer_default(), dependencies_default()))
}

circles_destroy :: proc(self: ^Circles) {
	contents_destroy(&self.contents)
	erased_evaluated_layer_release(self.a)
	erased_evaluated_layer_release(self.b)
	erased_evaluated_layer_release(self.c)
}

// What a `Repaint_Place` borrows. The zero value is the tile 0/0/0 on Mercator, of
// a source without feature states or transforms.
Repaint_Place_Parts :: struct {
	tile:       Data_Tile_ID,
	world:      mln_style.World_Mapping,
	states:     Layer_Feature_States,
	transforms: Source_Transforms,
}

// Borrows `parts`.
repaint_place :: proc(parts: ^Repaint_Place_Parts) -> Repaint_Place {
	return {tile = &parts.tile, world = &parts.world, states = &parts.states, transforms = &parts.transforms}
}

// A changed layer draws from what is laid out, asks once for a layout where its
// bucket can't write its new data-driven values, and draws from nothing once it
// changed its type.
@(test)
port__tile_store__contents__a_layer_takes_new_constants :: proc(t: ^testing.T) {
	testkit.begin(t)
	circles: Circles
	circles_init(&circles)
	defer circles_destroy(&circles)
	contents := &circles.contents
	parts: Repaint_Place_Parts
	place := repaint_place(&parts)
	style_of_layer :: erased_evaluated_layer_style
	testing.expect(t, contents_bucket(contents, style_of_layer(circles.b)) == &circles.first.erased_bucket)

	testing.expect_value(t, contents_layer_properties_updated(contents, circles.a, &place), Layer_Update{draws = true})
	testing.expect_value(t, support.arc_strong_count(circles.a.owner), 2)
	larger := water_layer("a", rest = `, "paint": {"circle-radius": 9}`)
	defer erased_evaluated_layer_release(larger)
	testing.expect_value(t, contents_layer_properties_updated(contents, larger, &place), Layer_Update{draws = true})
	testing.expect_value(t, support.arc_strong_count(circles.a.owner), 1)
	testing.expect_value(t, support.arc_strong_count(larger.owner), 2)
	buckets := &contents_geometry(contents).result.layer_render_data
	testing.expect(t, buckets.laid[buckets.layers["a"]].layer == larger)
	// A bucket that can writes new data-driven values.
	circles.second.repaints = true
	by_feature_c := water_layer("c", rest = `, "paint": {"circle-radius": ["get", "r"]}`)
	defer erased_evaluated_layer_release(by_feature_c)
	testing.expect_value(
		t,
		contents_layer_properties_updated(contents, by_feature_c, &place),
		Layer_Update{draws = true},
	)
	testing.expect(t, buckets.laid[buckets.layers["c"]].layer == by_feature_c)
	// It draws, but with other values until its relayout arrives.
	by_feature := water_layer("a", rest = `, "paint": {"circle-radius": ["get", "r"]}`)
	defer erased_evaluated_layer_release(by_feature)
	asked := contents_layer_properties_updated(contents, by_feature, &place)
	testing.expect_value(t, asked, Layer_Update{draws = true, relayout = true})
	testing.expect_value(
		t,
		contents_layer_properties_updated(contents, by_feature, &place),
		Layer_Update{draws = true},
	)
	testing.expect(t, buckets.laid[buckets.layers["a"]].layer == larger)

	other_type := water_layer("a", type = "fill")
	defer erased_evaluated_layer_release(other_type)
	testing.expect_value(t, contents_layer_properties_updated(contents, other_type, &place), Layer_Update{})
	testing.expect(t, contents_bucket(contents, style_of_layer(other_type)) == nil)
	missing := water_layer("d")
	defer erased_evaluated_layer_release(missing)
	testing.expect_value(t, contents_layer_properties_updated(contents, missing, &place), Layer_Update{})
	testing.expect(t, contents_bucket(contents, style_of_layer(missing)) == nil)

	// Every layer of a raster source draws its tiles, and none an empty tile.
	raster: Contents = raster_contents_make(nil)
	testing.expect_value(t, contents_layer_properties_updated(&raster, missing, &place), Layer_Update{draws = true})
	empty: Contents = Contents_Empty{}
	testing.expect_value(t, contents_layer_properties_updated(&empty, missing, &place), Layer_Update{})
	testing.expect(t, contents_bucket(&empty, style_of_layer(missing)) == nil)
}

// Feature state goes to each layer whose source layer has some, and marks the
// buckets it changed; a bucket uploads once.
@(test)
port__tile_store__contents__feature_state_and_uploads_reach_the_buckets :: proc(t: ^testing.T) {
	testkit.begin(t)
	circles: Circles
	circles_init(&circles)
	defer circles_destroy(&circles)
	tile := Tile {
		id       = data_tile_id_from_zxy(0, 0, 0),
		load     = tile_store_loading_load_make(),
		pipeline = pipeline_make(.Geometry, {}, 1, {mode = .Continuous}),
	}
	defer tile_destroy(&tile)
	testing.expect(t, tile_contents(&tile) == nil && !tile_is_renderable(&tile) && tile_resources_settled(&tile))
	tile.shown = shown_make(circles.contents, 0)
	circles.contents = Contents_Empty{}
	shown := &tile.shown.?
	contents := contents_geometry(tile_contents(&tile))
	testing.expect(t, tile_is_renderable(&tile) && tile_resources_settled(&tile) && tile_fades_out(&tile))
	testing.expect(t, !tile_is_settled(&tile) && !tile_is_complete(&tile))
	for retrying in ([?]bool{false, true}) {
		tile.load.status = Load_Status_Failed{retrying}
		testing.expect(t, tile_store_loading_load_is_failed_retrying(&tile.load) == retrying && tile_is_settled(&tile))
	}
	tile.load.status = Load_Status_Ready{}
	testing.expect(t, tile_is_settled(&tile) && tile_is_complete(&tile))
	pipeline_layout(&tile.pipeline).params.mode = .Static
	testing.expect(t, !tile_fades_out(&tile))
	pipeline_layout(&tile.pipeline).work = Layout_Work_Queued{}
	testing.expect(t, tile_is_settled(&tile) && !tile_is_complete(&tile) && !tile_has_work(&tile))
	parts: Repaint_Place_Parts
	place := repaint_place(&parts)
	testing.expect_value(t, tile_layer_properties_updated(&tile, circles.a, &place), Layer_Update{draws = true})

	circles.first.stateful = true
	states := make(Layer_Feature_States, context.temp_allocator)
	features := make(Feature_States, context.temp_allocator)
	changed := changed_buckets_default()
	defer changed_buckets_destroy(&changed)
	set :: proc(shown: ^Shown, states: ^Layer_Feature_States, changed: ^Changed_Buckets) {
		shown.feature_state_target.vtable.set_feature_state(&shown.feature_state_target, states, changed)
	}
	set(shown, &states, &changed)
	states["water"] = features
	set(shown, &states, &changed)
	delete_key(&states, "water")
	features["1"] = mln_style.Feature_State{}
	states["roads"] = features
	set(shown, &states, &changed)
	testing.expect(t, len(circles.first.states) == 0 && changed_buckets_is_empty(&changed))
	states["water"] = features
	set(shown, &states, &changed)
	testing.expect(t, slice.equal(circles.first.states[:], []string{"a", "b"}))
	testing.expect(t, slice.equal(circles.second.states[:], []string{"c"}))
	testing.expect_value(t, len(changed.canonical), 1)
	testing.expect_value(t, changed.canonical[circles.first.id], Bucket_Changes{paint = true})
	shown.feature_state_target.vtable.feature_state_version(&shown.feature_state_target)^ = 4
	testing.expect_value(t, shown.feature_state_version, 4)

	testing.expect(t, !geometry_contents_needs_upload(contents))
	circles.second.fresh = true
	testing.expect(t, geometry_contents_needs_upload(contents))
	geometry_contents_upload(contents, nil)
	geometry_contents_upload(contents, nil)
	testing.expect(t, circles.first.uploads == 0 && circles.second.uploads == 1)

	testing.expect_value(t, contents_stamp(tile_contents(&tile), int(2), nil), Made_From{circles.second.id, {0, 0}})
	testing.expect_value(t, contents_stamp(tile_contents(&tile), int(3), nil), nil)
	testing.expect_value(t, contents_stamp(tile_contents(&tile), View_Place_Own{}, nil), nil)
	testing.expect(t, geometry_contents_pattern_positions(contents) == nil)

	shown_deps, under_way := tile_dependencies(&tile)
	testing.expect(t, shown_deps == contents.deps && under_way == nil)
	layout := pipeline_layout(&tile.pipeline)
	layout.work = Resume {
		known  = dependencies_default(),
		answer = answer_default(),
	}
	shown_deps, under_way = tile_dependencies(&tile)
	testing.expect(t, shown_deps == contents.deps && under_way != nil && under_way == layout_dependencies(layout))
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	tile_dump_debug_logs(&tile, .Dem)
	testing.expect_value(
		t,
		log_capture_count(
			&logs,
			.Info,
			LOG_TARGET_GENERAL,
			"tile debug state kind=RasterDEM id=0/0/0=>0 renderable=true complete=false loaded=true",
		),
		1,
	)
	tile_destroy(&tile)
	testing.expect_value(t, circles.dropped, 2)
}

// A dynamic bucket that draws with files.
Files_Bucket :: struct {
	erased:    ^Erased_Bucket,
	bucket:    ^Dynamic_Bucket, // Borrowed: `erased`'s.
	resources: [2]^Layer_Resource, // Strong: the test's.
}

files_bucket :: proc() -> Files_Bucket {
	bucket := dynamic_bucket_default()
	bucket.held = make(Held_Resources)
	files: Files_Bucket
	for &resource in files.resources {
		resource = support.arc_create(
			layer_resource_make({}, 0, strings.clone("https://file")),
			layer_resource_destroy,
		)
		append(&bucket.held, support.arc_clone(resource))
	}
	files.erased = erase(bucket, &dynamic_bucket_type)
	files.bucket = dynamic_bucket(files.erased)
	return files
}

@(test)
port__tile_store__contents__dynamic_buckets_hold_their_files :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := 0
	a, b := water_layer("a"), water_layer("b")
	defer erased_evaluated_layer_release(a)
	defer erased_evaluated_layer_release(b)
	contents: Contents = new_clone(
		geometry_contents_make(
			Layout_Result{layer_render_data = layout_buckets_with_capacity(2), feature_index = nil},
			answer_default(),
			dependencies_default(),
		),
	)
	defer contents_destroy(&contents)
	buckets := &contents_geometry(&contents).result.layer_render_data
	layout_buckets_add(buckets, &fake_bucket(&dropped).erased_bucket, {{"a", a}})
	files := files_bucket()
	layout_buckets_add(buckets, files.erased, {{"b", b}})
	first, second := files.resources[0], files.resources[1]

	testing.expect(t, !layout_buckets_resources_settled(buckets))
	tile := Tile {
		shown = shown_make(contents, 0), // Lent.
	}
	testing.expect(t, !tile_resources_settled(&tile))
	layer_resource_set_state(first, Resource_State_Failed{}, 7)
	testing.expect(t, !layout_buckets_resources_settled(buckets))
	layer_resource_set_state(second, Resource_State_Failed{}, 5)
	testing.expect(t, layout_buckets_resources_settled(buckets) && tile_resources_settled(&tile))
	testing.expect_value(t, contents_stamp(&contents, int(1), nil), Made_From{erased_bucket_id(files.erased), {7, 0}})

	retry :: proc(held: ^Held_Resources, retried: ^int) {
		retried^ += len(held^)
	}
	retried := 0
	layout_buckets_retry_resources(buckets, retry, &retried)
	testing.expect_value(t, retried, 2)
	held := layout_buckets_take_held_resources(buckets)
	testing.expect(t, slice.equal(held[:], []^Layer_Resource{first, second}))
	testing.expect(t, held_resources_is_empty(&files.bucket.held))
	layout_buckets_retry_resources(buckets, retry, &retried)
	testing.expect_value(t, retried, 2)
	testing.expect(t, layout_buckets_resources_settled(buckets))
	for resource in held {
		// The list's reference and the test's.
		testing.expect_value(t, support.arc_strong_count(resource), 2)
		support.arc_release(resource)
		support.arc_release(resource)
	}
	delete(held)
}

// `hold` gives the resources of a dynamic layer's bucket that names files and
// holds none yet.
@(test)
port__tile_store__contents__hold_asks_for_the_files_a_bucket_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_type, type_err := mln_style.dynamic_style_layer_type_create(
		mln_style.Dynamic_Layer_Desc {
			info = mln_style.Layer_Type_Info{name = "test:files", source = .Geometry, from_json = true},
			properties = make([dynamic]mln_style.Dynamic_Property_Desc),
			reports_content_elevation = false,
		},
	)
	testing.expect(t, type_err == nil)
	types := [?]^mln_style.Erased_Style_Layer_Type {
		mln_style.erased_style_layer_type_retain(&style_type.erased_style_layer_type),
	}
	registry_ := support.arc_create(
		mln_style.style_registry_make(mln_style.functions_with_builtins(), types[:], {}, {}, {}),
		mln_style.style_registry_destroy,
	)
	defer support.arc_release(registry_)
	json_, parse_err := serde_json.from_str(`{"id": "f", "type": "test:files", "source": "s"}`, context.temp_allocator)
	testing.expect(t, parse_err == nil)
	convertible := mln_style.convertible_from_t(&json_)
	error: mln_style.Convertible_Error
	style_layer, converted := mln_style.convert_layer(registry_, &convertible, &error)
	if !testing.expect(t, converted, error.message) {
		return
	}
	defer mln_style.layer_destroy(&style_layer)
	handler := support.arc_create(No_Handler{})
	handler.dynamic_layer_handler = {
		owner  = &handler.arc,
		vtable = &no_handler_vtable,
	}
	layer_type := dynamic_layer_type_create(Dynamic_Layer_Config{style = style_type}, &handler.dynamic_layer_handler)
	defer support.arc_release(layer_type)
	values := dynamic_evaluated_layer_create(
		mln_style.dynamic_layer_style_recover(style_layer.style),
		support.arc_clone(layer_type),
	)
	defer support.arc_release(values)
	circle := water_layer("circle")
	defer erased_evaluated_layer_release(circle)

	Hold :: struct {
		layer_type: ^Dynamic_Layer_Type,
		resource:   ^Layer_Resource,
		urls:       [dynamic; 4]string,
		calls:      int,
	}
	hold := Hold {
		resource = support.arc_create(layer_resource_make({}, 0, strings.clone("u")), layer_resource_destroy),
	}
	defer support.arc_release(hold.resource)
	naming :: proc(url: string) -> Dynamic_Bucket {
		bucket := dynamic_bucket_default()
		append(&bucket.draw_resources, Draw_Resource_Ref{kind = 3, url = strings.clone(url)})
		return bucket
	}
	buckets := layout_buckets_with_capacity(4)
	defer layout_buckets_destroy(&buckets)
	held := naming("held")
	held.held = make(Held_Resources)
	append(&held.held, support.arc_clone(hold.resource))
	dropped := 0
	layout_buckets_add(
		&buckets,
		erase(naming("named"), &dynamic_bucket_type),
		{{"named", &values.erased_evaluated_layer}},
	)
	layout_buckets_add(&buckets, erase(held, &dynamic_bucket_type), {{"held", &values.erased_evaluated_layer}})
	layout_buckets_add(
		&buckets,
		erase(dynamic_bucket_default(), &dynamic_bucket_type),
		{{"none", &values.erased_evaluated_layer}},
	)
	layout_buckets_add(&buckets, erase(naming("circle"), &dynamic_bucket_type), {{"circle", circle}})
	layout_buckets_add(&buckets, &fake_bucket(&dropped).erased_bucket, {{"fake", &values.erased_evaluated_layer}})
	for _ in 0 ..< 2 {
		layout_buckets_hold_resources(
			&buckets,
			proc(layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref, hold: ^Hold) -> Held_Resources {
				hold.layer_type = layer_type
				hold.calls += 1
				held := make(Held_Resources)
				for resource in resources {
					append(&hold.urls, resource.url)
					append(&held, support.arc_clone(hold.resource))
				}
				return held
			},
			&hold,
		)
	}
	testing.expect(t, hold.calls == 1 && len(hold.urls) == 1 && hold.urls[0] == "named")
	testing.expect(t, hold.layer_type == values.layer_type)
	testing.expect_value(t, support.arc_strong_count(hold.resource), 3)
}

No_Handler :: struct {
	using arc:             support.Arc,
	dynamic_layer_handler: Dynamic_Layer_Handler,
}

@(rodata)
no_handler_vtable := Dynamic_Layer_Handler_VTable{}

// A tile's contents go with their buckets, index and files, whoever drops them.
@(test)
port__tile_store__contents__release_frees_what_no_one_else_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	threads := pool_local()
	defer pool_destroy(&threads)
	group := task_group_make(&threads)
	defer task_group_destroy(&group)
	circles: Circles
	circles_init(&circles)
	defer circles_destroy(&circles)
	files := files_bucket()
	d := water_layer("d")
	defer erased_evaluated_layer_release(d)
	geometry := contents_geometry(&circles.contents)
	layout_buckets_add(&geometry.result.layer_render_data, files.erased, {{"d", d}})
	key := Layout_Resource_Key {
		url = strings.clone("https://file"),
	}
	_, _ = mln_style.sorted_map_insert(
		&geometry.answer.held_layer_resources,
		key,
		support.arc_clone(files.resources[1]),
	)
	// One that the answer alone holds.
	answered := support.arc_create(
		layer_resource_make({}, 0, strings.clone("https://answered")),
		layer_resource_destroy,
	)
	answered_payload := support.arc_create(Layout_Resource{}, layout_resource_destroy)
	defer support.arc_release(answered_payload)
	layer_resource_set_state(answered, Resource_State_Loaded{layout = support.arc_clone(answered_payload)}, 1)
	answered_key := Layout_Resource_Key {
		url = strings.clone("https://answered"),
	}
	_, _ = mln_style.sorted_map_insert(&geometry.answer.held_layer_resources, answered_key, answered)
	index := support.arc_clone(geometry.result.feature_index)
	defer support.arc_release(index)
	payload := support.arc_create(Layout_Resource{}, layout_resource_destroy)
	defer support.arc_release(payload)
	layer_resource_set_state(files.resources[1], Resource_State_Loaded{layout = support.arc_clone(payload)}, 1)
	// The test keeps the first file; the bucket and the answer hold the second.
	support.arc_release(files.resources[1])

	release(circles.contents, &group)
	circles.contents = Contents_Empty{}
	// The references go here, what they were the last of on the workers.
	testing.expect_value(t, support.arc_strong_count(files.resources[0]), 1)
	testing.expect_value(t, support.arc_strong_count(payload), 2)
	testing.expect_value(t, support.arc_strong_count(answered_payload), 2)
	testing.expect_value(t, circles.dropped, 0)
	pool_run_all(&threads)
	testing.expect_value(t, support.arc_strong_count(payload), 1)
	testing.expect_value(t, support.arc_strong_count(answered_payload), 1)
	testing.expect_value(t, circles.dropped, 2)
	testing.expect_value(t, support.arc_strong_count(index), 1)
	testing.expect_value(t, support.arc_strong_count(d.owner), 1)
	support.arc_release(files.resources[0])

	raster: Contents = raster_contents_make(
		raster_image_from_premultiplied_image(mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})),
	)
	release(raster, &group)
	release(Contents_Empty{}, &group)
}

// A render layer that writes down the region it is queried with.
Queried_Layer :: struct {
	render_layer: Render_Layer,
	base:         Render_Layer_Base,
	evaluated:    Erased_Evaluated_Layer,
	type:         Erased_Layer_Type,
	radius:       f32,
	region:       Maybe(Query_Region),
}

@(rodata)
queried_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {
		return &container_of(self, Queried_Layer, "render_layer").base
	},
	hit = proc(
		self: ^Render_Layer,
		region: ^Query_Region,
		_: ^mln_style.Geometry_Tile_Feature,
		_: ^mln_style.Tile_Feature_Geometry_Collection,
		_: ^mln_style.Feature_State,
	) -> Hit {
		container_of(self, Queried_Layer, "render_layer").region = region^
		return Hit_Miss{}
	},
}

@(rodata)
queried_values_vtable := Erased_Evaluated_Layer_VTable {
	entry = proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type {
		return &container_of(self, Queried_Layer, "evaluated").type
	},
}

@(rodata)
queried_type_vtable := Erased_Layer_Type_VTable {
	places = proc(_: ^Erased_Layer_Type) -> bool {
		return false
	},
	query_radius = proc(
		self: ^Erased_Layer_Type,
		contents: ^Geometry_Contents,
		layer_: ^Erased_Evaluated_Layer,
	) -> f32 {
		queried := container_of(self, Queried_Layer, "type")
		assert(contents != nil && layer_ == &queried.evaluated)
		return queried.radius
	},
}

// Tile parameters with another view share the rest; contents without atlases have
// no pattern positions.
@(test)
port__tile_store__tile_parameters__another_view_shares_the_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	view := view_clone(&transform.state.view)
	defer view_destroy(&view)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	parameters := tile_parameters(&transform.state, .Static, file_source_retain(&file_source.file_source))
	parameters.prefetch_zoom_delta = 7
	defer tile_parameters_destroy(&parameters)
	{
		with_view := tile_parameters_with_view(&parameters, &view)
		defer tile_parameters_destroy(&with_view)
		testing.expect(t, with_view.view == &view && parameters.view != &view)
		testing.expect(t, with_view.prefetch_zoom_delta == 7 && with_view.mode == .Static)
		testing.expect(t, with_view.file_source == parameters.file_source)
		testing.expect_value(t, support.arc_strong_count(file_source), 3)
	}
	testing.expect_value(t, support.arc_strong_count(file_source), 2)

	atlases := Tile_Atlases{}
	contents: Geometry_Contents
	testing.expect(t, geometry_contents_pattern_positions(&contents) == nil)
	contents.answer.atlases = &atlases
	testing.expect(t, geometry_contents_pattern_positions(&contents) == &atlases.pattern_positions)
}

// The query of a tile looks as far around its geometry as the widest layer
// reaches, in the units of the tile at the view's zoom.
@(test)
port__tile_store__contents__a_rendered_query_reaches_as_far_as_its_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	circles: Circles
	circles_init(&circles)
	defer circles_destroy(&circles)
	contents := contents_geometry(&circles.contents)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 3.0})
	view := &transform.state.view

	queried: [2]Queried_Layer
	layers := make(Query_Layers, context.temp_allocator)
	for &q, i in queried {
		q.render_layer.vtable = &queried_layer_vtable
		q.evaluated.vtable = &queried_values_vtable
		q.type.vtable = &queried_type_vtable
		q.base.evaluated_properties = &q.evaluated
		q.radius = 10 if i == 0 else 2.5
	}
	testing.expect_value(t, geometry_contents_query_padding(contents, &layers), 0)
	layers["a"] = &queried[0].render_layer
	layers["c"] = &queried[1].render_layer
	testing.expect_value(t, geometry_contents_query_padding(contents, &layers), 10)

	id := overscaled_tile_id_with_zxy(2, 1, 0, 0, 0)
	unwrapped := overscaled_tile_id_to_unwrapped(id)
	options: Rendered_Query_Options
	matrix_ := view_projection_matrix(view)
	screen := [?]Screen_Coordinate{{5, 6}}
	whole: Tile_Mask = Tile_Mask_Whole{}
	query := Rendered_Feature_Query {
		screen      = screen[:],
		view        = view,
		layers      = &layers,
		options     = &options,
		proj_matrix = &matrix_,
	}
	// At zoom 3 the world tile is 4096 pixels wide, 2 units to the pixel: 10
	// pixels around the point at 100 are 20 units.
	for c_ in ([?]struct {
			x, y:  i16,
			whole: bool,
			hit:   bool,
		}{{120, 100, false, true}, {121, 100, false, false}, {100, 79, false, false}, {100, 80, false, true}, {4000, 4000, true, true}}) {
		queried[0].region = nil
		results := make(Query_Results)
		defer query_results_destroy(&results)
		err := geometry_contents_query_rendered_features(
			contents,
			id,
			&whole,
			&results,
			{{c_.x, c_.y}},
			c_.whole,
			&query,
			nil,
		)
		testing.expect(t, err == nil && len(results) == 0)
		region, hit := queried[0].region.?
		testing.expect_value(t, hit, c_.hit)
		if !hit {
			continue
		}
		testing.expect_value(t, region.pixels_to_tile_units, 2)
		testing.expect_value(t, region.padding, 10)
		testing.expect_value(t, region.tile_id, id)
		testing.expect(t, region.whole_tile == c_.whole && region.ground == nil && region.view == view)
		testing.expect(t, region.geometry[0] == {c_.x, c_.y} && slice.equal(region.screen, screen[:]))
	}
	testing.expect(t, unwrapped.wrap == 1 && queried[1].region == nil)

	// A tilted view's far pixels cover more of the ground.
	transform_jump_to(&transform, &Camera_Options{zoom = 16.0, pitch = 50.0})
	matrix_ = view_projection_matrix(view)
	queried[0].region = nil
	results := make(Query_Results)
	defer query_results_destroy(&results)
	err := geometry_contents_query_rendered_features(contents, id, &whole, &results, {{0, 0}}, true, &query, nil)
	testing.expect(t, err == nil)
	tilted, ok := queried[0].region.?
	stretch := f32(view_max_pitch_scale_factor(view))
	testing.expect(t, ok && stretch > 1 && tilted.padding == 10 * stretch)
}

// An answer that holds nothing but what the layout uses stays whole; one more
// thing of any kind is cut, and nothing else with it.
@(test)
port__tile_store__contents__trimmed_cuts_each_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	Kind :: enum {
		None,
		Glyph,
		Shaping,
		Font_Stack,
		Icon,
		Pattern,
		Missing_Image,
		Layer_Resource,
	}
	FACE :: Shape_Requests_Key{Glyph_Font(1), .Upright, nil}
	stack_of :: proc(name: string) -> Font_Stack {
		stack := make(Font_Stack)
		append(&stack, strings.clone(name))
		return stack
	}
	text_of :: proc(char: rune) -> [dynamic]rune {
		text := make([dynamic]rune)
		append(&text, char)
		return text
	}
	resource_key :: proc(url: string) -> Layout_Resource_Key {
		return {layer_type = strings.clone("type"), kind = 1, url = strings.clone(url)}
	}
	insert_text :: proc(stack: ^Shape_Results_Stack, char: rune, glyph: u16) {
		shaped := shaped_text_default()
		append(&shaped.glyphs, Shaped_Glyph{id = {code = glyph}})
		texts, _ := mln_style.sorted_map_get(stack, FACE)
		_, _ = mln_style.sorted_map_insert(texts, text_of(char), support.arc_create(shaped, shaped_text_destroy))
	}
	atlas := dynamic_texture_atlas_default()
	defer dynamic_texture_atlas_destroy(&atlas)
	font := stack_of("Font")
	defer font_stack_destroy(&font)

	// The layout names a glyph, a text, which came out as another glyph, and one
	// thing of each other kind.
	deps := dependencies_default()
	defer dependencies_destroy(&deps)
	glyph_dependencies_record_pbf_glyphs(&deps.glyphs, &font, 0, {{code = 1}})
	texts := shape_requests_texts_default()
	mln_style.sorted_map_insert(&texts, text_of('x'), {})
	mln_style.sorted_map_insert(&texts, text_of('z'), {}) // Not among the resolved.
	faces := shape_requests_stack_default()
	_, _ = mln_style.sorted_map_insert(&faces, FACE, texts)
	_, _ = mln_style.sorted_map_insert(&deps.glyphs.shapes, font_stack_clone(&font), faces)
	deps.images[strings.clone("icon")] = image_request(.Icon)
	deps.images[strings.clone("pattern")] = image_request(.Pattern)
	deps.images[strings.clone("missing")] = image_request(.Icon)
	mln_style.sorted_set_insert(&deps.layer_resources, resource_key("used"))

	for extra in Kind {
		answer := answer_default()
		defer answer_destroy(&answer)
		answer.atlases = support.arc_create(
			Tile_Atlases {
				glyphs = {releases = support.sender_clone(atlas.releases)},
				images = {releases = support.sender_clone(atlas.releases)},
				pattern_positions = make(Image_Positions),
				contents_allocator = context.allocator,
			},
			tile_atlases_destroy,
		)
		resolved := answer.resolved
		positions := glyph_positions_stack_default()
		_, _ = mln_style.sorted_map_insert(&positions, Glyph_ID{code = 1}, nil)
		_, _ = mln_style.sorted_map_insert(&positions, Glyph_ID{code = 2}, Glyph_Position{})
		if extra == .Glyph {
			_, _ = mln_style.sorted_map_insert(&positions, Glyph_ID{code = 3}, nil)
		}
		_, _ = mln_style.sorted_map_insert(&resolved.glyphs.glyphs, font_stack_hash(&font), positions)
		if extra == .Font_Stack {
			other := stack_of("Other")
			defer font_stack_destroy(&other)
			others := glyph_positions_stack_default()
			_, _ = mln_style.sorted_map_insert(&others, Glyph_ID{code = 1}, nil)
			_, _ = mln_style.sorted_map_insert(&resolved.glyphs.glyphs, font_stack_hash(&other), others)
		}
		shaped := shape_results_stack_default()
		_, _ = mln_style.sorted_map_insert(&shaped, FACE, shape_results_texts_default())
		insert_text(&shaped, 'x', 2)
		if extra == .Shaping {
			insert_text(&shaped, 'y', 2)
		}
		_, _ = mln_style.sorted_map_insert(&resolved.shaping, font_stack_clone(&font), shaped)
		resolved.icons[strings.clone("icon")] = {}
		resolved.patterns[strings.clone("pattern")] = {}
		mln_style.sorted_set_insert(&resolved.missing_images, strings.clone("missing"))
		urls := [?]string{"used", "other"}
		for url in urls[:2 if extra == .Layer_Resource else 1] {
			_, _ = mln_style.sorted_map_insert(&resolved.layer_resources, resource_key(url), nil)
		}
		#partial switch extra {
		case .Icon:
			resolved.icons[strings.clone("pattern")] = {} // Used, but as a pattern.
		case .Pattern:
			resolved.patterns[strings.clone("other")] = {}
		case .Missing_Image:
			mln_style.sorted_set_insert(&resolved.missing_images, strings.clone("other"))
		}
		held := support.arc_create(layer_resource_make({}, 0, strings.clone("u")), layer_resource_destroy)
		defer support.arc_release(held)
		for url in urls {
			mln_style.sorted_set_insert(&answer.failed_layer_resources, resource_key(url))
			_, _ = mln_style.sorted_map_insert(
				&answer.held_layer_resources,
				resource_key(url),
				support.arc_clone(held),
			)
		}

		trimmed, cut := answer_trimmed(&answer, &deps, &atlas)
		testing.expectf(t, cut == (extra != .None), "%v", extra)
		if !cut {
			continue
		}
		defer answer_destroy(&trimmed)
		kept := trimmed.resolved
		kept_glyphs, _ := mln_style.sorted_map_get(&kept.glyphs.glyphs, font_stack_hash(&font))
		testing.expect_value(t, mln_style.sorted_map_len(&kept.glyphs.glyphs), 1)
		testing.expect_value(t, mln_style.sorted_map_len(kept_glyphs), 2)
		kept_faces, has_faces := mln_style.sorted_map_get(&kept.shaping, font)
		if testing.expect(t, has_faces) {
			kept_texts, _ := mln_style.sorted_map_get(kept_faces, FACE)
			testing.expect_value(t, mln_style.sorted_map_len(kept_texts), 1)
			for shaped_ in mln_style.sorted_map_values(kept_texts) {
				testing.expect_value(t, support.arc_strong_count(shaped_), 2)
			}
		}
		testing.expect(t, len(kept.icons) == 1 && "icon" in kept.icons)
		testing.expect(t, len(kept.patterns) == 1 && "pattern" in kept.patterns)
		testing.expect(t, "pattern" in trimmed.atlases.pattern_positions)
		testing.expect_value(t, mln_style.sorted_set_len(&kept.missing_images), 1)
		testing.expect_value(t, mln_style.sorted_map_len(&kept.layer_resources), 1)
		testing.expect_value(t, mln_style.sorted_set_len(&trimmed.failed_layer_resources), 1)
		testing.expect_value(t, mln_style.sorted_map_len(&trimmed.held_layer_resources), 1)
		testing.expect_value(t, support.arc_strong_count(held), 4)
	}
}
