package mln_plugins_image_process

import "base:intrinsics"
import mln_plugin "mln:plugin_sdk"

// Shader define selecting the Gaussian blur / sharpen / high-pass kernel.
@(private)
KERNEL_BLUR_DEFINE :: "KERNEL_BLUR"
// Shader define selecting the 2D convolution kernel.
@(private)
KERNEL_CONVOLVE_DEFINE :: "KERNEL_CONVOLVE"
// Shader define selecting the morphological dilate / erode kernel.
@(private)
KERNEL_MORPH_DEFINE :: "KERNEL_MORPH"
// Shader define enabling the pointwise operations loop and `other` target binding.
@(private)
HAS_OPS_DEFINE :: "HAS_OPS"
// Shader define enabling ground-plane homography unprojection and noise ops (`10..=12`).
@(private)
HAS_NOISE_DEFINE :: "HAS_NOISE"

// A pass's block: how it samples its input through a kernel, and the pointwise
// operations it then applies, in order. The zero value copies the input.
@(private)
Image_Process_UBO :: struct {
	// xy: 1 / `output_size` (a texel of what the pass draws, in uv);
	// z: how many pointwise operations follow (0..=8);
	// w: how many ramp stops are loaded (0..=8).
	pass_info:   [4]f32,
	// xy: half the viewport size in logical pixels;
	// z: minimum half-width of a threshold's antialiased edge, in coverage;
	// w: unused.
	view_info:   [4]f32,
	// x: filter kernel kind (0 copy, 1 blur, 2 convolve, 3 morph, 4 offset);
	// y: blur linear taps each side (0..=31), convolve side (3/5/7), or morph
	//    reach in steps (1..=64);
	// z: blur combine (0 blur, 1 sharpen, 2 high-pass), or morph erode (1);
	// w: sharpen amount.
	kernel_info: [4]f32,
	// xy: blur step, convolve logical-pixel step, or morph step, in uv;
	// zw: offset sample delta in top-down uv (-dx / `logical_w`, -dy / `logical_h`).
	step:        [4]f32,
	// Kernel payload (64 floats = 16 vec4s):
	// - blur: [0] center weight, [1+2i] tap offset, [2+2i] tap weight;
	// - convolve: row-major kernel weights (9, 25, or 49 floats).
	weights:     [16][4]f32,
	// Pointwise operations, 3 vec4s each (up to 8 ops).
	ops:         [24][4]f32,
	// Homography rows mapping NDC (`ndc_x`, `ndc_y`, 1) to camera-relative
	// logical pixels (dx, dy, w) on the z = 0 ground plane.
	unproject:   [3][4]f32,
	// Ramp stop coverages (up to 8 stops packed across 2 vec4s).
	ramp_at:     [2][4]f32,
	// Ramp stop premultiplied RGBA colors (up to 8 stops).
	ramp_colors: [8][4]f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Image_Process_UBO))
#assert(size_of(Image_Process_UBO) == 912)
#assert(offset_of(Image_Process_UBO, pass_info) == 0)
#assert(offset_of(Image_Process_UBO, view_info) == 16)
#assert(offset_of(Image_Process_UBO, kernel_info) == 32)
#assert(offset_of(Image_Process_UBO, step) == 48)
#assert(offset_of(Image_Process_UBO, weights) == 64)
#assert(offset_of(Image_Process_UBO, ops) == 320)
#assert(offset_of(Image_Process_UBO, unproject) == 704)
#assert(offset_of(Image_Process_UBO, ramp_at) == 752)
#assert(offset_of(Image_Process_UBO, ramp_colors) == 784)

// Creates the shader program that draws a pass over the whole of what it draws
// into, from its input `image`, an optional shared target `other` (for
// `combine`), and an optional pre-blur input `original` (for `sharpen` and
// `high-pass`). It sets the program's shaders for the backends of the build.
// Free the result with `mln_plugin.program_destroy`.
@(private)
create_program :: proc(host: ^mln_plugin.Host) -> (program: ^mln_plugin.Program, err: mln_plugin.Error) {
	members := [?]mln_plugin.Block_Member {
		{"pass_info", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Image_Process_UBO, pass_info))},
		{"view_info", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Image_Process_UBO, view_info))},
		{"kernel_info", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Image_Process_UBO, kernel_info))},
		{"step", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Image_Process_UBO, step))},
		{"weights", u32(16), u32(offset_of(Image_Process_UBO, weights))},
		{"ops", u32(24), u32(offset_of(Image_Process_UBO, ops))},
		{"unproject", u32(3), u32(offset_of(Image_Process_UBO, unproject))},
		{"ramp_at", u32(2), u32(offset_of(Image_Process_UBO, ramp_at))},
		{"ramp_colors", u32(8), u32(offset_of(Image_Process_UBO, ramp_colors))},
	}
	buffers := [?]mln_plugin.Buffer_Desc {
		{
			name = "process",
			kind = .Uniform,
			slot = 0,
			stages = .Fragment,
			variants = mln_plugin.Variants_All{},
			block = mln_plugin.Block_Desc {
				name = "ImageProcessUBO",
				byte_size = size_of(Image_Process_UBO),
				members = members[:],
			},
		},
	}
	attributes := [?]mln_plugin.Attribute_Desc{{name = "pos", format = .Short2}}
	textures := [?]mln_plugin.Texture_Desc {
		{name = "image", read = .Filtered, stages = .Fragment, variants = mln_plugin.Variants_All{}},
		{name = "other", read = .Filtered, stages = .Fragment, variants = HAS_OPS_DEFINE},
		{name = "original", read = .Filtered, stages = .Fragment, variants = KERNEL_BLUR_DEFINE},
	}
	desc := mln_plugin.Program_Desc {
		name       = "ImageProcessShader",
		buffers    = buffers[:],
		projection = .None,
		attributes = attributes[:],
		textures   = textures[:],
	}
	when mln_plugin.FEATURE_WGSL {
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex   = WGSL_VERTEX,
			fragment = WGSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_HLSL {
		desc.hlsl = mln_plugin.Hlsl_Source {
			shared   = HLSL_SHARED,
			vertex   = HLSL_VERTEX,
			fragment = HLSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_SPIRV {
		desc.spirv = #load("shader.br")
	}
	when mln_plugin.FEATURE_GLSL_ES {
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex         = GLSL_VERTEX,
			fragment       = GLSL_FRAGMENT,
			highp_samplers = {"image", "other", "original"},
		}
	}
	when mln_plugin.FEATURE_MSL {
		desc.msl = IMAGE_PROCESS
	}
	return mln_plugin.host_create_program(host, &desc)
}
