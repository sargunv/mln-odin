package mln_examples_common

// The `forecast` sprite type of the Forecast showcase: the animated icon of each
// WMO weather condition, and a tile of ocean waves whose edges meet.
//
// A sprite is drawn by one program on every backend when a map needs it, and
// moves with the map's clock.

import "base:runtime"
import "core:encoding/endian"
import "core:mem"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

@(private)
FORECAST_SPRITE_TYPE :: "forecast"

// The side of a sprite in logical pixels.
@(private = "file")
LOGICAL_SIDE :: u32(64)

// The clock's nanoseconds wrap once an hour, so an `f32` of seconds keeps its phase
// to less than a millisecond while all sprites stay in step with the map's clock.
@(private = "file")
CLOCK_PERIOD_NS :: i64(3_600_000_000_000)

// What a sprite shows. The bits are the shaders'.
@(private = "file")
Forecast_Sprite_Part :: enum u32 {
	Sun,
	Moon,
	Back,
	Back_Cloud,
	Cloud,
	Dark,
	Rain,
	Drizzle,
	Snow,
	Hail,
	Bolt,
	Fog,
	Ocean,
}

@(private = "file")
Forecast_Sprite_Parts :: bit_set[Forecast_Sprite_Part;u32]

@(private = "file", require_results)
forecast_sprite_parts :: proc(name: string) -> (parts: Forecast_Sprite_Parts, ok: bool) {
	switch name {
	case "clear-day":
		return {.Sun}, true
	case "clear-night":
		return {.Moon}, true
	case "mostly-clear-day":
		return {.Sun, .Back, .Cloud}, true
	case "mostly-clear-night":
		return {.Moon, .Back, .Cloud}, true
	case "partly-cloudy-day":
		return {.Sun, .Back, .Back_Cloud, .Cloud}, true
	case "partly-cloudy-night":
		return {.Moon, .Back, .Back_Cloud, .Cloud}, true
	case "overcast":
		return {.Back_Cloud, .Cloud}, true
	case "fog":
		return {.Cloud, .Fog}, true
	case "drizzle":
		return {.Cloud, .Drizzle}, true
	case "rain":
		return {.Cloud, .Rain}, true
	case "sleet":
		return {.Cloud, .Rain, .Snow}, true
	case "snow":
		return {.Cloud, .Snow}, true
	case "partly-cloudy-day-rain":
		return {.Sun, .Back, .Cloud, .Rain}, true
	case "partly-cloudy-night-rain":
		return {.Moon, .Back, .Cloud, .Rain}, true
	case "partly-cloudy-day-snow":
		return {.Sun, .Back, .Cloud, .Snow}, true
	case "partly-cloudy-night-snow":
		return {.Moon, .Back, .Cloud, .Snow}, true
	case "thunderstorms-rain":
		return {.Dark, .Rain, .Bolt}, true
	case "thunderstorms-hail":
		return {.Dark, .Hail, .Bolt}, true
	case "water-pattern":
		return {.Ocean}, true
	}
	return {}, false
}

@(private = "file")
Forecast_Sprite_Ubo :: struct {
	time:  f32,
	flags: Forecast_Sprite_Parts,
	pad0:  f32,
	pad1:  f32,
}
#assert(size_of(Forecast_Sprite_Ubo) == 16)

@(private = "file", rodata)
sprite_members := [?]mln_plugin.Block_Member {
	{"time", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Forecast_Sprite_Ubo, time))},
	{"flags", mln_plugin.Block_Member_Type_Uint{}, u32(offset_of(Forecast_Sprite_Ubo, flags))},
	{"pad0", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Forecast_Sprite_Ubo, pad0))},
	{"pad1", mln_plugin.Block_Member_Type_Float{}, u32(offset_of(Forecast_Sprite_Ubo, pad1))},
}

// Not written after start, nor `rodata`: it points at the members' table.
@(private = "file")
sprite_buffers := [?]mln_plugin.Buffer_Desc {
	{
		name = "props",
		kind = .Draw_Uniform,
		slot = 0,
		stages = .Fragment,
		variants = mln_plugin.Variants_All{},
		block = mln_plugin.Block_Desc {
			name = "ForecastSpriteUBO",
			byte_size = size_of(Forecast_Sprite_Ubo),
			members = sprite_members[:],
		},
	},
}

@(private = "file", rodata)
sprite_attributes := [?]mln_plugin.Attribute_Desc{{name = "corner", format = .Short2}}

// The program that draws the sprites, with its shaders for the backends of the
// build. Everything it refers to is static.
@(require_results)
forecast_sprite_program_desc :: proc() -> mln_plugin.Program_Desc {
	desc := mln_plugin.Program_Desc {
		name       = "ForecastSpriteShader",
		buffers    = sprite_buffers[:],
		projection = .None,
		attributes = sprite_attributes[:],
	}
	when mln_plugin.FEATURE_WGSL {
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex   = #load("../../upstream/examples/common/src/app/demos/forecast/sprite.vert.wgsl", string),
			fragment = #load("../../upstream/examples/common/src/app/demos/forecast/sprite.frag.wgsl", string),
		}
	}
	when mln_plugin.FEATURE_MSL {
		desc.msl = mln_plugin.Msl_Source {
			vertex_main_function   = "vertexMain",
			fragment_main_function = "fragmentMain",
			source                 = #load(
				"../../upstream/examples/common/src/app/demos/forecast/sprite.metal",
				string,
			),
			fast_math              = true,
		}
	}
	when mln_plugin.FEATURE_HLSL {
		desc.hlsl = mln_plugin.Hlsl_Source {
			shared   = #load("../../upstream/examples/common/src/app/demos/forecast/sprite.shared.hlsl", string),
			vertex   = #load("../../upstream/examples/common/src/app/demos/forecast/sprite.vert.hlsl", string),
			fragment = #load("../../upstream/examples/common/src/app/demos/forecast/sprite.frag.hlsl", string),
		}
	}
	when mln_plugin.FEATURE_SPIRV {
		desc.spirv = #load("forecast_sprite.br")
	}
	when mln_plugin.FEATURE_GLSL_ES {
		desc.glsl_es = mln_plugin.Glsl_Es_Source {
			vertex   = #load("../../upstream/examples/common/src/app/demos/forecast/sprite.vert.glsl", string),
			fragment = #load("../../upstream/examples/common/src/app/demos/forecast/sprite.frag.glsl", string),
		}
	}
	return desc
}

// The plugin, which has no state.
@(private)
Forecast_Sprites :: struct {}

// Not written after start, nor `rodata`: it points at the instance's table.
@(private)
forecast_sprites_type := mln_plugin.Sprite_Plugin_Type(Forecast_Sprites, Weather_Sprite) {
	name            = FORECAST_SPRITE_TYPE,
	instance_type   = &weather_sprite_type,
	prepare         = forecast_sprites_prepare,
	create_instance = forecast_sprites_create_instance,
}

@(private = "file")
forecast_sprites_prepare :: proc(
	_: ^Forecast_Sprites,
	request: ^mln_plugin.Sprite_Request,
	allocator: runtime.Allocator,
) -> (
	prepared: mln_plugin.Prepared_Sprite,
	err: mln_plugin.Error,
) {
	parts, known := forecast_sprite_parts(request.name)
	if !known {
		return {}, mln_plugin.error_invalid_argumentf("unknown forecast sprite '%s'", request.name)
	}
	ratio := support.saturating_cast(u32, support.clamp_nan(support.ceil(request.density), 1.0, 4.0))
	side := LOGICAL_SIDE * ratio
	recipe := make([]u8, size_of(parts), allocator)
	endian.put_u32(recipe, .Little, transmute(u32)parts)
	info := mln_plugin.Style_Image_Info {
		width       = side,
		height      = side,
		pixel_ratio = f32(ratio),
	}
	return mln_plugin.Prepared_Sprite_Render{info = info, recipe = recipe}, nil
}

@(private = "file")
forecast_sprites_create_instance :: proc(
	_: ^Forecast_Sprites,
	_: mln_plugin.Style_Image_Info,
	recipe: []u8,
) -> (
	instance: Weather_Sprite,
	err: mln_plugin.Error,
) {
	if len(recipe) != size_of(Forecast_Sprite_Parts) {
		return {}, mln_plugin.error_invalid_argument("invalid forecast sprite recipe")
	}
	flags, _ := endian.get_u32(recipe, .Little)
	return {parts = transmute(Forecast_Sprite_Parts)flags}, nil
}

@(private)
Weather_Sprite :: struct {
	parts: Forecast_Sprite_Parts,
	mesh:  ^mln_plugin.Mesh, // Owned; nil before the first draw.
}

@(private, rodata)
weather_sprite_type := mln_plugin.Sprite_Instance_Type(Weather_Sprite) {
	render  = weather_sprite_render,
	destroy = weather_sprite_destroy,
}

@(private = "file")
weather_sprite_destroy :: proc(self: ^Weather_Sprite) {
	if self.mesh != nil {
		mln_plugin.mesh_destroy(self.mesh)
	}
	self^ = {}
}

@(private = "file")
weather_sprite_render :: proc(self: ^Weather_Sprite, cx: ^mln_plugin.Sprite_Render_Cx) -> (err: mln_plugin.Error) {
	if self.mesh == nil {
		self.mesh = weather_sprite_create_mesh(cx.resources) or_return
	}
	time_ns := support.rem_euclid(cx.time_point_ns.? or_else 0, CLOCK_PERIOD_NS)
	props := Forecast_Sprite_Ubo {
		time  = f32(f64(time_ns) * 1e-9),
		flags = self.parts,
	}
	mln_plugin.sprite_render_cx_draw(cx, self.mesh, {mem.ptr_to_bytes(&props)}) or_return
	mln_plugin.sprite_render_cx_request_repaint(cx)
	return nil
}

// Makes the square that covers a sprite. Free it with `mln_plugin.mesh_destroy`.
@(private = "file")
weather_sprite_create_mesh :: proc(res: ^mln_plugin.Resources) -> (mesh: ^mln_plugin.Mesh, err: mln_plugin.Error) {
	program_desc := forecast_sprite_program_desc()
	program := mln_plugin.resources_create_program(res, &program_desc) or_return
	defer mln_plugin.program_destroy(program)
	corners := [4][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}
	stride := u32(size_of(corners[0]))
	vertices := mln_plugin.resources_create_vertices(res, mem.ptr_to_bytes(&corners), len(corners), stride) or_return
	defer mln_plugin.vertex_buffer_destroy(vertices)
	indexes := mln_plugin.resources_quad_indexes(res) or_return
	defer mln_plugin.index_buffer_destroy(indexes)
	attributes := [?]mln_plugin.Vertex_Attribute{{"corner", .Short2, 0}}
	bindings := [?]mln_plugin.Vertex_Binding {
		{buffer = vertices, stride = stride, first_vertex = 0, attributes = attributes[:]},
	}
	ranges := [?]mln_plugin.Draw_Range{mln_plugin.draw_range_indexes(6)}
	desc := mln_plugin.Mesh_Desc {
		program            = program,
		projection_variant = .Mercator,
		color_mode         = .Alpha_Blended,
		cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
		draw_mode          = mln_plugin.Draw_Mode_Triangles{},
		vertex_bindings    = bindings[:],
		vertex_count       = len(corners),
		indexes            = indexes,
		ranges             = ranges[:],
	}
	return mln_plugin.resources_create_mesh(res, &desc)
}
