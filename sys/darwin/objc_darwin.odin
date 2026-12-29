package mln_sys_darwin

// Messages that `core:sys/darwin/*` and `vendor:darwin/*` don't bind. A
// selector can't become a `->` method of another package's type, so these are
// plain procedures over `intrinsics.objc_send`.

import "base:intrinsics"
import AV "vendor:darwin/AVFoundation"
import CM "vendor:darwin/CoreMedia"
import MTL "vendor:darwin/Metal"

// `-[AVPlayerItemVideoOutput copyPixelBufferForItemTime:itemTimeForDisplay:]`:
// the frame for `item_time`, or nil. Copy rule: the caller releases it with
// `CF.Release`. `out_item_time_for_display` may be nil. (The bundled binding
// returns AVFoundation's empty placeholder `CVPixelBufferRef` struct, which
// drops the pointer.)
player_item_video_output_copy_pixel_buffer_for_item_time :: proc "c" (
	output: ^AV.PlayerItemVideoOutput,
	item_time: CM.Time,
	out_item_time_for_display: ^CM.Time,
) -> CVPixelBufferRef {
	return intrinsics.objc_send(
		CVPixelBufferRef,
		output,
		"copyPixelBufferForItemTime:itemTimeForDisplay:",
		item_time,
		out_item_time_for_display,
	)
}

// `-[MTLToolsObject baseObject]`: the command buffer that a Metal API
// validation or debug-layer wrapper wraps (a private selector; check
// `respondsToSelector:` first). Get rule: the wrapper owns it.
command_buffer_base_object :: proc "c" (command_buffer: ^MTL.CommandBuffer) -> ^MTL.CommandBuffer {
	return intrinsics.objc_send(^MTL.CommandBuffer, command_buffer, "baseObject")
}
