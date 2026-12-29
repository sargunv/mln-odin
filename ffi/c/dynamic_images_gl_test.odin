#+test
#+private file
package mln_ffi_c

@(require) import "core:testing" // feature: gl
@(require) import "mln:support/testkit" // feature: gl

when BACKEND_GL && FEATURE_LAYER_RASTER {
	@(test)
	dynamic_images__tests__open_gl_gpu_texture_create_and_publish :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, device_ok := create_device(.OPEN_GL)
		if !testkit.require_device(t, device_ok) do return
		tex := create_gpu_texture(device, 4, 4)
		info, info_err := texture_info(tex, .OPEN_GL)
		if !testing.expect_value(t, info_err, mln_status.OK) do return
		// `kind == OPEN_GL`.
		testing.expect(t, info.data.open_gl.texture != 0)
		publish_render_and_release_texture(t, device, tex, 'g')
	}
}
