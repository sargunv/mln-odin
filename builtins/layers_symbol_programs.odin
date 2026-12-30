package mln_builtins

// The symbols' programs.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// Not written after start.
@(private = "file")
symbol_buffers := [?]mln_gfx.Program_Buffer {
	mln_gfx.program_buffer_storage(&symbol_drawable_ubo_block, "drawableVector", .Both),
	mln_gfx.program_buffer_uniform(&symbol_evaluated_props_ubo_block, "props", 1, .Both),
}

@(private = "file")
SYMBOL_POS_OFFSET :: mln_gfx.Attribute {
	name     = "pos_offset",
	format   = .Short4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_DATA :: mln_gfx.Attribute {
	name     = "data",
	format   = .U_Short4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_PIXEL_OFFSET :: mln_gfx.Attribute {
	name     = "pixeloffset",
	format   = .Short4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_PROJECTED_POS :: mln_gfx.Attribute {
	name     = "projected_pos",
	format   = .Float4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_FADE_OPACITY :: mln_gfx.Attribute {
	name     = "fade_opacity",
	format   = .Float,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_OPACITY :: mln_gfx.Attribute {
	name     = "opacity",
	format   = .Float,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_FILL_COLOR :: mln_gfx.Attribute {
	name     = "fill_color",
	format   = .Float4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_HALO_COLOR :: mln_gfx.Attribute {
	name     = "halo_color",
	format   = .Float4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_HALO_WIDTH :: mln_gfx.Attribute {
	name     = "halo_width",
	format   = .Float,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
SYMBOL_HALO_BLUR :: mln_gfx.Attribute {
	name     = "halo_blur",
	format   = .Float,
	variants = mln_gfx.Variants_All{},
}

// The quad's origin in its atlas (`Symbol_Layout_Vertex.a4`).
@(private = "file")
SYMBOL_TEX_ORIGIN :: mln_gfx.Attribute {
	name     = "tex_origin",
	format   = .U_Short2,
	variants = mln_gfx.Variants_All{},
}

// The symbol's `symbol-height-offset` (`Symbol_Layout_Vertex.a5`).
@(private = "file")
SYMBOL_HEIGHT_OFFSET :: mln_gfx.Attribute {
	name     = "height_offset",
	format   = .Float,
	variants = mln_gfx.Variants_All{},
}

// Not written after start.
@(private = "file")
symbol_sdf_properties := [?]mln_gfx.Property{"opacity", "fill_color", "halo_color", "halo_width", "halo_blur"}

// The glyphs' or icons' atlas.
@(private = "file")
SYMBOL_TEXTURE :: mln_gfx.Program_Texture {
	name     = "texture",
	read     = .Filtered,
	stages   = .Fragment,
	variants = mln_gfx.Variants_All{},
}

// Not written after start.
programs_symbol_icon := mln_gfx.Program {
	name             = "SymbolIconShader",
	// Only the icons' fragment stage reads the uniform block.
	buffers          = []mln_gfx.Program_Buffer {
		symbol_buffers[0],
		mln_gfx.program_buffer_uniform(&symbol_evaluated_props_ubo_block, "props", 1, .Fragment),
	},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		SYMBOL_POS_OFFSET,
		SYMBOL_DATA,
		SYMBOL_PIXEL_OFFSET,
		SYMBOL_PROJECTED_POS,
		SYMBOL_FADE_OPACITY,
		SYMBOL_OPACITY,
		SYMBOL_TEX_ORIGIN,
		SYMBOL_HEIGHT_OFFSET,
	},
	textures         = []mln_gfx.Program_Texture {
		SYMBOL_TEXTURE,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		mln_engine.GROUND_DEPTH,
	},
	properties       = []mln_gfx.Property{"opacity"},
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_symbol_icon,
		msl = &msl_symbol_icon,
		hlsl = &hlsl_symbol_icon,
		glsl = &glsl_symbol_icon,
		glsl_es = &glsl_symbol_icon_es,
		spirv = #load("spirv/SymbolIconShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_symbol_sdf := mln_gfx.Program {
	name             = "SymbolSDFShader",
	buffers          = symbol_buffers[:],
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		SYMBOL_POS_OFFSET,
		SYMBOL_DATA,
		SYMBOL_PIXEL_OFFSET,
		SYMBOL_PROJECTED_POS,
		SYMBOL_FADE_OPACITY,
		SYMBOL_FILL_COLOR,
		SYMBOL_HALO_COLOR,
		SYMBOL_OPACITY,
		SYMBOL_HALO_WIDTH,
		SYMBOL_HALO_BLUR,
		SYMBOL_TEX_ORIGIN,
		SYMBOL_HEIGHT_OFFSET,
	},
	textures         = []mln_gfx.Program_Texture {
		SYMBOL_TEXTURE,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		mln_engine.GROUND_DEPTH,
	},
	properties       = symbol_sdf_properties[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_symbol_sdf,
		msl = &msl_symbol_sdf,
		hlsl = &hlsl_symbol_sdf,
		glsl = &glsl_symbol_sdf,
		glsl_es = &glsl_symbol_sdf_es,
		spirv = #load("spirv/SymbolSDFShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_symbol_text_and_icon := mln_gfx.Program {
	name             = "SymbolTextAndIconShader",
	buffers          = symbol_buffers[:],
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		SYMBOL_POS_OFFSET,
		SYMBOL_DATA,
		SYMBOL_PIXEL_OFFSET,
		SYMBOL_PROJECTED_POS,
		SYMBOL_FADE_OPACITY,
		SYMBOL_FILL_COLOR,
		SYMBOL_HALO_COLOR,
		SYMBOL_OPACITY,
		SYMBOL_HALO_WIDTH,
		SYMBOL_HALO_BLUR,
		SYMBOL_TEX_ORIGIN,
		SYMBOL_HEIGHT_OFFSET,
	},
	textures         = []mln_gfx.Program_Texture {
		SYMBOL_TEXTURE,
		{name = "texture_icon", stages = .Fragment},
		mln_engine.GROUND_DEPTH,
	},
	properties       = symbol_sdf_properties[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_symbol_text_and_icon,
		msl = &msl_symbol_text_and_icon,
		hlsl = &hlsl_symbol_text_and_icon,
		glsl = &glsl_symbol_text_and_icon,
		glsl_es = &glsl_symbol_text_and_icon_es,
		spirv = #load("spirv/SymbolTextAndIconShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}
