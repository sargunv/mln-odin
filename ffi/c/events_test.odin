#+test
#+private file
package mln_ffi_c

import "core:slice"
import "core:testing"
import "core:thread"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A view of lent text, and whether a NUL follows it. Borrowed from the view.
tests_text :: proc(view: mln_buffer_view) -> (text: string, terminated: bool) {
	bytes := slice.from_ptr((^u8)(view.data), int(view.size) + 1)
	return string(bytes[:view.size]), bytes[view.size] == 0
}

event :: proc(source: mln_runtime.Event_Source, kind: mln_runtime.Runtime_Event_Kind) -> mln_runtime.Runtime_Event {
	return mln_runtime.Runtime_Event{source = source, kind = kind}
}

// The handles of the maps 1 to 9, each `offset` more than the map's ID, in temporary memory.
test_map_handles :: proc(offset: u64) -> map[mln_runtime.Map_Id]u64 {
	handles := make(map[mln_runtime.Map_Id]u64, context.temp_allocator)
	for id in u64(1) ..= 9 {
		handles[mln_runtime.Map_Id(id)] = offset + id
	}
	return handles
}

map_event :: proc(id: mln_runtime.Map_Id, generation: u64, event_: mln_engine.Map_Event) -> mln_runtime.Runtime_Event {
	return event(mln_runtime.Event_Source_Map{id = id, generation = generation}, event_)
}

@(test)
events__tests__a_batch_names_its_sources_and_lends_its_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	id, id_err := mln_engine.data_tile_id_try_make(4, mln_style.canonical_tile_id_make(3, 1, 2))
	testing.expect(t, id_err == nil)
	// The events borrow their text here, and nothing drops them.
	font_stack := make(mln_engine.Font_Stack)
	defer delete(font_stack)
	append(&font_stack, "Open Sans", "Noto")
	events := [?]mln_runtime.Runtime_Event {
		map_event(
			3,
			9,
			mln_engine.Map_Event_Camera_Will_Change(
				mln_engine.Camera_Change {
					mode = .Animated,
					source = .Gesture,
					parts = {pan = true, bearing = true},
					gesture_in_progress = true,
					transition_in_progress = true,
				},
			),
		),
		map_event(3, 9, mln_engine.Map_Event_Tile_Action{op = .End_Parse, id = id, source_id = "tiles"}),
		map_event(
			3,
			9,
			mln_engine.Map_Event_Glyphs_Error {
				font_stack = font_stack,
				range = mln_engine.Glyph_Range{first = 256, second = 511, font = mln_engine.Glyph_Font_Font_PBF},
				error = mln_style.error_failed("no glyphs"),
			},
		),
		event(
			mln_runtime.Event_Source_Runtime{},
			mln_runtime.Runtime_Event_Kind_Offline_Region_Response_Error {
				region_id = 5,
				error = mln_engine.resource_error_make(.Not_Found, "no tile"),
			},
		),
	}
	Captures :: struct {
		t:     ^testing.T,
		batch: Event_Batch,
	}
	captures := Captures {
		t     = t,
		batch = event_batch_make(events[:], 100, test_map_handles(200)),
	}
	// The views stay valid when the batch moves to another thread.
	other := thread.create_and_start_with_poly_data(&captures, proc(captures: ^Captures) {
			batch := captures.batch
			captures.batch = {}
			defer event_batch_destroy(&batch)
			view := event_batch_lend(&batch)
			expect_batch(captures.t, &view)
		}, init_context = context)
	thread.join(other)
	thread.destroy(other)
}

expect_batch :: proc(t: ^testing.T, view: ^mln_event_batch_view) {
	testing.expect_value(t, view.event_count, 4)
	testing.expect_value(t, view.event_size, u32(size_of(mln_runtime_event)))
	if view.event_count != 4 {
		return
	}
	events := slice.from_ptr(view.events, int(view.event_count))
	camera, tile, glyphs_, offline := &events[0], &events[1], &events[2], &events[3]

	testing.expect_value(t, camera.type, mln_runtime_event_type.MAP_CAMERA_WILL_CHANGE)
	testing.expect_value(t, camera.source_type, mln_runtime_event_source_type.MAP)
	testing.expect_value(t, camera.source, 203)
	testing.expect_value(t, camera.generation, 9)
	// The member that the payload type names.
	change := camera.payload.camera_change
	testing.expect_value(t, change.mode, mln_camera_change_mode.ANIMATED)
	testing.expect_value(t, change.source, mln_camera_change_source.GESTURE)
	testing.expect_value(t, change.parts, mln_camera_change_part_flags{.PAN, .BEARING})
	testing.expect_value(t, change.gesture_in_progress, true)
	testing.expect_value(t, change.transition_in_progress, true)
	text, terminated := tests_text(camera.message)
	testing.expect_value(t, text, "")
	testing.expect_value(t, terminated, true)

	testing.expect_value(t, tile.type, mln_runtime_event_type.MAP_TILE_ACTION)
	action := tile.payload.tile_action
	text, _ = tests_text(action.source_id)
	testing.expect_value(t, text, "tiles")
	testing.expect_value(t, action.tile_id.overscaled_z, 4)
	testing.expect_value(t, action.tile_id.canonical_y, 2)

	testing.expect_value(t, glyphs_.type, mln_runtime_event_type.MAP_GLYPHS_ERROR)
	text, terminated = tests_text(glyphs_.message)
	testing.expect_value(t, text, "no glyphs")
	testing.expect_value(t, terminated, true)
	range := glyphs_.payload.glyphs
	testing.expect_value(t, range.first, 256)
	testing.expect_value(t, range.last, 511)
	testing.expect_value(t, range.font_face, false)
	if !testing.expect_value(t, range.font_count, 2) {
		return
	}
	// The payload's fonts.
	fonts := slice.from_ptr(range.font_stack, int(range.font_count))
	text, _ = tests_text(fonts[1])
	testing.expect_value(t, text, "Noto")

	testing.expect_value(t, offline.type, mln_runtime_event_type.OFFLINE_REGION_RESPONSE_ERROR)
	testing.expect_value(t, offline.source_type, mln_runtime_event_source_type.RUNTIME)
	testing.expect_value(t, offline.source, 100)
	text, terminated = tests_text(offline.message)
	testing.expect_value(t, text, "no tile")
	testing.expect_value(t, terminated, true)
	testing.expect_value(t, offline.payload.offline_region_response_error.region_id, 5)
}

@(test)
events__tests__a_momentum_notch_carries_the_feedback_kind_and_axis_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	notch := mln_engine.Camera_Notch {
		axis   = .Pitch,
		value  = 30.0,
		kind   = 4,
		source = .Momentum,
	}
	events := [?]mln_runtime.Runtime_Event{map_event(3, 9, notch)}
	batch := event_batch_make(events[:], 100, test_map_handles(0))
	defer event_batch_destroy(&batch)
	view := event_batch_lend(&batch)
	// The batch lends the single event above.
	event_ := view.events
	testing.expect_value(t, event_.payload_type, mln_runtime_event_payload_type.CAMERA_NOTCH)
	// The tag selects the camera notch.
	n := event_.payload.camera_notch
	testing.expect_value(t, n.axis, mln_camera_axis.PITCH)
	testing.expect_value(t, n.value, 30.0)
	testing.expect_value(t, n.kind, 4)
	testing.expect_value(t, n.source, mln_camera_notch_source.MOMENTUM)
}

// The running counts arrive whole past what an `i32` holds.
@(test)
events__tests__frame_stats_arrive_in_milliseconds :: proc(t: ^testing.T) {
	testkit.begin(t)
	stats := mln_gfx.Rendering_Stats {
		encoding_time    = 0.5,
		num_frames       = 3_000_000_000,
		total_draw_calls = 5_000_000_000,
	}
	status_ := mln_engine.Render_Frame_Status {
		mode              = .Full,
		needs_repaint     = true,
		placement_changed = false,
		rendering_stats   = mln_gfx.shared_rendering_stats_create(stats),
	}
	defer support.arc_release(status_.rendering_stats)
	events := [?]mln_runtime.Runtime_Event{map_event(1, 9, status_)}
	batch := event_batch_make(events[:], 0, test_map_handles(0))
	defer event_batch_destroy(&batch)
	view := event_batch_lend(&batch)
	// The batch's one event.
	event_ := view.events
	testing.expect_value(t, event_.type, mln_runtime_event_type.MAP_RENDER_FRAME_FINISHED)
	// The member that the payload type names.
	frame := event_.payload.render_frame
	testing.expect_value(t, frame.mode, mln_render_mode.FULL)
	testing.expect_value(t, frame.needs_repaint, true)
	testing.expect_value(t, frame.stats.frame_count, 3_000_000_000)
	testing.expect_value(t, frame.stats.total_draw_call_count, 5_000_000_000)
	testing.expect_value(t, frame.stats.encoding_time_ms, 500.0)
}

// The payloads that the tests above don't reach: a sprite with and without a
// value, a failure's kind, and an offline region's status.
@(test)
port__events__sprites_failures_and_statuses_fill_their_payloads :: proc(t: ^testing.T) {
	testkit.begin(t)
	events := [?]mln_runtime.Runtime_Event {
		map_event(
			1,
			2,
			mln_engine.Map_Event_Sprite_Error {
				sprite = mln_style.Sprite{id = "default", sprite_url = "mem://sprite"},
				error = mln_style.error_failed("no sprite"),
			},
		),
		map_event(1, 2, mln_engine.Map_Event_Sprite_Loaded{}),
		map_event(1, 2, mln_engine.Map_Event_Loading_Failed{error = mln_style.Style_Load_Error_Load("no style")}),
		map_event(1, 2, mln_engine.Map_Event_Idle{}),
		event(
			mln_runtime.Event_Source_Runtime{},
			mln_runtime.Runtime_Event_Kind_Offline_Region_Status_Changed {
				region_id = 6,
				status = {
					download_state = .Active,
					completed_resource_count = 1,
					completed_resource_size = 2,
					completed_tile_count = 3,
					required_tile_count = 4,
					completed_tile_size = 5,
					required_resource_count = 6,
					required_resource_count_is_precise = true,
				},
			},
		),
	}
	batch := event_batch_make(events[:], 7, test_map_handles(0))
	defer event_batch_destroy(&batch)
	got := batch.events[:]
	if !testing.expect_value(t, len(got), 5) {
		return
	}

	testing.expect_value(t, got[0].payload_type, mln_runtime_event_payload_type.SPRITE)
	text, terminated := tests_text(got[0].payload.sprite.id)
	testing.expect_value(t, text, "default")
	testing.expect_value(t, terminated, true)
	text, _ = tests_text(got[0].payload.sprite.url)
	testing.expect_value(t, text, "mem://sprite")
	text, _ = tests_text(got[0].message)
	testing.expect_value(t, text, "no sprite")

	testing.expect_value(t, got[1].payload_type, mln_runtime_event_payload_type.SPRITE)
	text, terminated = tests_text(got[1].payload.sprite.id)
	testing.expect_value(t, text, "")
	testing.expect_value(t, terminated, true)

	testing.expect_value(t, got[2].payload_type, mln_runtime_event_payload_type.LOADING_FAILED)
	testing.expect_value(t, got[2].payload.loading_failed.error, mln_map_load_error.STYLE_LOAD)
	text, _ = tests_text(got[2].message)
	testing.expect_value(t, text, "no style")

	testing.expect_value(t, got[3].payload_type, mln_runtime_event_payload_type.NONE)

	testing.expect_value(t, got[4].payload_type, mln_runtime_event_payload_type.OFFLINE_REGION_STATUS)
	testing.expect_value(t, got[4].source, 7)
	testing.expect_value(t, got[4].payload.offline_region_status.region_id, 6)
	testing.expect_value(
		t,
		got[4].payload.offline_region_status.status,
		mln_offline_region_status {
			download_state = .ACTIVE,
			completed_resource_count = 1,
			completed_resource_size = 2,
			completed_tile_count = 3,
			required_tile_count = 4,
			completed_tile_size = 5,
			required_resource_count = 6,
			required_resource_count_is_precise = true,
			complete = false,
		},
	)
}

// Every value of the enums that an event's payload carries, and the counts
// past an `i64`.
@(test)
port__events__payload_values_keep_their_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	id, _ := mln_engine.data_tile_id_try_make(4, mln_style.canonical_tile_id_make(3, 1, 2))
	events := make([dynamic]mln_runtime.Runtime_Event, context.temp_allocator)

	Operation :: struct {
		op:       mln_engine.Tile_Operation,
		expected: mln_tile_operation,
	}
	operations := [?]Operation {
		{.Requested_From_Cache, .REQUESTED_FROM_CACHE},
		{.Requested_From_Network, .REQUESTED_FROM_NETWORK},
		{.Load_From_Network, .LOAD_FROM_NETWORK},
		{.Load_From_Cache, .LOAD_FROM_CACHE},
		{.Start_Parse, .START_PARSE},
		{.End_Parse, .END_PARSE},
		{.Error, .ERROR},
		{.Cancelled, .CANCELLED},
	}
	testing.expect_value(t, len(operations), len(mln_engine.Tile_Operation))
	for operation in operations {
		append(&events, map_event(1, 2, mln_engine.Map_Event_Tile_Action{op = operation.op, id = id, source_id = "s"}))
	}
	Reason :: struct {
		reason:   mln_engine.Reason,
		expected: mln_resource_error_reason,
	}
	reasons := [?]Reason {
		{.Not_Found, .NOT_FOUND},
		{.Server, .SERVER},
		{.Connection, .CONNECTION},
		{.Rate_Limit, .RATE_LIMIT},
		{.Other, .OTHER},
	}
	testing.expect_value(t, len(reasons), len(mln_engine.Reason))
	for reason in reasons {
		error := mln_engine.resource_error_make(reason.reason, "no tile")
		append(
			&events,
			event(
				mln_runtime.Event_Source_Runtime{},
				mln_runtime.Runtime_Event_Kind_Offline_Region_Response_Error{region_id = 5, error = error},
			),
		)
	}
	Change :: struct {
		change:   mln_engine.Camera_Change,
		expected: mln_runtime_event_camera_change,
	}
	changes := [?]Change {
		{
			{mode = .Immediate, source = .Command, parts = {pan = true}, gesture_in_progress = true},
			{mode = .IMMEDIATE, source = .COMMAND, parts = {.PAN}, gesture_in_progress = true},
		},
		{
			{mode = .Animated, source = .Momentum, parts = {zoom = true}, transition_in_progress = true},
			{mode = .ANIMATED, source = .MOMENTUM, parts = {.ZOOM}, transition_in_progress = true},
		},
		{
			{mode = .Animated, source = .Gesture, parts = {bearing = true}},
			{mode = .ANIMATED, source = .GESTURE, parts = {.BEARING}},
		},
		{
			{mode = .Animated, source = .Gesture, parts = {pitch = true}},
			{mode = .ANIMATED, source = .GESTURE, parts = {.PITCH}},
		},
	}
	for change in changes {
		append(&events, map_event(1, 2, mln_engine.Map_Event_Camera_Did_Change(change.change)))
	}
	motions := [?]mln_engine.Camera_Motion_State{{gesture_in_progress = true}, {transition_in_progress = true}}
	append(&events, map_event(1, 2, mln_engine.Map_Event_Camera_Is_Changing(motions[0])))
	append(&events, map_event(1, 2, mln_engine.Map_Event_Camera_Motion_Changed(motions[1])))
	append(&events, map_event(1, 2, mln_engine.Camera_Notch{axis = .Zoom, value = 1.5, kind = 2, source = .Active}))
	append(&events, map_event(1, 2, mln_engine.Camera_Notch{axis = .Bearing, value = 2.5, kind = 3, source = .Active}))
	stats := mln_gfx.Rendering_Stats {
		rendering_time   = 0.25,
		num_frames       = max(u64),
		num_draw_calls   = 7,
		total_draw_calls = u64(max(i64)) + 1,
	}
	status_ := mln_engine.Render_Frame_Status {
		mode              = .Partial,
		placement_changed = true,
		rendering_stats   = mln_gfx.shared_rendering_stats_create(stats),
	}
	defer support.arc_release(status_.rendering_stats)
	append(&events, map_event(1, 2, status_))

	batch := event_batch_make(events[:], 7, test_map_handles(0))
	defer event_batch_destroy(&batch)
	got := batch.events[:]
	if !testing.expect_value(t, len(got), len(events)) {
		return
	}
	for operation in operations {
		testing.expect_value(t, got[0].payload.tile_action.operation, operation.expected)
		testing.expect_value(t, got[0].payload.tile_action.tile_id.canonical_z, 3)
		testing.expect_value(t, got[0].payload.tile_action.tile_id.canonical_x, 1)
		got = got[1:]
	}
	for reason in reasons {
		testing.expect_value(t, got[0].payload.offline_region_response_error.reason, reason.expected)
		got = got[1:]
	}
	for change in changes {
		testing.expect_value(t, got[0].type, mln_runtime_event_type.MAP_CAMERA_DID_CHANGE)
		testing.expect_value(t, got[0].payload_type, mln_runtime_event_payload_type.CAMERA_CHANGE)
		testing.expect_value(t, got[0].payload.camera_change, change.expected)
		got = got[1:]
	}
	for motion, i in motions {
		testing.expect_value(
			t,
			got[0].type,
			mln_runtime_event_type.MAP_CAMERA_IS_CHANGING if i == 0 else .MAP_CAMERA_MOTION_CHANGED,
		)
		testing.expect_value(t, got[0].payload_type, mln_runtime_event_payload_type.CAMERA_MOTION)
		testing.expect_value(t, got[0].payload.camera_motion.gesture_in_progress, motion.gesture_in_progress)
		testing.expect_value(t, got[0].payload.camera_motion.transition_in_progress, motion.transition_in_progress)
		got = got[1:]
	}
	testing.expect_value(
		t,
		got[0].payload.camera_notch,
		mln_runtime_event_camera_notch{axis = .ZOOM, value = 1.5, kind = 2, source = .ACTIVE},
	)
	testing.expect_value(t, got[1].payload.camera_notch.axis, mln_camera_axis.BEARING)
	frame := got[2].payload.render_frame
	testing.expect_value(t, frame.mode, mln_render_mode.PARTIAL)
	testing.expect_value(t, frame.needs_repaint, false)
	testing.expect_value(t, frame.placement_changed, true)
	testing.expect_value(
		t,
		frame.stats,
		mln_rendering_stats {
			encoding_time_ms = 0.0,
			rendering_time_ms = 250.0,
			frame_count = max(i64),
			draw_call_count = 7,
			total_draw_call_count = max(i64),
		},
	)
}

// The map events whose text goes to the message or to the payload, and those
// without a payload, whose bytes are all zero.
@(test)
port__events__text_goes_to_the_message_or_the_payload :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_stack := make(mln_engine.Font_Stack)
	defer delete(font_stack)
	append(&font_stack, "Noto")
	events := [?]mln_runtime.Runtime_Event {
		map_event(1, 2, mln_engine.Map_Event_Loading_Failed{error = mln_style.Style_Load_Error_Parse("bad style")}),
		map_event(1, 2, mln_engine.Map_Event_Render_Error(mln_style.error_failed("no memory"))),
		map_event(1, 2, mln_engine.Map_Event_Style_Image_Missing{id = "icon"}),
		map_event(1, 2, mln_engine.Map_Event_Source_Changed{source_id = "tiles"}),
		map_event(
			1,
			2,
			mln_engine.Map_Event_Glyphs_Requested {
				font_stack = font_stack,
				range = mln_engine.Glyph_Range{first = 0, second = 255, font = mln_engine.Glyph_Font_Face(3)},
			},
		),
		map_event(
			1,
			2,
			mln_engine.Map_Event_Glyphs_Loaded {
				range = mln_engine.Glyph_Range{first = 0, second = 255, font = mln_engine.Glyph_Font_Font_PBF},
			},
		),
		map_event(1, 2, mln_engine.Map_Event_Sprite_Requested{sprite = mln_style.Sprite{id = "a", sprite_url = "b"}}),
		map_event(1, 2, mln_engine.Render_Mode.Full),
	}
	batch := event_batch_make(events[:], 7, test_map_handles(0))
	defer event_batch_destroy(&batch)
	got := batch.events[:]
	if !testing.expect_value(t, len(got), len(events)) {
		return
	}
	message :: proc(event_: ^mln_runtime_event) -> string {
		text, _ := tests_text(event_.message)
		return text
	}
	testing.expect_value(t, got[0].payload.loading_failed.error, mln_map_load_error.STYLE_PARSE)
	testing.expect_value(t, message(&got[0]), "bad style")

	testing.expect_value(t, got[1].type, mln_runtime_event_type.MAP_RENDER_ERROR)
	testing.expect_value(t, got[1].payload_type, mln_runtime_event_payload_type.NONE)
	testing.expect_value(t, message(&got[1]), "no memory")

	testing.expect_value(t, got[2].payload_type, mln_runtime_event_payload_type.STYLE_IMAGE)
	text, _ := tests_text(got[2].payload.style_image.image_id)
	testing.expect_value(t, text, "icon")
	testing.expect_value(t, message(&got[2]), "")

	testing.expect_value(t, got[3].payload_type, mln_runtime_event_payload_type.SOURCE_CHANGED)
	text, _ = tests_text(got[3].payload.source_changed.source_id)
	testing.expect_value(t, text, "tiles")

	testing.expect_value(t, got[4].type, mln_runtime_event_type.MAP_GLYPHS_REQUESTED)
	testing.expect_value(t, got[4].payload_type, mln_runtime_event_payload_type.GLYPHS)
	testing.expect_value(t, got[4].payload.glyphs.font_face, true)
	testing.expect_value(t, got[4].payload.glyphs.font_count, 1)
	testing.expect_value(t, message(&got[4]), "")

	testing.expect_value(t, got[5].type, mln_runtime_event_type.MAP_GLYPHS_LOADED)
	testing.expect_value(t, got[5].payload_type, mln_runtime_event_payload_type.GLYPHS)
	testing.expect(t, got[5].payload.glyphs.font_stack == nil && got[5].payload.glyphs.font_count == 0)

	testing.expect_value(t, got[6].type, mln_runtime_event_type.MAP_SPRITE_REQUESTED)
	text, _ = tests_text(got[6].payload.sprite.url)
	testing.expect_value(t, text, "b")

	testing.expect_value(t, got[7].payload_type, mln_runtime_event_payload_type.NONE)
	zeros := (^[size_of(mln_runtime_event_payload)]u8)(&got[7].payload)^
	testing.expect_value(t, zeros, [size_of(mln_runtime_event_payload)]u8{})
}
