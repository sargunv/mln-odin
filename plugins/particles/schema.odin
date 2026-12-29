package mln_plugins_particles

import "core:math"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Maximum particle slots per octave (two octaves are drawn).
@(private)
MAX_OCTAVE_COUNT :: f32(16_384.0)

// Style-spec blend mode names matching `mln_style.Layer_Blend_Type`.
@(private)
LAYER_BLEND_VARIANTS :: []string {
	"normal",
	"multiply",
	"screen",
	"overlay",
	"darken",
	"lighten",
	"color-dodge",
	"color-burn",
	"hard-light",
	"soft-light",
	"difference",
	"exclusion",
	"hue",
	"saturation",
	"color",
	"luminosity",
	"plus-lighter",
}

// Maps a `particle-layer-blend` enum index to `mln_plugin.Layer_Blend`.
@(private, require_results)
layer_blend_from_index :: proc(index: u32) -> mln_plugin.Layer_Blend {
	switch index {
	case 1:
		return .Multiply
	case 2:
		return .Screen
	case 3:
		return .Overlay
	case 4:
		return .Darken
	case 5:
		return .Lighten
	case 6:
		return .Color_Dodge
	case 7:
		return .Color_Burn
	case 8:
		return .Hard_Light
	case 9:
		return .Soft_Light
	case 10:
		return .Difference
	case 11:
		return .Exclusion
	case 12:
		return .Hue
	case 13:
		return .Saturation
	case 14:
		return .Color
	case 15:
		return .Luminosity
	case 16:
		return .Plus_Lighter
	}
	return .Normal
}

// Sprite sampling mode packed into `Particle_Overlay_Ubo.sprite.x`.
@(private)
Sprite_Mode :: enum u8 {
	// No image set: procedural blurred disc or capsule.
	Procedural = 0,
	// Premultiplied RGBA style image tinted by `particle-color`.
	Rgba       = 1,
	// Signed-distance-field style image tinted by `particle-color`.
	Sdf        = 2,
}

// Paint property slots.
@(private)
SLOT_DENSITY :: u32(0)
@(private)
SLOT_COLOR :: u32(1)
@(private)
SLOT_OPACITY :: u32(2)
@(private)
SLOT_LAYER_BLEND :: u32(3)
@(private)
SLOT_SIZE :: u32(4)
@(private)
SLOT_BLUR :: u32(5)
@(private)
SLOT_IMAGE :: u32(6)
@(private)
SLOT_DIRECTION :: u32(7)
@(private)
SLOT_ELEVATION :: u32(8)
@(private)
SLOT_SPREAD :: u32(9)
@(private)
SLOT_SPEED :: u32(10)
@(private)
SLOT_STRETCH :: u32(11)
@(private)
SLOT_TURBULENCE :: u32(12)
@(private)
SLOT_SPIN :: u32(13)
@(private)
SLOT_SEED :: u32(14)
@(private)
SLOT_TIME :: u32(15)

// Each entry is what `mln_plugin.property_desc_paint` returns for it, written
// out: `transitions` is true for floats, colors and rotations, but not for the
// seed and the time. Not written after start.
@(private)
overlay_properties := [?]mln_plugin.Property_Desc {
	{name = "particle-density", scope = .Paint, default = mln_plugin.Property_Default_Float(2.0), transitions = true},
	{name = "particle-color", scope = .Paint, default = mln_plugin.COLOR_WHITE, transitions = true},
	{name = "particle-opacity", scope = .Paint, default = mln_plugin.Property_Default_Float(1.0), transitions = true},
	{
		name = "particle-layer-blend",
		scope = .Paint,
		default = mln_plugin.Property_Default_Enum{variants = LAYER_BLEND_VARIANTS},
	},
	{name = "particle-size", scope = .Paint, default = mln_plugin.Property_Default_Float(6.0), transitions = true},
	{name = "particle-blur", scope = .Paint, default = mln_plugin.Property_Default_Float(0.5), transitions = true},
	{name = "particle-image", scope = .Paint, default = ""},
	{
		name = "particle-direction",
		scope = .Paint,
		default = mln_plugin.Property_Default_Rotation_Degrees(0.0),
		transitions = true,
	},
	{
		name = "particle-elevation",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(-90.0),
		transitions = true,
	},
	{name = "particle-spread", scope = .Paint, default = mln_plugin.Property_Default_Float(10.0), transitions = true},
	{name = "particle-speed", scope = .Paint, default = mln_plugin.Property_Default_Float(80.0), transitions = true},
	{name = "particle-stretch", scope = .Paint, default = mln_plugin.Property_Default_Float(0.0), transitions = true},
	{
		name = "particle-turbulence",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(0.0),
		transitions = true,
	},
	{name = "particle-spin", scope = .Paint, default = mln_plugin.Property_Default_Float(0.0), transitions = true},
	{name = "particle-seed", scope = .Paint, default = mln_plugin.Property_Default_Float(0.0)},
	{name = "particle-time", scope = .Paint, default = mln_plugin.Property_Default_Float(-1.0)},
}

// Returns whether the evaluated overlay layer can produce any visible pixels.
@(private, require_results)
overlay_is_visible :: proc(evaluated: ^mln_plugin.Evaluated_Layer) -> bool {
	opacity := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_OPACITY) or_else 1.0
	density := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_DENSITY) or_else 2.0
	color := mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_COLOR) or_else mln_plugin.COLOR_WHITE
	size := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_SIZE) or_else 6.0
	return opacity > 0.0 && density > 0.0 && color.a > 0.0 && size > 0.0
}

// Returns whether the evaluated overlay layer has any time-dependent motion.
@(private, require_results)
overlay_has_motion :: proc(evaluated: ^mln_plugin.Evaluated_Layer) -> bool {
	speed := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_SPEED) or_else 80.0
	turbulence := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_TURBULENCE) or_else 0.0
	spin := mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_SPIN) or_else 0.0
	return speed > 0.0 || turbulence > 0.0 || spin > 0.0
}

// Evaluated and clamped paint properties for one `org.maplibre.mlnrs.plugin.particle-overlay`
// frame.
@(private)
Overlay_Props :: struct {
	density:       f32,
	color:         mln_plugin.Color,
	opacity:       f32,
	layer_blend:   mln_plugin.Layer_Blend,
	size:          f32,
	blur:          f32,
	direction_deg: f32,
	elevation_deg: f32,
	spread_deg:    f32,
	speed:         f32,
	stretch:       f32,
	turbulence:    f32,
	spin_deg_s:    f32,
	seed:          f32,
	// The `particle-time` override in seconds, if it fixes the time.
	fixed_time_s:  Maybe(f32),
}

// Reads and clamps all paint properties from `evaluated`.
@(private, require_results)
overlay_props_read :: proc(evaluated: ^mln_plugin.Evaluated_Layer) -> Overlay_Props {
	number :: proc(evaluated: ^mln_plugin.Evaluated_Layer, slot: u32, default: f32) -> f32 {
		return mln_plugin.evaluated_layer_paint_f32(evaluated, slot) or_else default
	}
	density := support.max_num(number(evaluated, SLOT_DENSITY, 2.0), 0.0)
	color := mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_COLOR) or_else mln_plugin.COLOR_WHITE
	opacity := support.clamp_nan(number(evaluated, SLOT_OPACITY, 1.0), 0.0, 1.0)
	layer_blend := layer_blend_from_index(mln_plugin.evaluated_layer_paint_enum(evaluated, SLOT_LAYER_BLEND) or_else 0)
	size := support.clamp_nan(number(evaluated, SLOT_SIZE, 6.0), 0.0, 512.0)
	blur := support.clamp_nan(number(evaluated, SLOT_BLUR, 0.5), 0.0, 1.0)
	direction_deg := mln_plugin.evaluated_layer_paint_rotation_degrees(evaluated, SLOT_DIRECTION) or_else 0.0
	elevation_deg := support.clamp_nan(number(evaluated, SLOT_ELEVATION, -90.0), -90.0, 90.0)
	spread_deg := support.clamp_nan(number(evaluated, SLOT_SPREAD, 10.0), 0.0, 180.0)
	speed := support.clamp_nan(number(evaluated, SLOT_SPEED, 80.0), 0.0, 10_000.0)
	stretch := support.clamp_nan(number(evaluated, SLOT_STRETCH, 0.0), 0.0, 2.0)
	turbulence := support.clamp_nan(number(evaluated, SLOT_TURBULENCE, 0.0), 0.0, 2_000.0)
	spin_deg_s := support.clamp_nan(number(evaluated, SLOT_SPIN, 0.0), 0.0, 3_600.0)
	seed := math.floor(support.clamp_nan(number(evaluated, SLOT_SEED, 0.0), 0.0, 65_535.0))
	particle_time := number(evaluated, SLOT_TIME, -1.0)
	fixed_time_s: Maybe(f32)
	if support.is_finite(particle_time) && particle_time >= 0.0 {
		fixed_time_s = particle_time
	}

	return {
		density = density,
		color = color,
		opacity = opacity,
		layer_blend = layer_blend,
		size = size,
		blur = blur,
		direction_deg = direction_deg,
		elevation_deg = elevation_deg,
		spread_deg = spread_deg,
		speed = speed,
		stretch = stretch,
		turbulence = turbulence,
		spin_deg_s = spin_deg_s,
		seed = seed,
		fixed_time_s = fixed_time_s,
	}
}
