#+test
#+private file
package mln_ffi_runtime

import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import "mln:support/testkit"

@(test)
event__tests__the_masks_have_the_c_apis_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, transmute(u64)Event_Mask{.Map_Camera_Will_Change}, 1 << 1)
	testing.expect_value(t, transmute(u64)EVENT_MASK_ALL, 0x07FF_FFFE)
	testing.expect_value(t, transmute(u64)EVENT_MASK_ALL_RUNTIME_EVENTS, 0b11 << 17)
	testing.expect_value(t, testkit.maybe(event_mask_from_bits(1)), nil)
	testing.expect_value(t, testkit.maybe(event_mask_from_bits(1 << 27)), nil)
	testing.expect_value(t, testkit.maybe(event_mask_from_bits(transmute(u64)EVENT_MASK_ALL)), EVENT_MASK_ALL)
}

@(test)
event__tests__a_mask_adds_and_removes_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	mask := Event_Mask{} + {.Map_Idle}
	testing.expect(t, .Map_Idle in mask)
	testing.expect(t, .Map_Style_Loaded not_in mask)
	testing.expect_value(t, mask - {.Map_Idle}, Event_Mask{})
}

// Each kind of event has the C API's type of its own.
@(test)
port__event__each_kind_has_its_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		event:    mln_engine.Map_Event,
		expected: Event_Type,
	}
	cases := []Case {
		{mln_engine.Map_Event_Camera_Will_Change{}, .Map_Camera_Will_Change},
		{mln_engine.Map_Event_Camera_Is_Changing{}, .Map_Camera_Is_Changing},
		{mln_engine.Map_Event_Camera_Did_Change{}, .Map_Camera_Did_Change},
		{mln_engine.Camera_Notch{}, .Map_Camera_Notch},
		{mln_engine.Map_Event_Camera_Motion_Changed{}, .Map_Camera_Motion_Changed},
		{mln_engine.Map_Event_Style_Loaded{}, .Map_Style_Loaded},
		{mln_engine.Map_Event_Loading_Started{}, .Map_Loading_Started},
		{mln_engine.Map_Event_Loading_Finished{}, .Map_Loading_Finished},
		{mln_engine.Map_Event_Loading_Failed{}, .Map_Loading_Failed},
		{mln_engine.Map_Event_Idle{}, .Map_Idle},
		{mln_engine.Map_Event_Render_Error(nil), .Map_Render_Error},
		{mln_engine.Map_Event_Render_Frame_Started{}, .Map_Render_Frame_Started},
		{mln_engine.Render_Frame_Status{}, .Map_Render_Frame_Finished},
		{mln_engine.Map_Event_Render_Map_Started{}, .Map_Render_Map_Started},
		{mln_engine.Render_Mode.Full, .Map_Render_Map_Finished},
		{mln_engine.Map_Event_Style_Image_Missing{}, .Map_Style_Image_Missing},
		{mln_engine.Map_Event_Tile_Action{}, .Map_Tile_Action},
		{mln_engine.Map_Event_Source_Changed{}, .Map_Source_Changed},
		{mln_engine.Map_Event_Glyphs_Requested{}, .Map_Glyphs_Requested},
		{mln_engine.Map_Event_Glyphs_Loaded{}, .Map_Glyphs_Loaded},
		{mln_engine.Map_Event_Glyphs_Error{}, .Map_Glyphs_Error},
		{mln_engine.Map_Event_Sprite_Requested{}, .Map_Sprite_Requested},
		{mln_engine.Map_Event_Sprite_Loaded{}, .Map_Sprite_Loaded},
		{mln_engine.Map_Event_Sprite_Error{}, .Map_Sprite_Error},
	}
	seen := Event_Mask{}
	for c in cases {
		kind := Runtime_Event_Kind(c.event)
		testing.expect_value(t, runtime_event_kind_event_type(&kind), c.expected)
		seen += {c.expected}
	}
	testing.expect_value(t, seen, EVENT_MASK_ALL_MAP_EVENTS)
	status := Runtime_Event_Kind(Runtime_Event_Kind_Offline_Region_Status_Changed{})
	testing.expect_value(t, runtime_event_kind_event_type(&status), Event_Type.Offline_Region_Status_Changed)
	failed := Runtime_Event_Kind(Runtime_Event_Kind_Offline_Region_Response_Error{})
	testing.expect_value(t, runtime_event_kind_event_type(&failed), Event_Type.Offline_Region_Response_Error)
}

// A clone of an event owns its strings and errors, and its source names the map.
@(test)
port__event__a_clone_owns_what_the_event_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	missing := Runtime_Event {
		source = Event_Source_Map{id = Map_Id(3), generation = 7},
		kind = mln_engine.Map_Event(mln_engine.Map_Event_Style_Image_Missing{id = strings.clone("pin")}),
	}
	clone := runtime_event_clone(&missing)
	runtime_event_destroy(&missing)
	runtime_event_destroy(&missing)
	testing.expect_value(t, clone.source, Event_Source(Event_Source_Map{id = Map_Id(3), generation = 7}))
	testing.expect_value(t, testkit.maybe(event_source_map_id(clone.source)), Map_Id(3))
	testing.expect_value(t, testkit.maybe(event_source_map_id(Event_Source_Runtime{})), nil)
	held, is_map := clone.kind.(mln_engine.Map_Event)
	image, is_missing := held.(mln_engine.Map_Event_Style_Image_Missing)
	testing.expect(t, is_map && is_missing && image.id == "pin")
	runtime_event_destroy(&clone)

	failed := Runtime_Event {
		kind = Runtime_Event_Kind_Offline_Region_Response_Error {
			region_id = 9,
			error = mln_engine.resource_error_make(.Server, "gone"),
		},
	}
	clone = runtime_event_clone(&failed)
	free_all(context.temp_allocator)
	response, is_response := clone.kind.(Runtime_Event_Kind_Offline_Region_Response_Error)
	testing.expect(t, is_response && response.region_id == 9)
	testing.expect(t, response.error != nil && response.error.reason == .Server && response.error.message == "gone")
	runtime_event_destroy(&clone)
}

// No metadata and an empty one differ.
@(test)
port__offline_update__a_clone_is_equal_and_owns_its_metadata :: proc(t: ^testing.T) {
	testkit.begin(t)
	metadata := make(mln_engine.Offline_Region_Metadata)
	append(&metadata, 1, 2)
	update := Offline_Region_Update{metadata, .Active, Event_Mask{}}
	clone := offline_region_update_clone(&update)
	defer offline_region_update_destroy(&clone)
	testing.expect(t, offline_region_update_equal(&update, &clone))
	metadata[1] = 3
	testing.expect(t, !offline_region_update_equal(&update, &clone))
	metadata[1] = 2
	update.observed_events = nil
	testing.expect(t, !offline_region_update_equal(&update, &clone))
	update.observed_events = Event_Mask{}
	update.download_state = .Inactive
	testing.expect(t, !offline_region_update_equal(&update, &clone))
	offline_region_update_destroy(&update)

	empty := Offline_Region_Update {
		metadata = make(mln_engine.Offline_Region_Metadata),
	}
	defer offline_region_update_destroy(&empty)
	testing.expect(t, !offline_region_update_equal(&update, &empty))
	testing.expect(t, offline_region_update_equal(&update, &Offline_Region_Update{}))
}
