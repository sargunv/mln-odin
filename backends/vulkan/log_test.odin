#+test
package mln_backends_vulkan

import "core:testing"
import "mln:support"
import "mln:support/testkit"

@(test)
tests__log_test__a_device_logs_its_gpu :: proc(t: ^testing.T) {
	testkit.begin(t)
	setup()
	capture := support.capture_make(.Info)
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	device: Device
	ok: bool
	{
		context.logger = support.subscriber_logger(&subscriber)
		device, ok = test_device(t)
	}
	if !ok do return
	defer finish_device(t, &device)
	if !testing.expect_value(t, len(capture.events), 1) do return
	event := capture.events[0]
	testing.expect_value(t, event.level, support.Level.Info)
	testing.expect_value(t, event.target, "mln_vulkan::render")
	testing.expect_value(t, event.message, "graphics device uses a Vulkan physical device")
	if testing.expect_value(t, len(event.fields), 1) {
		testing.expect_value(t, event.fields[0].name, "device")
		name, is_string := event.fields[0].value.(string)
		testing.expect(t, is_string)
		testing.expect_value(t, name, fixed_string(&device.shared.properties.deviceName))
	}
}
