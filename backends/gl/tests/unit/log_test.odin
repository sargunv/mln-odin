#+test
#+private file
package mln_backends_gl_tests_unit

import "core:strings"
import "core:testing"

import mln_gl "mln:backends/gl"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// A library device logs the platform it is on, and the process's first context logs the GPU. It
// runs in a process of its own, since a context of any other test would have logged the GPU
// first.
@(test)
log_test__each_device_logs_its_platform_and_the_first_context_its_gpu :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run, started := testkit.child_run(t, {#procedure})
		testing.expectf(t, !started || run.exited && run.exit_code == 0, "%s", run.output)
		return
	}
	capture := support.capture_make(.Info)
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	devices: [2]mln_gl.Device
	defer for &device in devices {
		mln_gl.device_destroy(&device)
	}
	for &device, i in devices {
		ok: bool
		{
			context.logger = support.subscriber_logger(&subscriber)
			device, ok = gl_device(t, single_context = i == 1)
		}
		if !ok do return
	}
	renderer: string
	for &device in devices {
		context.logger = support.subscriber_logger(&subscriber)
		// A lend alone logs nothing; the first flush logs the GPU.
		backend, err := mln_gl.renderer_backend_make(&device, context.temp_allocator)
		if !expect_made(t, err) do return
		defer mln_gl.renderer_backend_destroy(&backend)
		{
			mln_gfx.renderer_backend_gpu(&backend.renderer_backend)
		}
		gpu := mln_gfx.renderer_backend_gpu(&backend.renderer_backend)
		testing.expect(t, mln_gfx.gpu_flush(gpu, .Until_Done) == nil)
		renderer = strings.clone(mln_gl.renderer_backend_renderer_name(&backend), context.temp_allocator)
	}
	if !testing.expect_value(t, len(capture.events), 3) do return
	for event in capture.events[:2] {
		testing.expect_value(t, event.level, support.Level.Info)
		testing.expect_value(t, event.target, "mln_gl::render")
		testing.expect_value(t, event.message, "graphics device uses an EGL platform")
		if !testing.expect_value(t, len(event.fields), 1) do return
		testing.expect_value(t, event.fields[0].name, "platform")
		platform, _ := event.fields[0].value.(string)
		testing.expect(t, platform == "surfaceless" || platform == "default", platform)
	}
	event := capture.events[2]
	testing.expect_value(t, event.level, support.Level.Info)
	testing.expect_value(t, event.target, "mln_gl::general")
	testing.expect_value(t, event.message, "GPU identified")
	if !testing.expect_value(t, len(event.fields), 1) do return
	testing.expect_value(t, event.fields[0].name, "renderer")
	name, _ := event.fields[0].value.(string)
	testing.expect_value(t, name, renderer)
}
