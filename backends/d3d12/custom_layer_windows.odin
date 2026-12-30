package mln_backends_d3d12

// What a custom layer's host gets of a D3D12 frame. Every interface is borrowed: valid for
// the call that lends it.

import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// The frame's command list outside the map's passes, for a custom layer's prerender.
//
// Record work such as copies and passes of your own, with the barriers that it needs, and
// leave the resources you use in the states you found them in. Don't close or execute
// `command_list`. The map sets its own descriptor heaps and root signature again after the
// call.
Custom_Layer_Encoder :: struct {
	// The device that the session renders on, to make objects with.
	device:       ^d3d12.IDevice,
	command_list: ^d3d12.IGraphicsCommandList,
}

// The map's render pass at a custom layer's place in the style, begun on `command_list`
// with `BeginRenderPass`.
//
// Set your own pipeline state, root signature, descriptor heaps, vertex and index buffers,
// topology, viewport, scissor rectangle and stencil reference, with pipelines of
// `color_format`, `depth_stencil_format` and `sample_count`, and draw. Record nothing that a
// render pass can't hold, such as barriers, copies or other render targets, and don't end the
// pass. The map sets what its next draws need again.
Custom_Layer_Pass :: struct {
	device:               ^d3d12.IDevice,
	command_list:         ^d3d12.IGraphicsCommandList,
	// The views of the pass's color and depth-stencil attachments.
	render_target:        d3d12.CPU_DESCRIPTOR_HANDLE,
	color_format:         dxgi.FORMAT,
	// nil and `UNKNOWN` when the pass has no depth-stencil attachment.
	depth_stencil:        Maybe(d3d12.CPU_DESCRIPTOR_HANDLE),
	depth_stencil_format: dxgi.FORMAT,
	// The samples per pixel of the pass's attachments, 1 where it isn't multisampled.
	sample_count:         u32,
}
