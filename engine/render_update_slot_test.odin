#+test
#+private file
package mln_engine

// What an update slot does as it is destroyed and through its groups, and the
// updates it hands over.

import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A waker that counts its runs in `runs`: one strong reference.
counting_waker :: proc(runs: ^int) -> ^Event_Queue_Waker {
	return support.arc_closure_create(runs, proc(env: rawptr) {(^^int)(env)^^ += 1})
}

// Destroying a slot: with an update shown, another held by a group and a
// request pending, the slot lets go of all three, says it is closed, and runs
// its readers' wakers.
@(test)
port__render__update_slot__a_dropped_slot_lets_go_of_its_updates_and_wakes_its_readers :: proc(t: ^testing.T) {
	testkit.begin(t)
	shown := support.arc_create(Update_Parameters{})
	defer support.arc_release(shown)
	held := support.arc_create(Update_Parameters{})
	defer support.arc_release(held)
	runs := 0

	slot := update_slot_make()
	defer update_slot_destroy(&slot)
	reader := update_slot_reader(&slot)
	defer update_reader_destroy(&reader)
	update_reader_set_waker(&reader, counting_waker(&runs))

	update_slot_publish(&slot, support.arc_clone(shown))
	update_slot_begin_group(&slot)
	update_slot_publish(&slot, support.arc_clone(held))
	update_slot_set_pending_still_image(&slot, Still_Image_Id(7))
	testing.expect_value(t, runs, 1)
	testing.expect_value(t, support.arc_strong_count(shown), 2)
	testing.expect_value(t, support.arc_strong_count(held), 2)
	testing.expect(t, !update_reader_is_closed(&reader))

	update_slot_destroy(&slot)
	testing.expect(t, update_reader_is_closed(&reader))
	testing.expect_value(t, runs, 2)
	testing.expect_value(t, support.arc_strong_count(shown), 1)
	testing.expect_value(t, support.arc_strong_count(held), 1)
	testing.expect_value(t, update_reader_pending_still_image(&reader), Still_Image_Id(0))
	latest, ok := update_reader_latest(&reader)
	defer update_destroy(&latest)
	testing.expect(t, !ok)
}

// A reader that goes takes its waker with it, and leaves the wakers of the
// slot's other readers.
@(test)
port__render__update_slot__a_dropped_reader_takes_only_its_waker :: proc(t: ^testing.T) {
	testkit.begin(t)
	runs, others_runs := 0, 0

	slot := update_slot_make()
	defer update_slot_destroy(&slot)
	reader := update_slot_reader(&slot)
	defer update_reader_destroy(&reader)
	other := update_reader_clone(&reader)
	defer update_reader_destroy(&other)
	testing.expect(t, update_reader_ptr_eq(&reader, &other))
	waker := counting_waker(&runs)
	defer support.arc_release(waker)
	update_reader_set_waker(&reader, support.arc_clone(waker))
	update_reader_set_waker(&other, counting_waker(&others_runs))

	update_slot_publish(&slot, support.arc_create(Update_Parameters{}))
	testing.expect_value(t, runs, 1)
	testing.expect_value(t, others_runs, 1)
	testing.expect_value(t, support.arc_strong_count(waker), 2)

	update_reader_destroy(&reader)
	testing.expect_value(t, support.arc_strong_count(waker), 1)
	update_slot_publish(&slot, support.arc_create(Update_Parameters{}))
	testing.expect_value(t, runs, 1)
	testing.expect_value(t, others_runs, 2)
}

// An update that nothing else holds.
update_of :: proc(pixel_ratio: f32) -> ^Update_Parameters {
	return support.arc_create(Update_Parameters{pixel_ratio = pixel_ratio}, update_parameters_destroy)
}

// The update `slot`'s readers see: its generation and pixel ratio.
expect_latest :: proc(
	t: ^testing.T,
	reader: ^Update_Reader,
	generation: u64,
	pixel_ratio: f32,
	loc := #caller_location,
) {
	update, ok := update_reader_latest(reader)
	defer update_destroy(&update)
	testing.expect(t, ok, loc = loc)
	if !ok do return
	testing.expect_value(t, update.generation, generation, loc = loc)
	testing.expect_value(t, update.parameters.pixel_ratio, pixel_ratio, loc = loc)
	testing.expect_value(t, update_reader_generation(reader), generation, loc = loc)
}

// While a group or the hold is open, what is published waits, and only the
// latest of it shows, once, when the last of them ends.
@(test)
port__render__update_slot__groups_and_the_hold_keep_updates_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := update_slot_make()
	defer update_slot_destroy(&slot)
	reader := update_slot_reader(&slot)
	defer update_reader_destroy(&reader)
	runs := 0
	update_reader_set_waker(&reader, counting_waker(&runs))
	testing.expect_value(t, update_reader_generation(&reader), 0)
	_, ok := update_slot_latest(&slot)
	testing.expect(t, !ok)

	update_slot_publish(&slot, update_of(1))
	expect_latest(t, &reader, 1, 1)
	testing.expect_value(t, runs, 1)

	update_slot_begin_group(&slot)
	update_slot_begin_group(&slot)
	testing.expect_value(t, update_slot_group_depth(&slot), 2)
	testing.expect_value(t, update_slot_pending_generation(&slot), 1)
	update_slot_publish(&slot, update_of(2))
	update_slot_publish(&slot, update_of(3))
	testing.expect_value(t, update_slot_pending_generation(&slot), 2)
	testing.expect(t, update_slot_end_group(&slot) == nil)
	testing.expect_value(t, update_slot_group_depth(&slot), 1)
	expect_latest(t, &reader, 1, 1)

	// The hold goes on after the groups, and a group after the hold.
	update_slot_hold(&slot)
	testing.expect(t, update_slot_end_group(&slot) == nil)
	expect_latest(t, &reader, 1, 1)
	update_slot_begin_group(&slot)
	update_slot_release(&slot)
	expect_latest(t, &reader, 1, 1)
	testing.expect_value(t, runs, 1)
	testing.expect(t, update_slot_end_group(&slot) == nil)
	expect_latest(t, &reader, 2, 3)
	testing.expect_value(t, update_slot_generation(&slot), 2)
	testing.expect_value(t, runs, 2)

	// Ends that hold nothing back show nothing.
	update_slot_hold(&slot)
	update_slot_release(&slot)
	testing.expect_value(t, runs, 2)
	update_slot_hold(&slot)
	update_slot_publish(&slot, update_of(4))
	expect_latest(t, &reader, 2, 3)
	update_slot_release(&slot)
	expect_latest(t, &reader, 3, 4)
	testing.expect_value(t, runs, 3)

	err := update_slot_end_group(&slot)
	testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_State)
	testing.expect_value(t, err.message, "the map has no open command group")
	testing.expect_value(t, update_slot_group_depth(&slot), 0)

	update_slot_set_pending_still_image(&slot, 5)
	testing.expect_value(t, update_slot_pending_still_image(&slot), 5)
	testing.expect_value(t, update_reader_pending_still_image(&reader), 5)
}

// A snapshot of a frame of pixels, "pixels", and, with `gpu`, one of a texture,
// "texture".
frames_with :: proc(gpu: bool) -> ^Shared_Image_Frames {
	frames := make(Image_Frames)
	frames[strings.clone("pixels")] = shared_image_frame_create(Image_Frame({}))
	if gpu {
		texture := Image_Frame_Texture {
			source = mln_gfx.gpu_image_create(int(7)),
			region = {size = {1, 1}},
		}
		frames[strings.clone("texture")] = shared_image_frame_create(texture)
	}
	return shared_image_frames_create(frames)
}

// An update's textures go, in the update shown and the one held back, and its
// pixels and the lists without a texture stay as they are.
@(test)
port__render__update_slot__clearing_the_gpu_frames_keeps_the_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot := update_slot_make()
	defer update_slot_destroy(&slot)
	reader := update_slot_reader(&slot)
	defer update_reader_destroy(&reader)
	runs := 0
	update_slot_clear_gpu_frames(&slot)

	lists := [4]^Shared_Image_Frames{frames_with(true), frames_with(false), frames_with(false), frames_with(true)}
	defer for list in lists {
		support.arc_release(list)
	}
	publish :: proc(slot: ^Update_Slot, pixel_ratio: f32, images, sources: ^Shared_Image_Frames) {
		parameters := update_of(pixel_ratio)
		parameters.image_frames = support.arc_clone(images)
		parameters.image_source_frames = support.arc_clone(sources)
		update_slot_publish(slot, parameters)
	}
	publish(&slot, 1, lists[0], lists[1])
	update_slot_begin_group(&slot)
	publish(&slot, 2, lists[2], lists[3])
	update_reader_set_waker(&reader, counting_waker(&runs))
	update_slot_clear_gpu_frames(&slot)
	testing.expect_value(t, runs, 0)
	expect_latest(t, &reader, 1, 1)

	expect_cleared :: proc(t: ^testing.T, cleared, kept, old, same: ^Shared_Image_Frames) {
		testing.expect(t, cleared != old && kept == same)
		testing.expect_value(t, len(cleared.image_frames), 1)
		testing.expect(t, cleared.image_frames["pixels"] == old.image_frames["pixels"])
		// The update that had the texture is gone.
		testing.expect_value(t, support.arc_strong_count(old), 1)
	}
	shown, _ := update_slot_latest(&slot)
	defer update_destroy(&shown)
	expect_cleared(t, shown.parameters.image_frames, shown.parameters.image_source_frames, lists[0], lists[1])
	testing.expect(t, update_slot_end_group(&slot) == nil)
	held, _ := update_slot_latest(&slot)
	defer update_destroy(&held)
	testing.expect_value(t, held.parameters.pixel_ratio, 2)
	expect_cleared(t, held.parameters.image_source_frames, held.parameters.image_frames, lists[3], lists[2])

	// Nothing to clear leaves the update as it is.
	update_slot_clear_gpu_frames(&slot)
	again, _ := update_slot_latest(&slot)
	defer update_destroy(&again)
	testing.expect(t, again.parameters == held.parameters)
}

@(test)
port__render__update_parameters__ids_count_up_from_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, still_image_id_after(0), 1)
	testing.expect_value(t, still_image_id_after(1), 2)
	testing.expect_value(t, still_image_id_after(max(Still_Image_Id)), max(Still_Image_Id))
	testing.expect_value(t, u64(Still_Image_Id(9)), 9)
	testing.expect_value(t, slice.cmp(Still_Image_Id(2), Still_Image_Id(10)), slice.Ordering.Less)
	testing.expect_value(t, update_id_next(0), 1)
	testing.expect_value(t, update_id_next(7), 8)
}

@(test)
port__render__update_parameters__epochs_compare_by_their_counters :: proc(t: ^testing.T) {
	testkit.begin(t)
	epochs := host_expression_epochs_default()
	defer host_expression_epochs_destroy(&epochs)
	epochs.all = 3
	mln_style.sorted_map_insert(&epochs.by_name, strings.clone("f"), 4)
	copied := host_expression_epochs_clone(&epochs)
	defer host_expression_epochs_destroy(&copied)
	testing.expect(t, host_expression_epochs_equal(&epochs, &copied))
	copied.all = 4
	testing.expect(t, !host_expression_epochs_equal(&epochs, &copied))
	copied.all = 3
	mln_style.sorted_map_insert(&copied.by_name, strings.clone("f"), 5)
	testing.expect(t, !host_expression_epochs_equal(&epochs, &copied))
	count, _ := mln_style.sorted_map_get(&epochs.by_name, "f")
	testing.expect_value(t, count^, 4)
}

// A copy of an update holds a reference of its own to each part, and gives it
// back.
@(test)
port__render__update_parameters__a_copy_shares_every_part :: proc(t: ^testing.T) {
	testkit.begin(t)
	Counted :: struct {
		using arc:   support.Arc,
		file_source: File_Source,
		elevation:   Elevation,
	}
	counted := support.arc_create(Counted{})
	defer support.arc_release(counted)
	counted.file_source.owner = &counted.arc
	counted.elevation.owner = &counted.arc

	parameters := Update_Parameters {
		pixel_ratio            = 2,
		view                   = view_default(),
		style                  = mln_style.shared_style_create({}),
		image_frames           = frames_with(false),
		image_source_frames    = frames_with(false),
		font_faces             = shared_font_faces_create({}),
		feature_states         = shared_feature_states_by_source_create({}),
		file_source            = file_source_retain(&counted.file_source),
		update_id              = 6,
		elevation              = elevation_retain(&counted.elevation),
		host_expression_epochs = support.arc_create(Host_Expression_Epochs{all = 1}, host_expression_epochs_destroy),
	}
	counts :: proc(p: ^Update_Parameters) -> [7]int {
		return {
			support.arc_strong_count(p.view),
			support.arc_strong_count(p.style),
			support.arc_strong_count(p.image_frames),
			support.arc_strong_count(p.image_source_frames),
			support.arc_strong_count(p.font_faces),
			support.arc_strong_count(p.feature_states),
			support.arc_strong_count(p.host_expression_epochs),
		}
	}
	testing.expect_value(t, counts(&parameters), [7]int{1, 1, 1, 1, 1, 1, 1})
	copied := update_parameters_clone(&parameters)
	testing.expect_value(t, counts(&parameters), [7]int{2, 2, 2, 2, 2, 2, 2})
	testing.expect_value(t, support.arc_strong_count(counted), 5)
	testing.expect(t, copied.style == parameters.style && copied.pixel_ratio == 2 && copied.update_id == 6)
	update_parameters_destroy(&copied)
	testing.expect_value(t, counts(&parameters), [7]int{1, 1, 1, 1, 1, 1, 1})
	testing.expect_value(t, support.arc_strong_count(counted), 3)
	testing.expect_value(t, copied.pixel_ratio, 0)
	update_parameters_destroy(&parameters)
	update_parameters_destroy(&parameters)
	testing.expect_value(t, support.arc_strong_count(counted), 1)
}
