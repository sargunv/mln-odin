#+build darwin:ios
#+test
#+private file
package mln_backends_metal

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import raw_window_handle "mln:third_party/raw_window_handle"
import CA "vendor:darwin/QuartzCore"
import UI "vendor:darwin/UIKit"

// A window whose view is `view`.
View_Window :: struct {
	window: mln_gfx.Window,
	view:   rawptr, // Borrowed.
}

// A `UIView` takes a sublayer of its bounds and scale, which shows the frames that
// the target presents and which leaves the view with the target.
@(test)
port__surface_target__a_frame_is_presented_to_a_ui_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	support.autorelease_scope()
	device, err := device_make(nil)
	if !testkit.require_metal(t, err == nil) do return
	defer device_destroy(&device)
	testkit.with_app_view(t, &device, proc(t: ^testing.T, view: rawptr, device: ^Device) {
		support.autorelease_scope()
		backend := renderer_backend_make(device)
		defer renderer_backend_destroy(&backend)
		gpu := &backend.gpu.gpu
		vtable := mln_gfx.Window_VTable {
			window_handle = proc(self: ^raw_window_handle.Has_Window_Handle) -> (raw_window_handle.Window_Handle, raw_window_handle.Handle_Error) {
				view := (^View_Window)(self).view
				return {raw = raw_window_handle.Ui_Kit_Window_Handle{ui_view = view}}, .None
			},
		}
		window := View_Window{{vtable = &vtable}, view}
		layer, err := layer_of_window(&window.window)
		if !testing.expect_value(t, err, nil) do return
		metal_layer := layer.layer
		ui_view := (^UI.View)(view)
		testing.expect(t, layer.made)
		testing.expect(t, metal_layer->superlayer() == ui_view->layer())
		testing.expect(t, metal_layer->frame() == ui_view->bounds())
		testing.expect_value(t, metal_layer->contentsScale(), ui_view->layer()->contentsScale())

		scale := ui_view->window()->screen()->scale()
		size := mln_gfx.Size{u32(32 * scale), u32(16 * scale)}
		target := surface_target_make(&backend, layer, size, true)
		defer surface_target_destroy(&target)
		surface_target_request_readback(&target, &backend.gpu)
		image, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		if !testing.expect(t, begun) do return
		testing.expect_value(t, image.size, size)
		pass := mln_gfx.Pass_Desc {
			label = "clear",
			color = mln_gfx.Color_Attachment{texture = image.color, load = mln_gfx.Rgba{1.0, 0.0, 0.2, 1.0}},
		}
		testing.expect(t, mln_gfx.gpu_begin_pass(gpu, &pass) == nil)
		testing.expect(t, mln_gfx.gpu_end_pass(gpu) == nil)
		handoff, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
		_, presented := handoff.(mln_gfx.Handoff_Presented)
		testing.expect(t, end_err == nil && presented)
		pixels, has_pixels := surface_target_take_readback(&target)
		defer mln_gfx.frame_pixels_destroy(&pixels)
		if testing.expect(t, has_pixels) {
			testing.expect_value(t, [4]u8{pixels.data[0], pixels.data[1], pixels.data[2], pixels.data[3]}, [4]u8{255, 0, 51, 255})
		}

		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	})
}
