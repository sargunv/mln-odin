package mln_engine

import mln_gfx "mln:gfx"

// The terrain's programs, and what the programs that stand on it read of
// the ground.

// Over terrain, the height of the ground under a feature's anchor, in
// meters with the exaggeration, which the terrain variants of the programs
// that stand on it read.
GROUND_HEIGHT :: mln_gfx.Attribute {
	name     = "ground_height",
	format   = .Float,
	variants = mln_gfx.Variants_Standing{},
}

// Eye distance to the nearest ground at each pixel, or zero off the map.
// Each RGBA8 texel stores an `f32` with its least significant byte first.
// Occlusion reads it in the vertex stage. Screen-space fog binds it in
// the fragment stage.
GROUND_DEPTH :: mln_gfx.Program_Texture {
	name     = "ground_depth",
	read     = .Texels,
	stages   = .Vertex,
	variants = mln_gfx.Variants_Standing{},
}

// The DEM: RGBA8 texels behind a two-texel border, which the vertex stage
// reads texel by texel, without a sampler. It is at slot 2, which the
// sources name, so that a program that reads the ground keeps slots 0 and 1
// for its own textures.
GROUND_DEM :: mln_gfx.Program_Texture {
	name     = "ground_dem",
	read     = .Texels,
	stages   = .Vertex,
	variants = mln_gfx.Variants_All{},
}

// The stack's own drape in a draw of the surface, at slot 1.
DRAPE :: mln_gfx.Program_Texture {
	name     = "drape",
	stages   = .Fragment,
	variants = mln_gfx.Variants_All{},
}

// The drape of the plain stack under a stack with custom shading, which the
// draw composites with it, at slot 3.
DRAPE_BELOW :: mln_gfx.Program_Texture {
	name     = "drape_below",
	stages   = .Fragment,
	variants = mln_gfx.Variants_All{},
}

// The one of the plain stack over it, at slot 4.
DRAPE_ABOVE :: mln_gfx.Program_Texture {
	name     = "drape_above",
	stages   = .Fragment,
	variants = mln_gfx.Variants_All{},
}

// The textures of a custom surface shader that composites the drapes of its
// neighbors (`surface_shading_set_neighbors`). Not written after start.
terrain_composite_textures := [?]mln_gfx.Program_Texture{SHADOW_MAP, DRAPE, GROUND_DEM, DRAPE_BELOW, DRAPE_ABOVE}

// Per-tile terrain drawable storage block (DEM, drape, and shadow coordinates).
// Not written after start.
terrain_drawable := mln_gfx.program_buffer_storage(&terrain_drawable_ubo_block, "drawableVector", .Vertex)

// How the terrain's surface stands (vertex stage). Not written after start.
terrain_surface := mln_gfx.program_buffer_uniform(&terrain_surface_ubo_block, "terrain", 0, .Vertex)

// How the terrain's surface stands, and how it is lit and receives shadows (vertex and
// fragment stages). Not written after start.
terrain_surface_both := mln_gfx.program_buffer_uniform(&terrain_surface_ubo_block, "terrain", 0, .Both)

// Define enabling DEM surface-normal lighting on terrain surface shaders.
LIGHTING_DEFINE :: "LIGHTING"

// Raise the grid to the tile's DEM and apply lighting, shadows, and fog to its shaded drape.
// Not written after start.
programs_terrain := mln_gfx.Program {
	name                = "TerrainShader",
	buffers             = []mln_gfx.Program_Buffer {
		terrain_drawable,
		// `terrain_surface_both`.
		mln_gfx.program_buffer_uniform(&terrain_surface_ubo_block, "terrain", 0, .Both),
	},
	paint_params        = mln_gfx.Stages.Fragment,
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute {
		// A grid vertex: x and y in tile units, whether it is a skirt's lower
		// edge, and 0.
		{name = "pos", format = .Short4},
	},
	instance_attributes = {},
	textures            = []mln_gfx.Program_Texture{SHADOW_MAP, DRAPE, GROUND_DEM},
	defines             = []string{SHADOWS_DEFINE, LIGHTING_DEFINE},
	sources             = mln_gfx.sources_make(
		wgsl = terrain_wgsl_surface("", "", "", TERRAIN_WGSL_SHADE),
		msl = terrain_msl_surface("", "", "", TERRAIN_MSL_SHADE),
		hlsl = terrain_hlsl_surface("", "", "", TERRAIN_HLSL_SHADE),
		glsl = terrain_glsl_surface("", "", "", "", TERRAIN_GLSL_SHADE),
		glsl_es = &glsl_terrain_es,
		spirv = #load("spirv/TerrainShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{LIGHTING_DEFINE},
	),
}

// The ground's depth: the terrain's surface, as `programs_terrain` raises it,
// writing each pixel's eye distance, which the layers that stand on
// terrain read to hide behind the ground in front of them.
// Not written after start.
programs_terrain_depth := mln_gfx.Program {
	name                = "TerrainDepthShader",
	buffers             = []mln_gfx.Program_Buffer{terrain_drawable, terrain_surface},
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{{name = "pos", format = .Short4}},
	instance_attributes = {},
	textures            = []mln_gfx.Program_Texture {
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		GROUND_DEM,
	},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_terrain_depth,
		msl = &msl_terrain_depth,
		hlsl = &hlsl_terrain_depth,
		glsl = &glsl_terrain_depth,
		glsl_es = &glsl_terrain_depth_es,
		spirv = #load("spirv/TerrainDepthShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}
