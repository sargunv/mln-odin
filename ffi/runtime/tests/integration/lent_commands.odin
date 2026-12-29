#+test
package mln_ffi_runtime_tests_integration

// A layer of the tests' own type that draws with the backend's own GPU
// commands, which the frame lends it: its host draws a green quad in the map's
// render pass, at its place among the map's layers, over a red background and
// under a half-transparent blue one, or over both. A host that drew hears that
// the renderer stopped through the work the layer queues for after the GPU.
//
// What lent_commands_metal_darwin.odin and lent_commands_vulkan.odin use of this file is
// private to the package, the rest to the file.

import "core:fmt"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(private = "file")
SIDE :: 64

@(private = "file")
STYLE :: `{
  "version": 8,
  "sources": {},
  "layers": [
    {"id": "red", "type": "background", "paint": {"background-color": "#ff0000"}},
    {"id": "blue", "type": "background", "paint": {"background-color": "#0000ff", "background-opacity": 0.5}}
  ]
}`

// The frame size, and the depths of the frame's far plane and of the layer.
@(private)
Calls_Frame :: struct {
	width, height:          u32,
	far_depth, layer_depth: f64,
}

// What the host's callbacks saw. Crosses threads.
@(private)
Calls :: struct {
	using arc:         support.Arc,
	prerenders:        int, // atomic
	renders:           int, // atomic
	deinitializations: int, // atomic
	frame_mutex:       sync.Mutex,
	// The frame size and layer depth that the last render got.
	frame:             Maybe(Calls_Frame), // guarded by frame_mutex
}

// Reads and adds to a counter of `Calls` and of the hosts.
@(private)
calls_count :: proc(counter: ^int) -> int {
	return sync.atomic_load_explicit(counter, .Relaxed)
}

@(private)
calls_add :: proc(counter: ^int) {
	sync.atomic_add_explicit(counter, 1, .Relaxed)
}

@(private)
calls_prerender :: proc(self: ^Calls, parameters: ^Prerender_Parameters) {
	frame := parameters.frame
	fmt.assertf(frame.width == SIDE && frame.height == SIDE, "%d by %d", frame.width, frame.height)
	calls_add(&self.prerenders)
}

@(private)
calls_render :: proc(self: ^Calls, parameters: ^Render_Parameters) {
	// Every prerender of a frame comes before its renders.
	prerenders, renders := calls_count(&self.prerenders), calls_count(&self.renders)
	fmt.assertf(prerenders == renders + 1, "%d prerenders, %d renders", prerenders, renders)
	frame := parameters.frame
	if sync.guard(&self.frame_mutex) {
		self.frame = Calls_Frame{frame.width, frame.height, frame.transform.far_depth, parameters.layer_depth}
	}
	calls_add(&self.renders)
}

// A static map of the style on `runtime_`, with `host_`'s layer below the
// layer named `before`, or above every layer, and an attached offscreen target
// on `backend`. `ok` is false where the machine has no device of `backend`.
//
// Takes ownership of `host_`. Free the map with `mln_runtime.map_destroy`.
@(private = "file")
session :: proc(
	runtime_: ^mln_runtime.Runtime,
	backend: mln_gfx.Type,
	host_: ^Lending_Host,
	before: Maybe(string),
	loc := #caller_location,
) -> (
	map_: mln_runtime.Map,
	ok: bool,
) {
	device, has_device := device_of(backend)
	if !has_device {
		lending_host_release(host_)
		return {}, false
	}
	size := mln_style.Size{SIDE, SIDE}
	options := map_options()
	options.map_.map_mode = .Static
	options.map_.size = size
	options.map_.scale_factor = 1.0
	map_ = map_with(runtime_, options, loc)
	wait(command(&map_, mln_runtime.map_set_style_json, STYLE), loc)
	wait(command(&map_, mln_runtime.map_add_style_layer, layer("quad", host_), before), loc)
	target := mln_engine.Map_Target(mln_engine.Map_Target_Offscreen{size = size, device = device})
	wait(command(&map_, mln_runtime.map_attach_target, target, mln_runtime.Attach_Options{}), loc)
	return map_, true
}

// Draws a still image of `map_`, and reads its pixels. Free them with
// `mln_style.bitmap_image_destroy`.
@(private = "file")
still :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> mln_style.Premultiplied_Image {
	wait(command(map_, mln_runtime.map_request_still_image), loc)
	return wait(command(map_, mln_runtime.map_read_texture), loc)
}

// Renders the style with `host_`'s layer below the layer named `before`, or
// above every layer, on `backend`, and releases the map, which drops
// its renderer. `ok` is false where the machine has no device of `backend`.
//
// Takes ownership of `host_`. Free the image with
// `mln_style.bitmap_image_destroy`.
//
// It hides devices.odin's `render`.
@(private = "file")
render :: proc(
	backend: mln_gfx.Type,
	host_: ^Lending_Host,
	before: Maybe(string),
	loc := #caller_location,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	runtime_ := lends_runtime_(loc)
	defer test_runtime_destroy(&runtime_)
	map_ := session(&runtime_, backend, host_, before, loc) or_return
	defer mln_runtime.map_destroy(&map_)
	image = still(&map_, loc)
	wait(command(&map_, mln_runtime.map_release), loc)
	return image, true
}

@(private = "file")
assert_near :: proc(t: ^testing.T, actual, expected: [4]u8, what: string, loc := #caller_location) {
	near := true
	for channel, i in actual {
		near &&= abs(int(channel) - int(expected[i])) <= 3
	}
	testing.expectf(t, near, "%s: %v, expected about %v", what, actual, expected, loc = loc)
}

// Draws the quad under and over the blue layer on `backend`, and checks the
// pixels, the callbacks, and that the renderer deinitialized the host. `host_`
// gives a new host and its calls: a strong reference to each.
@(private)
check :: proc(t: ^testing.T, backend: mln_gfx.Type, host_: proc() -> (host: ^Lending_Host, calls: ^Calls)) {
	below, calls := host_()
	defer support.arc_release(calls)
	image, rendered := render(backend, below, "blue")
	if !rendered do return
	defer mln_style.bitmap_image_destroy(&image)
	assert_near(t, pixel(&image, SIDE / 2, SIDE / 2), {0, 128, 128, 255}, "the quad under the blue layer")
	assert_near(t, pixel(&image, 2, 2), {128, 0, 128, 255}, "the map around the quad")
	testing.expect_value(t, calls_count(&calls.prerenders), 1)
	testing.expect_value(t, calls_count(&calls.renders), 1)
	testing.expect(t, calls_count(&calls.deinitializations) == 1, "the renderer that drew the layer went")
	frame: Maybe(Calls_Frame)
	if sync.guard(&calls.frame_mutex) {
		frame = calls.frame
	}
	seen, ok := frame.?
	if testing.expect(t, ok, "a render") {
		testing.expect_value(t, seen.width, SIDE)
		testing.expect_value(t, seen.height, SIDE)
		far_depth, layer_depth := seen.far_depth, seen.layer_depth
		testing.expect(t, far_depth > 0.0 && far_depth < 1.0 && layer_depth > far_depth && layer_depth <= 1.0)
	}

	above, above_calls := host_()
	defer support.arc_release(above_calls)
	over, over_rendered := render(backend, above, nil)
	if !testing.expect(t, over_rendered, "a device, as for the first frame") do return
	defer mln_style.bitmap_image_destroy(&over)
	assert_near(t, pixel(&over, SIDE / 2, SIDE / 2), {0, 255, 0, 255}, "the quad over every layer")
	assert_near(t, pixel(&over, 2, 2), {128, 0, 128, 255}, "the map around the quad")
}

// How a host that drew hears that the renderer stopped, on each backend.

// A host that draws nothing, and counts how it ended.
@(private = "file")
Ending_Host :: struct {
	using arc:         support.Arc,
	lending_host:      Lending_Host,
	deinitializations: int, // atomic
	losses:            int, // atomic
}

@(private = "file", rodata)
ending_host_vtable := Lending_Host_VTable {
	deinitialize = ending_host_deinitialize,
	context_lost = ending_host_context_lost,
}

@(private = "file")
ending_host_deinitialize :: proc(lending_host: ^Lending_Host) {
	calls_add(&container_of(lending_host, Ending_Host, "lending_host").deinitializations)
}

@(private = "file")
ending_host_context_lost :: proc(lending_host: ^Lending_Host) {
	calls_add(&container_of(lending_host, Ending_Host, "lending_host").losses)
}

// The backends that this platform builds.
when mln_runtime.HAS_METAL && mln_runtime.HAS_VULKAN {
	@(private = "file")
	BACKENDS :: [?]mln_gfx.Type{.Metal, .Vulkan}
} else when mln_runtime.HAS_METAL {
	@(private = "file")
	BACKENDS :: [?]mln_gfx.Type{.Metal}
} else when mln_runtime.HAS_VULKAN && mln_runtime.HAS_D3D12 {
	@(private = "file")
	BACKENDS :: [?]mln_gfx.Type{.Vulkan, .D3_D12}
} else when mln_runtime.HAS_VULKAN {
	@(private = "file")
	BACKENDS :: [?]mln_gfx.Type{.Vulkan}
} else when mln_runtime.HAS_D3D12 {
	@(private = "file")
	BACKENDS :: [?]mln_gfx.Type{.D3_D12}
} else {
	@(private = "file")
	BACKENDS :: [0]mln_gfx.Type{}
}

// A still with the host's layer on each backend whose device the
// machine has, then the session's data cleared, deinitializes the host
// once and loses nothing.
@(test)
lent_commands__ending__clearing_the_data_deinitializes :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	for backend in BACKENDS {
		runtime_ := lends_runtime_()
		defer test_runtime_destroy(&runtime_)
		host_ := support.arc_create(Ending_Host{})
		defer support.arc_release(host_)
		host_.lending_host = {
			owner  = &host_.arc,
			vtable = &ending_host_vtable,
		}
		map_, has_device := session(&runtime_, backend, support.arc_clone(&host_.lending_host), nil)
		if !has_device {
			continue
		}
		defer mln_runtime.map_destroy(&map_)
		image := still(&map_)
		mln_style.bitmap_image_destroy(&image)
		wait(command(&map_, mln_runtime.map_clear_data))
		testing.expectf(t, calls_count(&host_.deinitializations) == 1, "%v", backend)
		testing.expectf(t, calls_count(&host_.losses) == 0, "%v", backend)
	}
}
