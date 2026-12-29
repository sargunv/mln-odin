#+build darwin
#+test
#+private file
// Package mln_backends_metal_tests_log_test tests that a library device logs
// the GPU it is on. It is a package of its own because it needs `mln_builtins`,
// whose tests depend on this backend.
package mln_backends_metal_tests_log_test

@(require) import "core:fmt" // feature: gpu-conformance
@(require) import "core:testing" // feature: gpu-conformance

@(require) import mln_mtl "mln:backends/metal" // feature: gpu-conformance
import mln_builtins "mln:builtins"
@(require) import "mln:support" // feature: gpu-conformance
@(require) import "mln:support/testkit" // feature: gpu-conformance

when mln_builtins.FEATURE_GPU_CONFORMANCE {
	@(test)
	a_device_logs_its_gpu :: proc(t: ^testing.T) {
		testkit.begin(t)
		capture: mln_builtins.Capture
		mln_builtins.capture_init(&capture, "mln_mtl")
		defer mln_builtins.capture_destroy(&capture)
		context.logger = support.subscriber_logger(&capture.subscriber)
		device, made := mln_mtl.device_make(nil)
		defer mln_mtl.device_destroy(&device)
		if !testkit.require_metal(t, made == nil || made.message != "No Metal device") do return
		if !testing.expect(t, made == nil, "Metal device") do return

		message := fmt.tprintf(
			"graphics device uses a Metal device device=%s",
			mln_mtl.device_name(&device, context.temp_allocator),
		)
		records := capture.caught
		if !testing.expect_value(t, len(records), 1) do return
		testing.expect_value(t, records[0].level, .Info)
		testing.expect_value(t, records[0].target, "mln_mtl::render")
		testing.expect_value(t, records[0].message, message)
	}
}
