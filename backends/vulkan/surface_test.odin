#+test
package mln_backends_vulkan

import "core:testing"
import "mln:support/testkit"
import vk "vendor:vulkan"

@(test)
tests__surface_test__present_mode_follows_the_frame_rate_cap :: proc(t: ^testing.T) {
	testkit.begin(t)
	Mode :: vk.PresentModeKHR
	all := []Mode{.FIFO, .FIFO_RELAXED, .MAILBOX, .IMMEDIATE}
	// Capped: mailbox, else the mode every surface has; never tearing.
	testing.expect_value(t, present_mode(true, all), Mode.MAILBOX)
	testing.expect_value(t, present_mode(true, {.FIFO, .IMMEDIATE}), Mode.FIFO)
	testing.expect_value(t, present_mode(true, {}), Mode.FIFO)
	// Uncapped: immediate, else mailbox, else the mode every surface has.
	testing.expect_value(t, present_mode(false, all), Mode.IMMEDIATE)
	testing.expect_value(t, present_mode(false, {.FIFO, .MAILBOX}), Mode.MAILBOX)
	testing.expect_value(t, present_mode(false, {.FIFO, .FIFO_RELAXED}), Mode.FIFO)
	testing.expect_value(t, present_mode(false, {}), Mode.FIFO)
}
