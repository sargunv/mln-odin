package mln_backends_webgpu

// What a custom layer's host gets of a WebGPU frame.

import mln_gfx "mln:gfx"
import web "mln:sys/web"

// The frame's command encoder outside the map's render pass, for a custom
// layer's prerender. End each pass begun on `encoder` before the call returns,
// and don't finish it: the map does, and submits it.
//
// Its objects are Borrowed: valid until the call returns.
Custom_Layer_Encoder :: struct {
	device:  web.Object, // `GPUDevice`
	queue:   web.Object, // `GPUQueue`
	encoder: web.Object, // `GPUCommandEncoder`
}

// The map's render pass at a custom layer's place in the style.
//
// Set the layer's own pipeline, bind groups, buffers and dynamic state: the map
// sets its state again on the next draw. Leave `pass` open for the map.
//
// Its objects are Borrowed: valid until the call returns.
Custom_Layer_Pass :: struct {
	device:               web.Object, // `GPUDevice`
	queue:                web.Object, // `GPUQueue`
	pass:                 web.Object, // `GPURenderPassEncoder`
	color_format:         mln_gfx.Texture_Format,
	// nil when the pass has no depth and stencil attachment.
	depth_stencil_format: Maybe(mln_gfx.Texture_Format),
	sample_count:         int,
}
