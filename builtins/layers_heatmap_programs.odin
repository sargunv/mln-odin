package mln_builtins

// The heatmaps' programs.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// Not written after start.
@(private = "file")
heatmap_buffers := [?]mln_gfx.Program_Buffer {
	mln_gfx.program_buffer_storage(&heatmap_drawable_ubo_block, "drawableVector", .Vertex),
	mln_gfx.program_buffer_uniform(&heatmap_evaluated_props_ubo_block, "props", 0, .Both),
}

// The buffers of the programs that read the rows from a buffer. Not written after
// start.
@(private = "file")
heatmap_row_buffers := [?]mln_gfx.Program_Buffer{heatmap_buffers[0], heatmap_buffers[1], row_buffer}

// The table of Owen's T, which the polygons' variants read.
@(private = "file")
INTEGRAL :: mln_gfx.Program_Texture {
	name     = "integral",
	stages   = .Fragment,
	variants = POLYGON_DEFINE,
}

// Not written after start.
@(private = "file")
heatmap_attributes := [?]mln_gfx.Attribute{mln_engine.POS, ROW_FEATURE, mln_engine.GROUND_HEIGHT}

// Not written after start.
@(private = "file")
heatmap_properties := [?]mln_gfx.Property{"weight", "radius"}

// Not written after start.
programs_heatmap := mln_gfx.Program {
	name       = "HeatmapShader",
	buffers    = heatmap_buffers[:],
	projection = .Per_Draw,
	attributes = heatmap_attributes[:],
	textures   = []mln_gfx.Program_Texture{ROW_TEXTURE},
	properties = heatmap_properties[:],
	sources    = mln_gfx.sources_make(
		vertex_prelude = rows_fixed_texture,
		wgsl = &wgsl_heatmap,
		msl = &msl_heatmap,
		hlsl = &hlsl_heatmap,
		glsl = &glsl_heatmap,
		glsl_es = &glsl_heatmap_es,
		spirv = #load("spirv/HeatmapShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// `programs_heatmap` of devices that read the rows from a buffer. Not written
// after start.
programs_heatmap_buffer := rows_buffer_program(
	programs_heatmap,
	"HeatmapBufferShader",
	heatmap_row_buffers[:],
	nil,
	rows_fixed_buffer,
	#load("spirv/HeatmapBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Draws each heatmap kernel as an instanced 3 by 3 grid whose per-vertex
// `extrude` coordinates curve over the globe, reading each point's position
// and feature index per instance from the bucket's quad buffers. Not written
// after start.
programs_heatmap_grid := mln_gfx.Program {
	name                = "HeatmapGridShader",
	buffers             = heatmap_buffers[:],
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{EXTRUDE},
	instance_attributes = heatmap_attributes[:],
	textures            = []mln_gfx.Program_Texture{ROW_TEXTURE},
	properties          = heatmap_properties[:],
	sources             = mln_gfx.sources_make(
		vertex_prelude = rows_fixed_texture,
		wgsl = &wgsl_heatmap_grid,
		msl = &msl_heatmap_grid,
		hlsl = &hlsl_heatmap_grid,
		glsl = &glsl_heatmap_grid,
		glsl_es = &glsl_heatmap_grid_es,
		spirv = #load("spirv/HeatmapGridShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// `programs_heatmap_grid` of devices that read the rows from a buffer. Not written
// after start.
programs_heatmap_grid_buffer := rows_buffer_program(
	programs_heatmap_grid,
	"HeatmapGridBufferShader",
	heatmap_row_buffers[:],
	nil,
	rows_fixed_buffer,
	#load("spirv/HeatmapGridBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

@(private = "file")
SHAPES_DEFINE :: "HEATMAP_SHAPES"

// The variant of `programs_heatmap_texture` for a target that lines or polygons
// draw into. `port__layers__heatmap__programs__const_asserts` checks that the
// program has it.
@(private)
SHAPES :: mln_gfx.Define(SHAPES_DEFINE)

// The kernels add heat in screen space. Fog the ramp color at the ground
// depth under each pixel, including pixels where the density is zero.
//
// For coarse textures, add the cubic Lagrange correction along each axis
// before mapping density to color. The inner two weights of the four-point
// interpolant have the same ratio as linear interpolation, so both axes
// share the central bilinear sample. Omitting the product of the two
// corrections saves the four corner samples.
//
// Points contribute only nonnegative red values. At zero the outer
// weights can only lower the result, which the ramp clamps to zero.
// Shapes can have signed contributions in the other channels. Not written after
// start.
programs_heatmap_texture := mln_gfx.Program {
	name         = "HeatmapTextureShader",
	buffers      = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&heatmap_texture_props_ubo_block, "ubo", 0, .Both),
	},
	paint_params = mln_gfx.Stages.Fragment,
	projection   = .None,
	attributes   = []mln_gfx.Attribute{mln_engine.POS},
	textures     = []mln_gfx.Program_Texture {
		IMAGE,
		{name = "color_ramp", stages = .Fragment},
		// `mln_engine.GROUND_DEPTH`, for the fragment stage alone.
		{
			name = mln_engine.GROUND_DEPTH.name,
			read = mln_engine.GROUND_DEPTH.read,
			stages = .Fragment,
			variants = mln_engine.GROUND_DEPTH.variants,
		},
	},
	defines      = []string{SHAPES_DEFINE},
	sources      = mln_gfx.sources_make(
		wgsl = &wgsl_heatmap_texture,
		msl = &msl_heatmap_texture,
		hlsl = &hlsl_heatmap_texture,
		glsl = &glsl_heatmap_texture,
		glsl_es = &glsl_heatmap_texture_es,
		spirv = #load("spirv/HeatmapTextureShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SHAPES_DEFINE},
	),
}

@(private = "file")
POLYGON_DEFINE :: "HEATMAP_POLYGON"

// The variant of `programs_heatmap_shape` that draws polygons' fills and
// boundaries, reading Owen's T from the integral table. Without it, the
// shader draws line segments in closed form without the integral table.
//
// `port__layers__heatmap__programs__const_asserts` checks that the program has
// it.
@(private)
POLYGON :: mln_gfx.Define(POLYGON_DEFINE)

// Not written after start.
programs_heatmap_shape := mln_gfx.Program {
	name                = "HeatmapShapeShader",
	buffers             = heatmap_buffers[:],
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{{name = "corner", format = .Short2}},
	instance_attributes = []mln_gfx.Attribute {
		{name = "start_pos", format = .Short2},
		{name = "end_pos", format = .Short2},
		{name = "third_pos", format = .Short2},
		{name = "neighbor_pos", format = .Short2, variants = mln_gfx.Variants_Standing{}},
		ROW_FEATURE,
		{name = "ground_height", format = .Float4, variants = mln_gfx.Variants_Standing{}},
	},
	textures            = []mln_gfx.Program_Texture{ROW_TEXTURE, INTEGRAL},
	properties          = heatmap_properties[:],
	defines             = []string{POLYGON_DEFINE},
	sources             = mln_gfx.sources_make(
		vertex_prelude = rows_fixed_texture,
		wgsl = &wgsl_heatmap_shape,
		msl = &msl_heatmap_shape,
		hlsl = &hlsl_heatmap_shape,
		glsl = &glsl_heatmap_shape,
		glsl_es = &glsl_heatmap_shape_es,
		spirv = #load("spirv/HeatmapShapeShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// `programs_heatmap_shape` of devices that read the rows from a buffer. Not written
// after start.
programs_heatmap_shape_buffer := rows_buffer_program(
	programs_heatmap_shape,
	"HeatmapShapeBufferShader",
	heatmap_row_buffers[:],
	[]mln_gfx.Program_Texture{mln_gfx.PROGRAM_TEXTURE_UNUSED, INTEGRAL},
	rows_fixed_buffer,
	#load("spirv/HeatmapShapeBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)
