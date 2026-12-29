#+test
#+private file
package mln_ffi_runtime_tests_integration

// The host that draws the quad with the D3D12 commands that a frame lends it.

@(require) import "core:fmt" // feature: d3d12
@(require) import "core:sync" // feature: d3d12
@(require) import "core:testing" // feature: d3d12
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_runtime "mln:ffi/runtime" // feature: d3d12
@(require) import mln_gfx "mln:gfx" // feature: d3d12
@(require) import "mln:support" // feature: d3d12
@(require) import "mln:support/testkit" // feature: d3d12
@(require) import "vendor:directx/d3d12" // feature: d3d12

when mln_runtime.HAS_D3D12 {
	// The quad's corners in clip space: the middle half of the frame.
	QUAD_HLSL :: `
float4 vs(uint index : SV_VertexID) : SV_Position {
    const float2 corners[6] = {
        float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5),
        float2(-0.5, 0.5), float2(0.5, -0.5), float2(0.5, 0.5),
    };
    return float4(corners[index], 0.0, 1.0);
}

float4 ps() : SV_Target {
    return float4(0.0, 1.0, 0.0, 1.0);
}
`

	// The host's objects, made on the session's device.
	Objects :: struct {
		root_signature: ^d3d12.IRootSignature, // Owned: one reference.
		pipeline:       ^d3d12.IPipelineState, // Owned: one reference.
	}

	objects_destroy :: proc(self: ^Objects) {
		com_release(&self.pipeline)
		com_release(&self.root_signature)
	}

	D3d12_Host :: struct {
		using arc:     support.Arc,
		lending_host:  Lending_Host,
		calls:         ^Calls, // Strong.
		objects_mutex: sync.Mutex,
		objects:       Maybe(Objects), // guarded by objects_mutex. Owned.
	}

	@(rodata)
	d3d12_host_vtable := Lending_Host_VTable {
		prerender    = d3d12_host_prerender,
		render       = d3d12_host_render,
		deinitialize = d3d12_host_deinitialize,
	}

	d3d12_host_destroy :: proc(self: ^D3d12_Host) {
		support.arc_release(self.calls)
		if objects, ok := &self.objects.?; ok {
			objects_destroy(objects)
		}
	}

	make_ :: proc(pass: ^mln_d3d12.Custom_Layer_Pass) -> (objects: Objects) {
		compiler, compiler_err := mln_d3d12.shader_compiler_make()
		fmt.assertf(compiler_err == nil, "DXC: %v", compiler_err)
		defer mln_d3d12.shader_compiler_destroy(&compiler)
		compile :: proc(compiler: ^mln_d3d12.Shader_Compiler, stage: mln_gfx.Stage, entry: string) -> []u8 {
			dxil, err := mln_d3d12.shader_compiler_compile_hlsl(compiler, stage, QUAD_HLSL, entry)
			fmt.assertf(err == nil, "%s: %v", entry, err)
			return dxil
		}
		vertex := compile(&compiler, .Vertex, "vs")
		defer delete(vertex)
		fragment := compile(&compiler, .Fragment, "ps")
		defer delete(fragment)
		blob: ^d3d12.IBlob
		empty: d3d12.ROOT_SIGNATURE_DESC
		expect_call(d3d12.SerializeRootSignature(&empty, ._1_0, &blob, nil))
		defer com_release(&blob)
		expect_call(
			pass.device->CreateRootSignature(
				0,
				blob->GetBufferPointer(),
				blob->GetBufferSize(),
				d3d12.IRootSignature_UUID,
				(^rawptr)(&objects.root_signature),
			),
		)
		desc := d3d12.GRAPHICS_PIPELINE_STATE_DESC {
			pRootSignature = objects.root_signature,
			VS = {pShaderBytecode = raw_data(vertex), BytecodeLength = uint(len(vertex))},
			PS = {pShaderBytecode = raw_data(fragment), BytecodeLength = uint(len(fragment))},
			SampleMask = max(u32),
			RasterizerState = {FillMode = .SOLID, CullMode = .NONE, DepthClipEnable = true},
			PrimitiveTopologyType = .TRIANGLE,
			NumRenderTargets = 1,
			DSVFormat = pass.depth_stencil_format,
			SampleDesc = {Count = 1},
		}
		desc.BlendState.RenderTarget[0].RenderTargetWriteMask = 0xf
		desc.RTVFormats[0] = pass.color_format
		expect_call(
			pass.device->CreateGraphicsPipelineState(&desc, d3d12.IPipelineState_UUID, (^rawptr)(&objects.pipeline)),
		)
		return objects
	}

	d3d12_host_prerender :: proc(lending_host: ^Lending_Host, parameters: ^Prerender_Parameters) {
		self := container_of(lending_host, D3d12_Host, "lending_host")
		encoder, ok := &parameters.encoder.(mln_d3d12.Custom_Layer_Encoder)
		fmt.assertf(ok && encoder.command_list != nil, "a D3D12 command list")
		calls_prerender(self.calls, parameters)
	}

	d3d12_host_render :: proc(lending_host: ^Lending_Host, parameters: ^Render_Parameters) {
		self := container_of(lending_host, D3d12_Host, "lending_host")
		calls_render(self.calls, parameters)
		width, height := parameters.frame.width, parameters.frame.height
		pass, ok := &parameters.pass.(mln_d3d12.Custom_Layer_Pass)
		fmt.assertf(ok, "a D3D12 pass")
		sync.guard(&self.objects_mutex)
		if self.objects == nil {
			self.objects = make_(pass)
		}
		objects := &self.objects.?
		list := pass.command_list
		list->SetPipelineState(objects.pipeline)
		list->SetGraphicsRootSignature(objects.root_signature)
		list->IASetPrimitiveTopology(.TRIANGLELIST)
		viewport := d3d12.VIEWPORT {
			Width    = f32(width),
			Height   = f32(height),
			MaxDepth = 1,
		}
		list->RSSetViewports(1, &viewport)
		scissor := d3d12.RECT {
			right  = i32(width),
			bottom = i32(height),
		}
		list->RSSetScissorRects(1, &scissor)
		list->DrawInstanced(6, 1, 0, 0)
	}

	d3d12_host_deinitialize :: proc(lending_host: ^Lending_Host) {
		self := container_of(lending_host, D3d12_Host, "lending_host")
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
	lent_commands__d3d12__a_quad_draws_at_its_place_among_the_layers :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		check(t, .D3_D12, proc() -> (host: ^Lending_Host, calls: ^Calls) {
			allocator := support.process_allocator()
			calls = support.arc_create(Calls{}, allocator)
			made := support.arc_create(D3d12_Host{calls = support.arc_clone(calls)}, d3d12_host_destroy, allocator)
			made.lending_host = {
				owner  = &made.arc,
				vtable = &d3d12_host_vtable,
			}
			return &made.lending_host, calls
		})
	}
}
