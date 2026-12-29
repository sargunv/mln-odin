#+test
package mln_ffi_c

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"

// What the tests of dynamic images on each backend share.
//
// The helpers here take no `t`, as the package's shared ones: a failed assert
// ends the test with its message. A test returns at the first failed command,
// whose release it would otherwise wait for.

NO_SYNC :: mln_gpu_sync {
	size   = 0,
	kind   = .CPU_COMPLETE,
	handle = 0,
	value  = 0,
}

NO_RELEASE :: mln_gpu_image_release {
	callback          = nil,
	user_data         = nil,
	release_user_data = nil,
	queue             = NULL,
}

// Tracks `on_release` callback (`<tag>c`) and `release_user_data` (`<tag>r`)
// invocations with a condvar so tests wait deterministically on events.
//
// Its memory, and that of its registrations, is the process allocator's, as
// the library may release them once the test has its result.
Release_Tracker :: struct {
	using arc:    support.Arc,
	events_mutex: sync.Mutex,
	events:       strings.Builder, // Owned. guarded by events_mutex
	changed:      sync.Cond,
}

// The user data of a registration.
Release_Tracker_Entry :: struct {
	tracker: ^Release_Tracker, // Strong.
	tag:     rune,
}

// A strong reference; let go of it with `support.arc_release`.
release_tracker_create :: proc() -> ^Release_Tracker {
	allocator := support.process_allocator()
	return support.arc_create(
		Release_Tracker{events = strings.builder_make(allocator)},
		release_tracker_destroy,
		allocator,
	)
}

release_tracker_destroy :: proc(self: ^Release_Tracker) {
	strings.builder_destroy(&self.events)
}

// The registration takes a reference of its own to the tracker.
release_tracker_registration :: proc(self: ^Release_Tracker, tag: rune) -> mln_gpu_image_release {
	entry := new_clone(Release_Tracker_Entry{support.arc_clone(self), tag}, support.process_allocator())
	return mln_gpu_image_release {
		callback = release_tracker_on_callback,
		user_data = entry,
		release_user_data = release_tracker_on_release_data,
		queue = NULL,
	}
}

release_tracker_on_callback :: proc "c" (user_data: rawptr) {
	context = library_context()
	// `user_data` is the boxed `Release_Tracker_Entry` kept alive until
	// `release_tracker_on_release_data`.
	entry := (^Release_Tracker_Entry)(user_data)
	tracker, tag := entry.tracker, entry.tag
	sync.guard(&tracker.events_mutex)
	strings.write_rune(&tracker.events, tag)
	strings.write_rune(&tracker.events, 'c')
	sync.cond_broadcast(&tracker.changed)
}

release_tracker_on_release_data :: proc "c" (user_data: rawptr) {
	context = library_context()
	// This runs once after the last callback.
	entry := (^Release_Tracker_Entry)(user_data)
	tracker, tag := entry.tracker, entry.tag
	free(entry, support.process_allocator())
	defer support.arc_release(tracker)
	sync.guard(&tracker.events_mutex)
	strings.write_rune(&tracker.events, tag)
	strings.write_rune(&tracker.events, 'r')
	sync.cond_broadcast(&tracker.changed)
}

// The events so far, in temp memory.
release_tracker_snapshot :: proc(self: ^Release_Tracker) -> string {
	sync.guard(&self.events_mutex)
	return strings.clone(strings.to_string(self.events), context.temp_allocator)
}

release_tracker_wait_for :: proc(self: ^Release_Tracker, expected: string) {
	sync.guard(&self.events_mutex)
	for strings.to_string(self.events) != expected {
		sync.cond_wait(&self.changed, &self.events_mutex)
	}
}

// The events so far, in temp memory, which it empties the tracker of.
release_tracker_take :: proc(self: ^Release_Tracker) -> string {
	sync.guard(&self.events_mutex)
	defer strings.builder_reset(&self.events)
	return strings.clone(strings.to_string(self.events), context.temp_allocator)
}

region :: proc(kind: mln_dynamic_image_target_kind, id: string, x, width, height: u32) -> mln_dynamic_image_region {
	return mln_dynamic_image_region{kind = kind, id = view(id), x = x, y = 0, width = width, height = height}
}

create_device :: proc(backend: mln_render_backend) -> (device: mln_gpu_device, ok: bool) {
	opts := sized(mln_gpu_device_options)
	opts.fields = {.BACKEND}
	opts.backend = backend
	device = NULL
	status_ := _export_mln_gpu_device_create(&opts, &device, nil)
	return device, status_ == .OK
}

// `err` is `.OK` on success.
texture_info :: proc(
	tex: mln_gpu_texture,
	kind: mln_gpu_texture_kind,
) -> (
	info: mln_gpu_texture_info,
	err: mln_status,
) {
	info = sized(mln_gpu_texture_info)
	err = _export_mln_gpu_texture_get_info(tex, kind, &info, nil)
	return info, err
}

texture_frame :: proc(texture: mln_gpu_texture, on_release: mln_gpu_image_release) -> mln_gpu_image_frame {
	return mln_gpu_image_frame {
		size = size_of(mln_gpu_image_frame),
		kind = .TEXTURE,
		data = mln_gpu_image_frame_data{texture = mln_gpu_texture_image_frame{texture = texture}},
		ready_sync = NO_SYNC,
		on_release = on_release,
	}
}

// Native handles in `frame` stay alive for the call.
publish_frame :: proc(map_: mln_map, frame: ^mln_gpu_image_frame, regions: []mln_dynamic_image_region) -> mln_status {
	published := waiter_make()
	status_ := _export_mln_map_update_dynamic_images(
		map_,
		frame,
		raw_data(regions),
		uint(len(regions)),
		&published.descriptor,
		nil,
	)
	if status_ != .OK {
		waiter_unused(published)
		return status_
	}
	return waiter_status(published)
}

map_with_images_and_source :: proc(runtime_: mln_runtime_, side: u32, loc := #caller_location) -> mln_map {
	options_ := tests_options(1.0)
	map_ := create_map(runtime_, &options_)
	styled := waiter_make()
	style := style_text(
		`{
                "version": 8,
                "sources": {
                    "overlay": {
                        "type": "image",
                        "coordinates": [[-180, 85], [180, 85], [180, -85], [-180, -85]]
                    }
                },
                "layers": [
                    {"id": "overlay", "type": "raster", "source": "overlay", "paint": {"raster-fade-duration": 0}}
                ]
            }`,
	)
	_export_mln_map_set_style(map_, &style, &styled.descriptor, nil)
	styled_status := waiter_status(styled)
	fmt.assertf(styled_status == .OK, "mln_map_set_style completed with %v", styled_status, loc = loc)
	for id in ([2]string{"left", "right"}) {
		registered := waiter_make()
		_export_mln_map_set_dynamic_style_image(map_, view(id), side, side, nil, &registered.descriptor, nil)
		registered_status := waiter_status(registered)
		fmt.assertf(
			registered_status == .OK,
			"mln_map_set_dynamic_style_image completed with %v",
			registered_status,
			loc = loc,
		)
	}
	return map_
}

map_attach_offscreen :: proc(map_: mln_map, device: mln_gpu_device, width, height: u32, loc := #caller_location) {
	target := offscreen_target(width, height)
	attached := waiter_make()
	attach := tests_attach_options()
	status_ := _export_mln_map_attach_target(map_, &target, device, &attach, &attached.descriptor, nil)
	attached_status := waiter_status(attached)
	fmt.assertf(
		status_ == .OK && attached_status == .OK,
		"mln_map_attach_target returned %v and completed with %v",
		status_,
		attached_status,
		loc = loc,
	)
}

create_gpu_texture :: proc(device: mln_gpu_device, width, height: u32, loc := #caller_location) -> mln_gpu_texture {
	tex: mln_gpu_texture = NULL
	status_ := _export_mln_gpu_texture_create(device, width, height, nil, &tex, nil)
	fmt.assertf(status_ == .OK, "mln_gpu_texture_create returned %v", status_, loc = loc)
	return tex
}

// Draws a map with `tex`, a texture of `device`'s that its frames may sample, as a style
// image and an image source, and disposes of both handles.
publish_render_and_release_texture :: proc(
	t: ^testing.T,
	device: mln_gpu_device,
	tex: mln_gpu_texture,
	tag: rune,
	loc := #caller_location,
) {
	runtime_ := create()
	map_ := map_with_images_and_source(runtime_, 4)
	map_attach_offscreen(map_, device, 16, 16)
	tracker := release_tracker_create()
	defer support.arc_release(tracker)
	frame := texture_frame(tex, release_tracker_registration(tracker, tag))
	regions := [2]mln_dynamic_image_region {
		region(.STYLE_IMAGE, "left", 0, 4, 4),
		region(.IMAGE_SOURCE, "overlay", 0, 4, 4),
	}
	if !testing.expect_value(t, publish_frame(map_, &frame, regions[:]), mln_status.OK, loc = loc) do return
	if !testing.expect_value(t, demand(map_, {.FORCE}, 1), mln_status.OK, loc = loc) do return
	testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED, loc = loc)
	detach_target(map_)
	release_tracker_wait_for(tracker, fmt.tprintf("%rc%rr", tag, tag))
	release_map(map_)
	tests_dispose(tex)
	tests_dispose(device)
	release(runtime_)
}
