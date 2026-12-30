package mln_backends_d3d12

// The mips of a mipmapped texture, drawn a level at a time from the level before: D3D12
// has no command that makes them.

import "base:runtime"
import mln_gfx "mln:gfx"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// A triangle over the target, and each texel of it sampled at its center in the level
// before, between the four texels it covers there, which the linear sampler averages.
@(private = "file")
SHADER :: `
Texture2D<float4> level : register(t0);
SamplerState linear_sampler : register(s0);

struct Varyings {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
};

Varyings vs_main(uint index : SV_VertexID) {
    Varyings varyings;
    varyings.uv = float2((index << 1) & 2, index & 2);
    varyings.position = float4(varyings.uv.x * 2.0 - 1.0, 1.0 - varyings.uv.y * 2.0, 0.0, 1.0);
    return varyings;
}

float4 ps_main(Varyings varyings) : SV_Target {
    return level.SampleLevel(linear_sampler, varyings.uv, 0.0);
}
`

// What draws mips, made for the first texture whose mips are made: a root signature of
// the view of the level before, in a table, and a linear sampler, and a pipeline state
// for each format.
@(private)
Mipmapper :: struct {
	root_signature: ^d3d12.IRootSignature, // Owned: one reference.
	vertex:         []u8, // Owned.
	pixel:          []u8, // Owned.
	pipelines:      map[dxgi.FORMAT]^d3d12.IPipelineState, // Owned: one reference each.
	allocator:      runtime.Allocator,
}

// Returns memory from `allocator`; free it with `mipmapper_destroy`.
@(private)
mipmapper_make :: proc(
	device: ^d3d12.IDevice,
	compiler: ^Shader_Compiler,
	allocator := context.allocator,
) -> (
	self: Mipmapper,
	err: mln_gfx.Gpu_Error,
) {
	defer if err != nil {
		mipmapper_destroy(&self)
	}
	self.allocator = allocator
	self.pipelines = make(map[dxgi.FORMAT]^d3d12.IPipelineState, allocator)
	self.vertex = shader_compiler_compile_hlsl(compiler, .Vertex, SHADER, "vs_main", allocator) or_return
	self.pixel = shader_compiler_compile_hlsl(compiler, .Fragment, SHADER, "ps_main", allocator) or_return
	range := d3d12.DESCRIPTOR_RANGE {
		RangeType      = .SRV,
		NumDescriptors = 1,
	}
	parameter := d3d12.ROOT_PARAMETER {
		ParameterType    = .DESCRIPTOR_TABLE,
		ShaderVisibility = .PIXEL,
	}
	parameter.DescriptorTable = {1, &range}
	sampler := d3d12.STATIC_SAMPLER_DESC {
		Filter           = .MIN_MAG_MIP_LINEAR,
		AddressU         = .CLAMP,
		AddressV         = .CLAMP,
		AddressW         = .CLAMP,
		MaxAnisotropy    = 1,
		ComparisonFunc   = .NEVER,
		BorderColor      = .TRANSPARENT_BLACK,
		ShaderVisibility = .PIXEL,
	}
	desc := d3d12.ROOT_SIGNATURE_DESC {
		NumParameters     = 1,
		pParameters       = &parameter,
		NumStaticSamplers = 1,
		pStaticSamplers   = &sampler,
	}
	self.root_signature = root_signature_serialize(device, &desc) or_return
	return self, nil
}

@(private)
mipmapper_destroy :: proc(self: ^Mipmapper) {
	com_release(&self.root_signature)
	for _, &pipeline in self.pipelines {
		com_release(&pipeline)
	}
	delete(self.pipelines)
	delete(self.vertex, self.allocator)
	delete(self.pixel, self.allocator)
	self^ = {}
}

// The pipeline state that draws a level of `format`, made on first use. Borrowed: valid
// while `self` lives.
@(private)
mipmapper_pipeline :: proc(
	self: ^Mipmapper,
	device: ^d3d12.IDevice,
	format: dxgi.FORMAT,
) -> (
	pipeline: ^d3d12.IPipelineState,
	err: mln_gfx.Gpu_Error,
) {
	if made, ok := self.pipelines[format]; ok {
		return made, nil
	}
	unblended := mln_gfx.COLOR_MODE_UNBLENDED
	depth := mln_gfx.DEPTH_MODE_DISABLED
	stencil := mln_gfx.STENCIL_MODE_DISABLED
	state := mln_gfx.Fixed_State {
		primitive  = .Triangles,
		cull       = mln_gfx.CULL_FACE_MODE_DISABLED,
		blend      = unblended.blend_function,
		color_mask = unblended.mask,
		depth      = mln_gfx.depth_state_from_depth_mode(&depth),
		stencil    = mln_gfx.stencil_state_from_stencil_mode(&stencil),
	}
	desc := d3d12.GRAPHICS_PIPELINE_STATE_DESC {
		pRootSignature = self.root_signature,
		VS = {raw_data(self.vertex), len(self.vertex)},
		PS = {raw_data(self.pixel), len(self.pixel)},
		BlendState = blend_desc(&state),
		SampleMask = max(u32),
		RasterizerState = rasterizer_desc(&state, false),
		DepthStencilState = depth_stencil_desc(&state, false),
		PrimitiveTopologyType = .TRIANGLE,
		NumRenderTargets = 1,
		RTVFormats = {0 = format},
		SampleDesc = {Count = 1},
	}
	code := device->CreateGraphicsPipelineState(&desc, d3d12.IPipelineState_UUID, (^rawptr)(&pipeline))
	call_error("mipmaps: CreateGraphicsPipelineState", code) or_return
	self.pipelines[format] = pipeline
	return pipeline, nil
}
