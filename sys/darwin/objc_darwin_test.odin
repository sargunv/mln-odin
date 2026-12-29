#+build darwin
#+test
#+private file
package mln_sys_darwin

import "base:intrinsics"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import "mln:support/testkit"
import AV "vendor:darwin/AVFoundation"
import CM "vendor:darwin/CoreMedia"
import MTL "vendor:darwin/Metal"

responds_to_base_object :: proc(object: rawptr) -> bool {
	return (^NS.Object)(object)->respondsToSelector(intrinsics.objc_find_selector("baseObject"))
}

VALIDATED_TEST :: "mln_sys_darwin.port__objc__base_object_unwraps_a_validated_command_buffer"

// Metal wraps command buffers for API validation when `MTL_DEBUG_LAYER` is
// set before the process first loads Metal, which other tests of this binary
// may already have done; so the test reruns itself in a child copy of the
// test binary with the variable set from the start, and does its work there.
@(test)
port__objc__base_object_unwraps_a_validated_command_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		run, ok := testkit.child_run(t, {VALIDATED_TEST}, {"MTL_DEBUG_LAYER=1"})
		if !ok {
			return
		}
		testing.expectf(
			t,
			run.exited && run.exit_code == 0 && strings.contains(run.output, "The test was successful"),
			"the child run failed (exit %d):\n%s",
			run.exit_code,
			run.output,
		)
		return
	}
	NS.scoped_autoreleasepool()
	device := MTL.CreateSystemDefaultDevice()
	if !testkit.require_metal(t, device != nil) do return
	defer device->release()
	queue := device->newCommandQueue()
	defer queue->release()
	wrapper := queue->commandBuffer()
	if !testing.expect(t, responds_to_base_object(wrapper), "API validation wraps the command buffer") {
		return
	}
	inner := wrapper
	for responds_to_base_object(inner) {
		inner = command_buffer_base_object(inner)
	}
	testing.expect(t, inner != nil && inner != wrapper)
	testing.expect_value(t, inner->status(), MTL.CommandBufferStatus.NotEnqueued)
}

// With no item, the output has no frame: the send returns a nil buffer
// rather than an empty struct.
@(test)
port__objc__a_video_output_without_an_item_copies_no_pixel_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	NS.scoped_autoreleasepool()
	keys := [1]rawptr{kCVPixelBufferPixelFormatTypeKey}
	format := i64(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
	values := [1]rawptr{CF.NumberCreate(nil, .SInt64Type, &format)}
	attributes := CF.DictionaryCreate(
		nil,
		&keys[0],
		&values[0],
		1,
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	CF.Release(values[0])
	defer CF.Release(CF.TypeRef(attributes))
	output := AV.PlayerItemVideoOutput.alloc()->initWithPixelBufferAttributes((^NS.Dictionary)(attributes))
	if !testing.expect(t, output != nil) {
		return
	}
	defer output->release()
	display := CM.Time {
		value = -1,
	}
	buffer := player_item_video_output_copy_pixel_buffer_for_item_time(
		output,
		CM.Time{value = 0, timescale = 1, flags = {.Valid}},
		&display,
	)
	testing.expect(t, buffer == nil)
	if buffer != nil {
		CF.Release(CF.TypeRef(buffer))
	}
	buffer = player_item_video_output_copy_pixel_buffer_for_item_time(output, CM.Time{}, nil)
	testing.expect(t, buffer == nil)
}
