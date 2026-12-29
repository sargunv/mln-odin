#+build darwin
#+test
#+private file
package mln_ffi_runtime_tests_integration

// The host that draws the quad with the Metal commands that a frame lends it.

import "core:fmt"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import mln_mtl "mln:backends/metal"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"
import MTL "vendor:darwin/Metal"

when mln_runtime.HAS_METAL {
	// The quad's corners in clip space: the middle half of the frame.
	QUAD_MSL :: `
#include <metal_stdlib>
using namespace metal;

vertex float4 vs(uint index [[vertex_id]]) {
    const float2 corners[6] = { float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5),
                                float2(-0.5, 0.5), float2(0.5, -0.5), float2(0.5, 0.5) };
    return float4(corners[index], 0.0, 1.0);
}

fragment float4 fs() { return float4(0.0, 1.0, 0.0, 1.0); }
`

	// The host's objects, made on the session's device.
	Objects :: struct {
		pipeline: ^MTL.RenderPipelineState, // Strong (+1).
		depth:    ^MTL.DepthStencilState, // Strong (+1).
	}

	objects_destroy :: proc(self: ^Objects) {
		if self.pipeline != nil {
			self.pipeline->release()
		}
		if self.depth != nil {
			self.depth->release()
		}
		self^ = {}
	}

	Metal_Host :: struct {
		using arc:       support.Arc,
		lending_host:    Lending_Host,
		calls:           ^Calls, // Strong.
		objects_mutex:   sync.Mutex,
		objects:         Maybe(Objects), // guarded by objects_mutex. Owned.
		// The blits `prerender` encoded on the frame's command buffer.
		prerender_blits: int, // atomic
	}

	@(rodata)
	metal_host_vtable := Lending_Host_VTable {
		prerender    = metal_host_prerender,
		render       = metal_host_render,
		deinitialize = metal_host_deinitialize,
	}

	metal_host_destroy :: proc(self: ^Metal_Host) {
		support.arc_release(self.calls)
		if objects, ok := &self.objects.?; ok {
			objects_destroy(objects)
		}
	}

	make_ :: proc(pass: ^mln_mtl.Custom_Layer_Pass) -> Objects {
		device := pass.encoder->device()
		source := NS.to_ns_string(QUAD_MSL)
		defer source->release()
		library, library_err := device->newLibraryWithSource(source, nil)
		fmt.assertf(library != nil, "MSL: %v", library_err)
		defer library->release()
		function :: proc(library: ^MTL.Library, name: string) -> ^MTL.Function {
			name_ := NS.to_ns_string(name)
			defer name_->release()
			return library->newFunctionWithName(name_)
		}
		vertex, fragment := function(library, "vs"), function(library, "fs")
		defer vertex->release()
		defer fragment->release()
		descriptor := MTL.RenderPipelineDescriptor.alloc()->init()
		defer descriptor->release()
		descriptor->setVertexFunction(vertex)
		descriptor->setFragmentFunction(fragment)
		descriptor->colorAttachments()->objectAtIndexedSubscript(0)->setPixelFormat(pass.formats.color)
		descriptor->setRasterSampleCount(NS.UInteger(pass.sample_count))
		if depth, ok := pass.formats.depth.?; ok {
			descriptor->setDepthAttachmentPixelFormat(depth)
		}
		if stencil, ok := pass.formats.stencil.?; ok {
			descriptor->setStencilAttachmentPixelFormat(stencil)
		}
		pipeline, pipeline_err := device->newRenderPipelineStateWithDescriptor(descriptor)
		fmt.assertf(pipeline != nil, "a pipeline: %v", pipeline_err)
		depth_descriptor := MTL.DepthStencilDescriptor.alloc()->init()
		defer depth_descriptor->release()
		depth_descriptor->setDepthCompareFunction(.Always)
		depth_descriptor->setDepthWriteEnabled(false)
		depth := device->newDepthStencilStateWithDescriptor(depth_descriptor)
		fmt.assertf(depth != nil, "a depth-stencil state")
		return {pipeline, depth}
	}

	metal_host_prerender :: proc(lending_host: ^Lending_Host, parameters: ^Prerender_Parameters) {
		support.autorelease_scope()
		self := container_of(lending_host, Metal_Host, "lending_host")
		encoder, ok := &parameters.encoder.(mln_mtl.Custom_Layer_Encoder)
		fmt.assertf(ok, "a Metal encoder")
		command_buffer := encoder.command_buffer
		fmt.assertf(command_buffer->status() == .NotEnqueued, "an open command buffer")
		blit := command_buffer->blitCommandEncoder()
		fmt.assertf(blit != nil, "a blit encoder on the frame's command buffer")
		label := NS.to_ns_string("custom layer prerender")
		defer label->release()
		blit->setLabel(label)
		blit->endEncoding()
		calls_add(&self.prerender_blits)
		calls_prerender(self.calls, parameters)
	}

	metal_host_render :: proc(lending_host: ^Lending_Host, parameters: ^Render_Parameters) {
		support.autorelease_scope()
		self := container_of(lending_host, Metal_Host, "lending_host")
		calls_render(self.calls, parameters)
		blits, prerenders := calls_count(&self.prerender_blits), calls_count(&self.calls.prerenders)
		fmt.assertf(blits == prerenders, "%d blits, %d prerenders", blits, prerenders)
		pass, ok := &parameters.pass.(mln_mtl.Custom_Layer_Pass)
		fmt.assertf(ok, "a Metal pass")
		sync.guard(&self.objects_mutex)
		if self.objects == nil {
			self.objects = make_(pass)
		}
		objects := &self.objects.?
		pass.encoder->setRenderPipelineState(objects.pipeline)
		pass.encoder->setDepthStencilState(objects.depth)
		pass.encoder->setCullMode(.None)
		// The pipeline's vertex function reads 6 vertices.
		pass.encoder->drawPrimitives(.Triangle, 0, 6)
	}

	metal_host_deinitialize :: proc(lending_host: ^Lending_Host) {
		self := container_of(lending_host, Metal_Host, "lending_host")
		taken: Maybe(Objects)
		if sync.guard(&self.objects_mutex) {
			taken = self.objects
			self.objects = nil
		}
		if objects, ok := &taken.?; ok {
			objects_destroy(objects)
		}
		calls_add(&self.calls.deinitializations)
	}

	@(test)
	lent_commands__metal__a_quad_draws_at_its_place_among_the_layers :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_metal(t, has_metal_device()) do return
		check(t, .Metal, proc() -> (host: ^Lending_Host, calls: ^Calls) {
			allocator := support.process_allocator()
			calls = support.arc_create(Calls{}, allocator)
			made := support.arc_create(Metal_Host{calls = support.arc_clone(calls)}, metal_host_destroy, allocator)
			made.lending_host = {
				owner  = &made.arc,
				vtable = &metal_host_vtable,
			}
			return &made.lending_host, calls
		})
	}
}
