package mln_backends_metal

// What a custom layer's host gets of a Metal frame.

import MTL "vendor:darwin/Metal"

// The pixel formats of a pass's attachments.
Attachment_Formats :: struct {
	color:   MTL.PixelFormat,
	depth:   Maybe(MTL.PixelFormat),
	stencil: Maybe(MTL.PixelFormat),
}

// The frame's command buffer, with no encoder open, for a custom layer's
// prerender. End each encoder made on it before the call returns, and don't
// commit it.
Custom_Layer_Encoder :: struct {
	command_buffer: ^MTL.CommandBuffer, // Strong (+1).
}

custom_layer_encoder_destroy :: proc(self: ^Custom_Layer_Encoder) {
	self.command_buffer->release()
	self^ = {}
}

// The map's render pass at a custom layer's place in the style.
//
// Set your own pipeline state, depth-stencil state, buffers, textures and
// samplers on `encoder`, and any other state your draws need: the map sets
// what its next draws need again. Don't end `encoder`, and don't commit
// `command_buffer`.
Custom_Layer_Pass :: struct {
	encoder:        ^MTL.RenderCommandEncoder, // Strong (+1).
	command_buffer: ^MTL.CommandBuffer, // Strong (+1).
	formats:        Attachment_Formats,
	sample_count:   int,
}

custom_layer_pass_destroy :: proc(self: ^Custom_Layer_Pass) {
	self.encoder->release()
	self.command_buffer->release()
	self^ = {}
}
