package mln_backends_d3d12

// The root signature of every pipeline, for the registers that `compose` puts the
// shaders' resources in: `ubo_index` as a root constant, each buffer as a root CBV or
// SRV (a vertex buffer that a shader reads as a storage buffer too), the textures and
// the sampler heap as separate tables, the sampler indices as a root SRV, and the base
// vertex and first instance as root constants. Both stages can sample textures. Binding
// a draw sets GPU addresses and constants only.

import "core:fmt"
import "core:strings"
import mln_gfx "mln:gfx"
import "vendor:directx/d3d12"

// The parameter of the root constants.
@(private)
ROOT_CONSTANTS :: u32(0)

// The parameters of the buffers, set by set, after the root constants.
@(private = "file")
BUFFERS :: u32(
	mln_gfx.GLOBAL_UNIFORM_COUNT +
	mln_gfx.LAYER_STORAGE_COUNT +
	mln_gfx.LAYER_UNIFORM_COUNT +
	mln_gfx.DRAWABLE_UNIFORM_COUNT +
	mln_gfx.DRAWABLE_VERTEX_COUNT,
)

// The sets of buffers, in the order of their parameters.
@(private = "file")
BUFFER_SETS :: [3]mln_gfx.Descriptor_Set_Type{.Global, .Layer, .Drawable_Uniform}

// The parameter of the image set's texture table.
@(private)
TEXTURE_TABLE :: ROOT_CONSTANTS + 1 + BUFFERS
// The parameter of the buffer of a draw's sampler indices.
@(private)
SAMPLER_INDICES :: TEXTURE_TABLE + 1
// The parameter of the sampler heap's table.
@(private)
SAMPLER_TABLE :: SAMPLER_INDICES + 1
// Base vertex and first instance for shaders that use zero-based system ids.
@(private)
SPECIAL_CONSTANTS :: SAMPLER_TABLE + 1

// How a buffer binds.
@(private)
View :: enum {
	// A uniform buffer: a root CBV.
	Constant,
	// A storage buffer, or a vertex buffer that a shader reads as one: a root SRV.
	Shader,
}

// The parameter of the buffer at `binding` of `set`, and how it binds. Not `ok` for a
// binding that isn't a buffer's.
@(private)
@(require_results)
buffer_parameter :: proc(set: mln_gfx.Descriptor_Set_Type, binding: u32) -> (parameter: u32, view: View, ok: bool) {
	first := ROOT_CONSTANTS + 1
	for kind in BUFFER_SETS {
		shape := mln_gfx.BUFFER_SET_SHAPES[kind]
		if kind == set {
			if int(binding) >= mln_gfx.buffer_set_shape_len(shape) {
				return 0, {}, false
			}
			storage := mln_gfx.buffer_set_shape_is_storage(shape, int(binding))
			return first + binding, .Shader if storage else .Constant, true
		}
		first += u32(mln_gfx.buffer_set_shape_len(shape))
	}
	return 0, {}, false
}

// Serializes and makes the root signature. Release it with `com_release`.
@(private)
root_signature_create :: proc(device: ^d3d12.IDevice) -> (signature: ^d3d12.IRootSignature, err: mln_gfx.Gpu_Error) {
	parameters: [SPECIAL_CONSTANTS + 1]d3d12.ROOT_PARAMETER
	constants := &parameters[ROOT_CONSTANTS]
	constants.ParameterType = ._32BIT_CONSTANTS
	constants.Constants = {
		RegisterSpace  = ROOT_CONSTANT_SPACE,
		Num32BitValues = 1,
	}
	next := ROOT_CONSTANTS + 1
	for set in BUFFER_SETS {
		shape := mln_gfx.BUFFER_SET_SHAPES[set]
		for binding in 0 ..< mln_gfx.buffer_set_shape_len(shape) {
			parameter := &parameters[next]
			parameter.ParameterType = .SRV if mln_gfx.buffer_set_shape_is_storage(shape, binding) else .CBV
			parameter.Descriptor = {
				ShaderRegister = u32(binding),
				RegisterSpace  = u32(set),
			}
			next += 1
		}
	}
	image_space := u32(mln_gfx.Descriptor_Set_Type.Drawable_Image)
	textures := d3d12.DESCRIPTOR_RANGE {
		RangeType      = .SRV,
		NumDescriptors = TABLE_SIZE,
		RegisterSpace  = image_space,
	}
	parameters[TEXTURE_TABLE].DescriptorTable = {1, &textures}
	sampler_indices := &parameters[SAMPLER_INDICES]
	sampler_indices.ParameterType = .SRV
	sampler_indices.Descriptor = {
		ShaderRegister = SAMPLER_INDEX_REGISTER,
		RegisterSpace  = image_space,
	}
	samplers := [2]d3d12.DESCRIPTOR_RANGE {
		{RangeType = .SAMPLER, NumDescriptors = SAMPLER_HEAP_SIZE, RegisterSpace = SAMPLER_HEAP_SPACE},
		{RangeType = .SAMPLER, NumDescriptors = SAMPLER_HEAP_SIZE, RegisterSpace = COMPARISON_SAMPLER_HEAP_SPACE},
	}
	parameters[SAMPLER_TABLE].DescriptorTable = {len(samplers), &samplers[0]}
	special := &parameters[SPECIAL_CONSTANTS]
	special.ParameterType = ._32BIT_CONSTANTS
	special.ShaderVisibility = .VERTEX
	special.Constants = {
		ShaderRegister = SPECIAL_CONSTANTS_REGISTER,
		RegisterSpace  = ROOT_CONSTANT_SPACE,
		Num32BitValues = SPECIAL_CONSTANTS_VALUES,
	}
	desc := d3d12.ROOT_SIGNATURE_DESC {
		NumParameters = len(parameters),
		pParameters   = &parameters[0],
		Flags         = {.ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT},
	}
	return root_signature_serialize(device, &desc)
}

// Serializes and makes the root signature of `desc`, whose parameters and samplers it
// points at. Release it with `com_release`.
@(private)
root_signature_serialize :: proc(
	device: ^d3d12.IDevice,
	desc: ^d3d12.ROOT_SIGNATURE_DESC,
) -> (
	signature: ^d3d12.IRootSignature,
	err: mln_gfx.Gpu_Error,
) {
	blob, errors: ^d3d12.IBlob
	defer com_release(&blob)
	defer com_release(&errors)
	if code := d3d12.SerializeRootSignature(desc, ._1_0, &blob, &errors); code < 0 {
		message: string
		if errors != nil {
			message = string(([^]u8)(errors->GetBufferPointer())[:errors->GetBufferSize()])
			message = strings.trim_right(message, "\x00\r\n")
		}
		text := fmt.tprintf("serializing the root signature: %s %s", hresult_text(code), message)
		return nil, mln_gfx.Gpu_Error_Invalid(text)
	}
	code := device->CreateRootSignature(
		0,
		blob->GetBufferPointer(),
		blob->GetBufferSize(),
		d3d12.IRootSignature_UUID,
		(^rawptr)(&signature),
	)
	call_error("CreateRootSignature", code) or_return
	return signature, nil
}
