package mln_builtins

// The GLSL (for Vulkan, OpenGL, and OpenGL ES) of the fill extrusions'
// programs.
//
// The variants that darken the walls near the ground (`WALL_OCCLUSION`)
// use each fragment's height above the ground to attenuate ambient light.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

when FEATURE_LAYER_FILL_EXTRUSION {
	@(private = "file")
	PATTERN_POS :: GLSL_PATTERN_POS
} else {
	@(private = "file")
	PATTERN_POS :: ""
}

// `wall_normal`, the normal at a wall's end from its outline vertex's
// `decimals_ed.x`: the one the walls there share, or else `own`, the
// wall's own.
@(private = "file")
WALL_NORMAL ::
	`
// The normal at the end of a fill extrusion wall from its outline vertex's
// packed decimals_ed.x: the one the walls there share, whose angle from -pi
` +
	"// its bits 2 to 15 hold where bit 1 is set, or else `own`, the wall's.\n" +
	`vec2 wall_normal(highp uint bits, vec2 own) {
    if ((bits & 2u) == 0u) {
        return own;
    }
    highp float angle = float(bits >> 2u) * (6.283185307179586 / 16384.0) - 3.141592653589793;
    return vec2(cos(angle), sin(angle));
}
`

// `roof_height`, how high the extrusion's roof is, and `roof_pitch_height`,
// how high it is at its shape's pitch, which a negative height stands for:
// of a variant with roofs that aren't flat. No roof is higher than its
// extrusion, and a flat one, which has no pitch height, has no height.
@(private = "file")
ROOF_HEIGHT :: `
    highp float roof_height;
#if defined(HAS_UNIFORM_u_roof_height)
    roof_height = props.roof_height;
#else
    // The feature's heights at the zooms its height is mixed from: it has
    // none where either is negative.
    highp float roof_height_t = MLN_drawableVector_roof_height_t;
    highp vec2 roof_heights = row_stops(uint(a_feature), MLN_drawableVector_row_layout, 16u);
    highp float roof_height_low = roof_height_t >= 1.0 ? roof_heights.y : roof_heights.x;
    highp float roof_height_high = roof_height_t <= 0.0 ? roof_heights.x : roof_heights.y;
    roof_height =
        min(roof_height_low, roof_height_high) < 0.0 ? -1.0 : mix(roof_height_low, roof_height_high, roof_height_t);
#endif
    highp float roof_pitch_height = float(a_roof.y) / 16.0;
    roof_height = min(roof_height < 0.0 ? roof_pitch_height : roof_height, roof_pitch_height == 0.0 ? 0.0 : max(height - base, 0.0));
`

// A roof vertex's `top`, how high it is, and `normal`, which way its
// surface faces: at the extrusion's height and up, or on a roof that isn't
// flat, as far down from there as the vertex is from the roof's top, on a
// surface with the vertex's slope. The underside of an overhang reverses
// the normal. At zero roof height the outline replaces the bulb.
@(private = "file")
ROOF_SURFACE ::
	`
    highp vec2 roof_pos = vec2(a_pos);
    highp float top = height;
    vec3 normal = vec3(0.0, 0.0, 1.0);
#ifdef PITCHED_ROOFS
` +
	ROOF_HEIGHT +
	`
    top -= roof_height * (1.0 - float(a_roof.x) / 65535.0);
    bool down = (uint(a_decimals_ed.x) & 16u) != 0u && roof_height > 0.0;
    normal = normalize(vec3((vec2(a_roof.zw) - 32768.0) * (roof_height / (1024.0 * max(roof_pitch_height, 0.0625))), 1.0)) * (down ? -1.0 : 1.0);
    if (roof_pitch_height > 0.0 && (uint(a_decimals_ed.x) & (roof_height == 0.0 ? 8u : 4u)) != 0u) {
        roof_pos = vec2(0.0);
    }
#endif
`

// `top`, how high the wall's top is at the vertex's end of it, which
// `pos_xy.x` picks: the extrusion's height, or under a roof that isn't
// flat, where the roof is over the outline vertex there.
@(private = "file")
WALL_TOP ::
	`
    highp float top = height;
#ifdef PITCHED_ROOFS
` +
	ROOF_HEIGHT +
	`
    top -= roof_height * (1.0 - float(pos_xy.x == 0.0 ? a_roof.x : a_roof.z) / 65535.0);
#endif
`

// `light_at`, the light on a surface at a point of the tile.
@(private = "file")
LIGHT_AT ::
	"\n" +
	"// The light on a surface at `pos` of the tile, in the frame of the map\n" +
	`// there, x east, y south and z up: on the flat map, the map's light; on the
// globe, the light in the unit sphere's frame turned into the frame of the
` +
	"// sphere's surface at `pos`, blended in by the projection's transition.\n" +
	`vec3 light_at(vec2 pos) {
#ifdef PROJECTION_GLOBE
    vec3 up = MLN_PROJECTION_anchor.xyz + projectToSphere(pos + MLN_PROJECTION_translate, pos);
    vec3 east = normalize(vec3(up.z, 0.0, -up.x));
    vec3 south = cross(east, up);
    vec3 light = props.globe_light_position;
    vec3 turned = vec3(-dot(light, east), -dot(light, south), dot(light, up));
    return mix(props.light_position, turned, MLN_PROJECTION_projection_transition);
#else
    return props.light_position;
#endif
}
`

// `wall_height`, which the vertex stages of the variants that darken the
// walls near the ground pass their fragment stages at the location between its two parts.
@(private = "file")
WALL_HEIGHT_START :: `
#ifdef WALL_OCCLUSION
MLN_LOC(`

@(private = "file")
WALL_HEIGHT_END :: `) out highp float v_wall_height;
#endif
`


// `wall_occlusion`, which the fragment stages of the variants that darken
// the walls near the ground read, with the height they read it at, from the
// location between its two parts.
@(private = "file")
WALL_OCCLUSION_START :: `
#ifdef WALL_OCCLUSION
MLN_LOC(`

@(private = "file")
WALL_OCCLUSION_END :: `) in highp float v_wall_height;

// The fraction of ambient light reaching the wall at this height in meters.
highp float wall_occlusion(highp float height) {
    highp float nearness = 1.0 - clamp(height / props.wall_occlusion_radius, 0.0, 1.0);
    return 1.0 - props.wall_occlusion_intensity * nearness * sqrt(nearness);
}
#endif
`


// Shading shared by solid surfaces, elevation colors and patterns.
@(private = "file")
SHADING :: `
// Only the increase above the implicit ambient level comes from the sun.
// The implicit light's minimum color is part of the ambient contribution.
highp vec3 lit_color(highp vec3 base, highp float peak, highp float facing, highp float gradient, highp float ambient_visibility) {
    highp float low = 1.0 - props.light_intensity;
    highp vec3 sun = props.light_color;
    highp float direct = (peak - low) * facing;
    if (props.ambient_light.w > 0.0) {
        highp vec3 lighting = props.ambient_light.rgb * ambient_visibility + direct * sun;
        return clamp(base * lighting * gradient, vec3(0.0), vec3(1.0));
    }
    highp float implicit_light = (low * ambient_visibility + direct) * gradient;
    highp vec3 minimum = 0.3 * ambient_visibility * (1.0 - sun);
    return clamp(base * implicit_light * sun, minimum, vec3(1.0));
}

highp vec4 shade(highp vec4 color, highp vec2 light, highp float opacity, highp float ambient_visibility) {
    highp float luminance = color.r * 0.2126 + color.g * 0.7152 + color.b * 0.0722;
    highp float peak = max(1.0 - luminance + props.light_intensity, 1.0);
    highp vec3 lit = lit_color(color.rgb + 0.03, peak, light.x, light.y, ambient_visibility);
    return vec4(lit, 1.0) * opacity;
}
`

// The plain roofs' and walls' vertex outputs, their lighting, and
// `set_plain_color`, which sets them. Elevation colors and wall occlusion
// need per-fragment lighting.
@(private = "file")
PLAIN_VERTEX ::
	`
#ifdef ELEVATION_COLOR
#define EXTRUSION_COLOR row_block(uint(a_feature), MLN_drawableVector_row_layout, 20u)
#else
#define EXTRUSION_COLOR row_color(uint(a_feature), MLN_drawableVector_row_layout, 20u, MLN_drawableVector_color_t)
#endif

invariant gl_Position;

MLN_LOC(0) out vec4 v_color;
#ifdef PARTIAL_TILE
MLN_LOC(8) out highp vec2 v_tile_at;
#endif
#ifdef ELEVATION_COLOR
MLN_LOC(1) out highp float v_elevation;
MLN_LOC(2) flat out highp vec3 v_run;
#endif
#if defined(ELEVATION_COLOR) || defined(WALL_OCCLUSION)
MLN_LOC(3) out highp vec3 v_light;
#endif
#ifdef SHADOWS
#ifndef WALL_OCCLUSION
MLN_LOC(5) out vec4 v_shadow_color;
#endif
MLN_LOC(6) out highp vec4 v_shadow_coord;
#endif
` +
	WALL_HEIGHT_START +
	"4" +
	WALL_HEIGHT_END +
	SHADING +
	LIGHT_AT +
	mln_engine.SHADOW_GLSL_PROJECT +
	"\n" +
	"// The directional light `light` (`light_at`) of a surface facing `normal`,\n" +
	"// at `t` (0 at the base, 1 at the top) of a wall: how much it faces the\n" +
	`// light, and the vertical gradient's factor.
vec2 light_of(vec3 normal, vec3 light, float t, float base, float height) {
    // Calculate cos(theta), where theta is the angle between surface normal and diffuse light ray
    float directionalFraction = clamp(dot(normal, light), 0.0, 1.0);

    // Add gradient along z axis of side surfaces
    float gradient = 1.0;
    if (normal.z == 0.0) {
        float fMin = mix(0.7, 0.98, 1.0 - props.light_intensity);
        float factor = clamp((t + max(base, 0.0)) * sqrt(max(height, 0.0) / 150.0), fMin, 1.0);
        gradient = (1.0 - props.vertical_gradient) + (props.vertical_gradient * factor);
    }
    return vec2(directionalFraction, gradient);
}

#ifdef SHADOWS
highp vec4 extrusion_shadow_coord(highp vec2 pos, highp float z, float ndotl) {
    highp vec3 coord = shadow_coord_3d(
        pos,
        z,
        MLN_drawableVector_shadow_flat,
        props.shadow_flat_z,
        MLN_drawableVector_shadow_globe.xyz,
        props.shadow_globe_row0.xyz,
        props.shadow_globe_row1.xyz,
        props.shadow_globe_row2.xyz
    );
    return vec4(coord, ndotl);
}
#endif

` +
	"// Sets the outputs of a surface of `color` facing `normal` in the light\n" +
	"// `light`, `elevation` meters above the ground, at `opacity`.\n" +
	`void set_plain_color(vec4 color, vec3 normal, vec2 light, float opacity, float elevation, float color_t, highp vec2 pos, highp float world_z) {
#ifdef ELEVATION_COLOR
    v_color = vec4(0.0);
    v_elevation = elevation;
    v_run = vec3(color.xy, color_t);
    v_light = vec3(light, opacity);
#elif defined(WALL_OCCLUSION)
    v_color = color;
    v_light = vec3(light, opacity);
#else
    v_color = shade(color, light, opacity, 1.0);
#endif
#ifdef SHADOWS
#ifndef WALL_OCCLUSION
#ifdef ELEVATION_COLOR
    v_shadow_color = vec4(0.0);
#else
    v_shadow_color = shade(color, vec2(0.0, light.y), opacity, 1.0);
#endif
#endif
    v_shadow_coord = extrusion_shadow_coord(pos, world_z, light.x);
#endif
}
`

// The plain roofs' and walls' fragment stage. The variants that color by
// elevation read the color at the fragment's height above the ground from
// its extrusion's run of colors (layers_fill_extrusion_elevation.odin) and light it, but
// for a roof with a color of its own. The text of a wall's color by elevation
// goes between its two halves.
@(private = "file")
PLAIN_FRAGMENT_START ::
	SHADING +
	`
MLN_LOC(0) in vec4 v_color;
#ifdef PARTIAL_TILE
MLN_LOC(8) in highp vec2 v_tile_at;
#endif
#ifdef ELEVATION_COLOR
MLN_LOC(1) in highp float v_elevation;
MLN_LOC(2) flat in highp vec3 v_run;
#endif
#if defined(ELEVATION_COLOR) || defined(WALL_OCCLUSION)
MLN_LOC(3) in highp vec3 v_light;
#endif
#ifdef ELEVATION_COLOR
` +
	"// The texel `index` of the runs, whose rows follow on from each other.\n" +
	`highp vec4 elevation_texel(highp uint index) {
    highp uint width = uint(textureSize(u_elevation_colors, 0).x);
    return texelFetch(u_elevation_colors, ivec2(index % width, index / width), 0);
}

` +
	"// The color `f` of the way from a step's color `here` to the next step's\n" +
	"// `next`: their blend, or one of them on either side of where `here`'s\n" +
	`// alpha says the color changes.
highp vec4 elevation_step(highp vec4 here, highp vec4 next, highp float f) {
    if (here.a < 1.0) {
        return f >= here.a * (255.0 / 254.0) ? next : here;
    }
    return mix(here, next, f);
}

` +
	"// The color `elevation` meters up of the run that starts at the texel\n" +
	"// `run.x` and has `run.y` steps, a quarter of a meter apart, `run.z` of the\n" +
	`// way from the colors at its first zoom to those at its second.
highp vec4 elevation_color(highp float elevation, highp vec3 run) {
    highp float last = run.y - 1.0;
    highp float step = clamp(elevation * 4.0, 0.0, last);
    highp float below = floor(step);
    highp uint start = uint(run.x);
    highp uint i = start + 2u * uint(below);
    highp uint j = start + 2u * uint(min(below + 1.0, last));
    highp float f = step - below;
    highp vec4 at_min = elevation_step(elevation_texel(i), elevation_texel(j), f);
    highp vec4 at_max = elevation_step(elevation_texel(i + 1u), elevation_texel(j + 1u), f);
    return mix(at_min, at_max, run.z);
}
#endif
#ifdef SHADOWS
#ifndef WALL_OCCLUSION
MLN_LOC(5) in vec4 v_shadow_color;
#endif
MLN_LOC(6) in highp vec4 v_shadow_coord;
#endif
` +
	WALL_OCCLUSION_START +
	"4" +
	WALL_OCCLUSION_END +
	mln_engine.SHADOW_GLSL_SAMPLE +
	`
void main() {
#ifdef SHADOWS
    highp float shadow_weight = props.shadow_params.x * shadow_occluded(v_shadow_coord.xyz, props.shadow_params.y, props.shadow_params.z, v_shadow_coord.w > 0.0, true);
#endif
#ifdef PARTIAL_TILE` +
	TILE_COVERAGE_CLIP_GLSL +
	`
#endif
#ifdef WALL_OCCLUSION
#ifdef ELEVATION_COLOR
    highp vec4 base_color = `

@(private = "file")
PLAIN_FRAGMENT_END :: `;
#else
    highp vec4 base_color = v_color;
#endif
    highp vec2 light = v_light.xy;
#ifdef SHADOWS
    light.x *= 1.0 - shadow_weight;
#endif
    highp vec4 color = shade(base_color, light, v_light.z, wall_occlusion(v_wall_height));
#else
    highp vec4 color = v_color;
#ifdef SHADOWS
    color = mix(color, v_shadow_color, shadow_weight);
#endif
#ifdef ELEVATION_COLOR
    // A roof with a color of its own was already lit at the vertices.
    if (color.a <= 0.0) {
#ifdef SHADOWS
        highp vec2 light_xy = vec2(v_light.x * (1.0 - shadow_weight), v_light.y);
#else
        highp vec2 light_xy = v_light.xy;
#endif
        color = shade(elevation_color(v_elevation, v_run), light_xy, v_light.z, 1.0);
    }
#endif
#endif
    fragColor = mln_fog(color, gl_FragCoord.w);
}
`


@(private = "file")
PLAIN_FRAGMENT :: PLAIN_FRAGMENT_START + "elevation_color(v_elevation, v_run)" + PLAIN_FRAGMENT_END

// The fragment stage of the programs that draw roofs and walls in one mesh:
// `PLAIN_FRAGMENT`, or an empty one where they draw only depth.
@(private = "file")
UNIFIED_PLAIN_FRAGMENT ::
	`
#ifdef DEPTH_ONLY
#ifdef PARTIAL_TILE
MLN_LOC(8) in highp vec2 v_tile_at;
#endif
void main() {
#ifdef PARTIAL_TILE` +
	TILE_COVERAGE_CLIP_GLSL +
	`
#endif
    fragColor = vec4(0.0);
}
#else
` +
	PLAIN_FRAGMENT_START +
	`v_color.a > 0.0 ? v_color : elevation_color(v_elevation, v_run)` +
	PLAIN_FRAGMENT_END +
	`
#endif
`

// `PLAIN_VERTEX` of those programs, which declares only the position where they
// draw only depth.
@(private = "file")
UNIFIED_PLAIN_VERTEX ::
	`
#ifdef DEPTH_ONLY
invariant gl_Position;
#ifdef PARTIAL_TILE
MLN_LOC(8) out highp vec2 v_tile_at;
#endif
#else
` +
	PLAIN_VERTEX +
	`
#endif
`

// `base` and `height` of the row `a_feature`, which a row of one stop per field
// reads at once where the same texel holds them.
//
// `HAS_UNIFORM_u_base` and `HAS_UNIFORM_u_height` aren't tested within each
// other, so that the rewriter that specializes the SPIR-V by property can lower
// each by itself.
@(private = "file")
COALESCED_BASE_AND_HEIGHT :: `
#ifdef SOURCE_ROWS
    highp uint base_quad_off = 0xffffffffu;
    highp vec4 base_quad = vec4(0.0);
    highp float base;
#if defined(HAS_UNIFORM_u_base)
    base = props.base;
#else
    highp uint base_off = (MLN_drawableVector_row_layout >> 4u) & 15u;
    base_quad_off = base_off >> 2u;
    base_quad = ROW_QUAD(uint(a_feature) * (MLN_drawableVector_row_layout & 15u) + base_quad_off);
    base = base_quad[base_off & 3u];
#endif

    highp float height;
#if defined(HAS_UNIFORM_u_height)
    height = max(props.height, base);
#else
    highp uint height_off = (MLN_drawableVector_row_layout >> 8u) & 15u;
    highp uint height_quad_off = height_off >> 2u;
    highp vec4 height_quad;
    if (height_quad_off == base_quad_off) {
        height_quad = base_quad;
    } else {
        height_quad = ROW_QUAD(uint(a_feature) * (MLN_drawableVector_row_layout & 15u) + height_quad_off);
    }
    height = max(height_quad[height_off & 3u], base);
#endif
#else
    highp float base;
#if defined(HAS_UNIFORM_u_base)
    base = props.base;
#else
    base = row_number(uint(a_feature), MLN_drawableVector_row_layout, 4u, MLN_drawableVector_base_t);
#endif

    highp float height;
#if defined(HAS_UNIFORM_u_height)
    height = max(props.height, base);
#else
    height = max(row_number(uint(a_feature), MLN_drawableVector_row_layout, 8u, MLN_drawableVector_height_t), base);
#endif
#endif
`

// The end of those programs' vertex stages, around the text that reads the
// ground's height under a wall's vertex: the position and, unless they draw only
// depth, the color, which a roof may have of its own.
@(private = "file")
UNIFIED_PLAIN_FINISH_START :: `
#ifdef PARTIAL_TILE
    v_tile_at = (at - MLN_drawableVector_tile_part.xy) * MLN_drawableVector_tile_part.zw;
#endif
    gl_Position = projectTileFor3D(at, z);
#ifndef DEPTH_ONLY
#ifdef WALL_OCCLUSION
#ifdef TERRAIN
    if (is_roof) {
        v_wall_height = 1.0e9;
    } else {
        v_wall_height = z - (`

@(private = "file")
UNIFIED_PLAIN_FINISH_END :: `);
    }
#else
    v_wall_height = is_roof ? 1.0e9 : z;
#endif
#endif

    highp vec4 color;
#if defined(HAS_UNIFORM_u_color)
    color = props.color;
#else
    color = EXTRUSION_COLOR;
#endif

    bool roofed = false;
    highp vec4 roof_color = vec4(0.0);
    if (is_roof) {
#if defined(HAS_UNIFORM_u_roof_color)
        roofed = props.roof_color.x >= 0.0;
        roof_color = props.roof_color;
#else
        highp float roof_color_t = MLN_drawableVector_roof_color_t;
        highp vec4 roof_colors = row_color_stops(uint(a_feature), MLN_drawableVector_row_layout, 24u);
        roofed = (roof_color_t >= 1.0 || roof_colors.x >= 0.0) && (roof_color_t <= 0.0 || roof_colors.z >= 0.0);
        roof_color = unpack_mix_color(roof_colors, roof_color_t);
#endif
#if !defined(ELEVATION_COLOR)
        if (roofed) {
            color = roof_color;
        }
#endif
    }

    vec2 light = light_of(normal, light_at(at), t, base, height);
    set_plain_color(color, normal, light, opacity, z - ele, MLN_drawableVector_color_t, at, z);
#ifdef ELEVATION_COLOR
    if (roofed) {
#ifdef WALL_OCCLUSION
        v_color = vec4(roof_color.rgb, 1.0);
#else
        v_color = shade(roof_color, light, opacity, 1.0);
#ifdef SHADOWS
        v_shadow_color = shade(roof_color, vec2(0.0, light.y), opacity, 1.0);
#endif
#endif
    }
#endif
#endif
`

@(private, rodata)
glsl_fill_extrusion := mln_gfx.Glsl_Source {
	vertex   = PLAIN_VERTEX + `
void main() {
    highp float base;
#if defined(HAS_UNIFORM_u_base)
    base = props.base;
#else
    base = row_number(uint(a_feature), MLN_drawableVector_row_layout, 4u, MLN_drawableVector_base_t);
#endif

    highp float height;
#if defined(HAS_UNIFORM_u_height)
    height = max(props.height, base);
#else
    height = max(row_number(uint(a_feature), MLN_drawableVector_row_layout, 8u, MLN_drawableVector_height_t), base);
#endif

    highp float opacity;
#if defined(HAS_UNIFORM_u_opacity)
    opacity = props.opacity;
#else
    opacity = clamp(row_number(uint(a_feature), MLN_drawableVector_row_layout, 12u, MLN_drawableVector_opacity_t), 0.0, 1.0) * props.opacity;
    // An extrusion at 0 draws nothing, so it hides nothing behind it.
    if (opacity <= 0.0) {
        gl_Position = vec4(0.0);
        return;
    }
#endif

    // The walls' color, which a roof without one of its own has.
    highp vec4 color;
#if defined(HAS_UNIFORM_u_color)
    color = props.color;
#else
    color = EXTRUSION_COLOR;
#endif
    // The roof's color: the layer's, or the feature's. It has one unless
    // the values the color is of are negative.
    bool roofed;
    highp vec4 roof_color;
#if defined(HAS_UNIFORM_u_roof_color)
    roofed = props.roof_color.x >= 0.0;
    roof_color = props.roof_color;
#else
    highp float roof_color_t = MLN_drawableVector_roof_color_t;
    highp vec4 roof_colors = row_color_stops(uint(a_feature), MLN_drawableVector_row_layout, 24u);
    roofed = (roof_color_t >= 1.0 || roof_colors.x >= 0.0) && (roof_color_t <= 0.0 || roof_colors.z >= 0.0);
    roof_color = unpack_mix_color(roof_colors, roof_color_t);
#endif
#if !defined(ELEVATION_COLOR)
    if (roofed) {
        color = roof_color;
    }
#endif
` + ROOF_SURFACE + `
    float t = 1.0;
    // Over terrain, the extrusion stands on the ground under its polygon's
    // centroid.
#ifdef TERRAIN
    float ele = a_ground_height;
#else
    float ele = 0.0;
#endif
    float z = top + ele;
#ifdef PARTIAL_TILE
    v_tile_at = (roof_pos - MLN_drawableVector_tile_part.xy) * MLN_drawableVector_tile_part.zw;
#endif
    gl_Position = projectTileFor3D(roof_pos, z);
#ifdef WALL_OCCLUSION
    v_wall_height = 1.0e9;
#endif

    vec2 light = light_of(normal, light_at(roof_pos), t, base, height);
    set_plain_color(color, normal, light, opacity, z - ele, MLN_drawableVector_color_t, roof_pos, z);
#if defined(ELEVATION_COLOR) && !defined(WALL_OCCLUSION)
    if (roofed) {
        v_color = shade(roof_color, light, opacity, 1.0);
#ifdef SHADOWS
        v_shadow_color = shade(roof_color, vec2(0.0, light.y), opacity, 1.0);
#endif
    }
#endif
}
`,
	fragment = PLAIN_FRAGMENT,
}

// Each float carrying two color channels needs all sixteen bits. Not
// written after start.
@(private = "file")
glsl_fill_extrusion_declarations := mln_gfx.Glsl_Es_Declarations {
	highp_samplers = {"feature_rows"},
}

// Not written after start.
@(private)
glsl_fill_extrusion_es := mln_gfx.glsl_source_es(&glsl_fill_extrusion, &glsl_fill_extrusion_declarations)

// The body of the fill extrusion walls' vertex stages around the
// text that gives the wall's `top` (`WALL_TOP`), which read their
// wall's corner, outline vertices and paint values from `a_pos`,
// `a_outline_pos`, `a_decimals_ed`, `a_next_outline_pos`,
// `a_next_decimals_ed` and the paint row selected by `a_feature`.
@(private = "file")
FILL_EXTRUSION_WALL_MAIN_START :: `

    vec2 instancePos = vec2(a_outline_pos);
    vec2 instanceDecimalsEd = vec2(a_decimals_ed);

    highp float base;
#if defined(HAS_UNIFORM_u_base)
    base = props.base;
#else
    base = row_number(uint(a_feature), MLN_drawableVector_row_layout, 4u, MLN_drawableVector_base_t);
#endif

    highp float height;
#if defined(HAS_UNIFORM_u_height)
    height = max(props.height, base);
#else
    height = max(row_number(uint(a_feature), MLN_drawableVector_row_layout, 8u, MLN_drawableVector_height_t), base);
#endif

    highp float opacity;
#if defined(HAS_UNIFORM_u_opacity)
    opacity = props.opacity;
#else
    opacity = clamp(row_number(uint(a_feature), MLN_drawableVector_row_layout, 12u, MLN_drawableVector_opacity_t), 0.0, 1.0) * props.opacity;
    // An extrusion at 0 draws nothing, so it hides nothing behind it.
    if (opacity <= 0.0) {
        gl_Position = vec4(0.0);
        return;
    }
#endif

    highp vec4 color;
#if defined(HAS_UNIFORM_u_color)
    color = props.color;
#else
    color = EXTRUSION_COLOR;
#endif
    bool isDiscarded = mod(instanceDecimalsEd.x, 2.0) > 0.0;
    if (isDiscarded) {
        gl_Position = vec4(0.0);
        v_color = vec4(0.0);
        return;
    }

    vec2 nextInstancePos = vec2(a_next_outline_pos);
    vec2 p1 = instancePos;
    vec2 p2 = nextInstancePos;
    vec2 edgevector = normalize(p2 - p1);
    vec2 own = vec2(-edgevector.y, edgevector.x);

    vec2 pos_xy = vec2(a_pos);
    vec3 normal = vec3(pos_xy.x == 0.0 ? wall_normal(uint(a_decimals_ed.x), own) : wall_normal(uint(a_next_decimals_ed.x), own), 0.0);
    float t = pos_xy.y;
`

@(private = "file")
FILL_EXTRUSION_WALL_MAIN_END :: `
    // Over terrain, the extrusion stands on the ground under its polygon's
    // centroid, its base 10 m lower where it is at the ground, so that it
    // meets a slope.
#ifdef TERRAIN
    float ele = a_ground_height.x;
    float z = t > 0.0 ? top + ele : base + ele - (base != 0.0 ? 0.0 : 10.0);
#else
    float ele = 0.0;
    float z = t > 0.0 ? top : base;
#endif

    vec2 at = pos_xy.x == 0.0 ? p1 : p2;
#ifdef PARTIAL_TILE
    v_tile_at = (at - MLN_drawableVector_tile_part.xy) * MLN_drawableVector_tile_part.zw;
#endif
    gl_Position = projectTileFor3D(at, z);
#ifdef WALL_OCCLUSION
#ifdef TERRAIN
    v_wall_height = z - (pos_xy.x == 0.0 ? a_ground_height.y : a_ground_height.z);
#else
    v_wall_height = z;
#endif
#endif

    set_plain_color(color, normal, light_of(normal, light_at(at), t, base, height), opacity, z - ele, MLN_drawableVector_color_t, at, z);
`


@(private, rodata)
glsl_fill_extrusion_instanced := mln_gfx.Glsl_Source {
	vertex   = WALL_NORMAL + PLAIN_VERTEX + `
void main() {
` + FILL_EXTRUSION_WALL_MAIN_START + WALL_TOP + FILL_EXTRUSION_WALL_MAIN_END + "}\n",
	fragment = PLAIN_FRAGMENT,
}

// Not written after start.
@(private)
glsl_fill_extrusion_instanced_es := mln_gfx.glsl_source_es(
	&glsl_fill_extrusion_instanced,
	&glsl_fill_extrusion_declarations,
)

// Flat roofs and their walls in one mesh without vertex inputs: a vertex reads
// its outline vertex, a wall's next one and their paint values from storage
// buffers, by its index. (Vulkan only. GL ES vertex stages read no storage
// buffers.)
@(private, rodata)
glsl_fill_extrusion_pulled := mln_gfx.Glsl_Source {
	vertex   = `
#ifndef DEPTH_ONLY
` + WALL_NORMAL + `
#endif
` + UNIFIED_PLAIN_VERTEX + `
void main() {
    // Each bucket vertex occupies 5 contiguous indices (5 * local + slot):
    // 0..3 are the 4 wall quad corners and 4 is the roof vertex, keeping
    // the index range dense for mobile TBDR GPUs. Bit 30 of gl_InstanceIndex
    // selects wide roof-only indexing (0 + gl_VertexIndex) for oversized
    // polygons.
    const uint inst = uint(gl_InstanceIndex);
    const uint vid = uint(gl_VertexIndex);
    const bool roof_wide = (inst & 0x40000000u) != 0u;
    const uint base_idx = inst & 0x3fffffffu;
    const uint local = roof_wide ? vid : (vid / 5u);
    const uint slot = roof_wide ? 4u : (vid - local * 5u);
    const bool is_roof = slot == 4u;
    const uint idx = base_idx + local;

    const uint stride = 2u + (MLN_drawableVector_row_layout >> 31u);
    const uint vertex_count = MLN_drawableVector_vertex_count;
    // Mali IDVS shades vertices in 4-index groups and can invoke the vertex
    // shader for unreferenced trailing indices past the last vertex. Guard
    // storage-buffer reads so an out-of-bounds lane never loads garbage into
    // a_feature and faults on featureRows.
    if (idx >= vertex_count) {
        gl_Position = vec4(0.0);
        return;
    }
    const uint vertex_at = stride * idx;
    const uint pos_word = wallVertices.words[vertex_at];
    const uint decimals_ed_word = wallVertices.words[vertex_at + 1u];
    const vec2 p1 = vec2(float(int(pos_word << 16u) >> 16), float(int(pos_word) >> 16));
    const uint dec1 = decimals_ed_word & 0xffffu;
    const uint a_feature = stride == 3u ? wallVertices.words[vertex_at + 2u] : 0u;
` + COALESCED_BASE_AND_HEIGHT + `
    highp float opacity;
#if defined(HAS_UNIFORM_u_opacity)
    opacity = props.opacity;
#else
    opacity = clamp(row_number(a_feature, MLN_drawableVector_row_layout, 12u, MLN_drawableVector_opacity_t), 0.0, 1.0) * props.opacity;
    if (opacity <= 0.0) {
        gl_Position = vec4(0.0);
        return;
    }
#endif

    highp vec2 at;
    float t;
#ifndef DEPTH_ONLY
    vec3 normal;
    uint pos_x = 0u;
#endif
    if (is_roof) {
        at = p1;
        t = 1.0;
#ifndef DEPTH_ONLY
        normal = vec3(0.0, 0.0, 1.0);
#endif
    } else {
        if ((dec1 & 1u) != 0u || idx + 1u >= vertex_count) {
            gl_Position = vec4(0.0);
            return;
        }
        const uint next_pos_word = wallVertices.words[vertex_at + stride];
        const vec2 p2 = vec2(float(int(next_pos_word << 16u) >> 16), float(int(next_pos_word) >> 16));
        const uint corner_x = slot < 2u ? 1u : 0u;
        at = corner_x != 0u ? p2 : p1;
        t = float(slot & 1u);
#ifndef DEPTH_ONLY
        pos_x = corner_x;
        const uint next_dec = wallVertices.words[vertex_at + stride + 1u] & 0xffffu;
        const vec2 edgevector = normalize(p2 - p1);
        const vec2 own = vec2(-edgevector.y, edgevector.x);
        normal = vec3(corner_x == 0u ? wall_normal(dec1, own) : wall_normal(next_dec, own), 0.0);
#endif
    }

#ifdef TERRAIN
#ifdef WALL_OCCLUSION
    float ele = wallHeights.words[2u * idx];
#else
    float ele = wallHeights.words[idx];
#endif
    float z = t > 0.0 ? height + ele : base + ele - (base != 0.0 ? 0.0 : 10.0);
#else
    float ele = 0.0;
    float z = t > 0.0 ? height : base;
#endif
` + UNIFIED_PLAIN_FINISH_START + `pos_x == 0u ? wallHeights.words[2u * idx + 1u] : wallHeights.words[2u * idx + 3u]` + UNIFIED_PLAIN_FINISH_END + "\n}\n",
	fragment = UNIFIED_PLAIN_FRAGMENT,
}

// Flat roofs and their walls in one mesh of compact vertices, for OpenGL and
// WebGL 2.
@(private, rodata)
glsl_fill_extrusion_unified := mln_gfx.Glsl_Source {
	vertex   = UNIFIED_PLAIN_VERTEX + `
void main() {
    highp uint packed_normal = uint(a_normal_t.x);
    highp uint a_feature = uint(a_normal_t.y);
` + COALESCED_BASE_AND_HEIGHT + `
    highp float opacity;
#if defined(HAS_UNIFORM_u_opacity)
    opacity = props.opacity;
#else
    opacity = clamp(row_number(a_feature, MLN_drawableVector_row_layout, 12u, MLN_drawableVector_opacity_t), 0.0, 1.0) * props.opacity;
    if (opacity <= 0.0) {
        gl_Position = vec4(0.0);
        return;
    }
#endif

    bool is_roof = packed_normal == 0u;
    float t = is_roof ? 1.0 : float(packed_normal & 1u);
#ifndef DEPTH_ONLY
    vec3 normal;
    if (is_roof) {
        normal = vec3(0.0, 0.0, 1.0);
    } else {
        float py = (float(packed_normal >> 3u) - 4095.0) / 4095.0;
        float px = (1.0 - abs(py)) * ((packed_normal & 4u) != 0u ? -1.0 : 1.0);
        normal = vec3(normalize(vec2(px, py)), 0.0);
    }
#endif

#ifdef TERRAIN
    float ele = a_ground_height.x;
    float z = t > 0.0 ? height + ele : base + ele - (base != 0.0 ? 0.0 : 10.0);
#else
    float ele = 0.0;
    float z = t > 0.0 ? height : base;
#endif

    highp vec2 at = vec2(a_pos);
` + UNIFIED_PLAIN_FINISH_START + `a_ground_height.y` + UNIFIED_PLAIN_FINISH_END + "\n}\n",
	fragment = UNIFIED_PLAIN_FRAGMENT,
}

// Not written after start.
@(private)
glsl_fill_extrusion_unified_es := mln_gfx.glsl_source_es(
	&glsl_fill_extrusion_unified,
	&glsl_fill_extrusion_declarations,
)

// The patterned roofs' and walls' fragment stage.
@(private = "file")
PATTERN_FRAGMENT ::
	`#ifdef GL_ES
precision highp float;
#endif

MLN_LOC(0) in vec4 v_lighting;
#ifdef PARTIAL_TILE
MLN_LOC(8) in highp vec2 v_tile_at;
#endif
MLN_LOC(1) in vec2 v_pos_a;
MLN_LOC(2) in vec2 v_pos_b;

#if !defined(HAS_UNIFORM_u_pattern_from)
MLN_LOC(3) flat in highp vec4 v_pattern_from;
#endif

#if !defined(HAS_UNIFORM_u_pattern_to)
MLN_LOC(4) flat in highp vec4 v_pattern_to;
#endif
#ifdef SHADOWS
#ifndef WALL_OCCLUSION
MLN_LOC(6) in vec4 v_shadow_lighting;
#endif
MLN_LOC(7) in highp vec4 v_shadow_coord;
#endif
` +
	SHADING +
	WALL_OCCLUSION_START +
	"5" +
	WALL_OCCLUSION_END +
	mln_engine.SHADOW_GLSL_SAMPLE +
	`
void main() {
#ifdef SHADOWS
    highp float shadow_weight = props.shadow_params.x * shadow_occluded(v_shadow_coord.xyz, props.shadow_params.y, props.shadow_params.z, v_shadow_coord.w > 0.0, true);
#endif
#ifdef PARTIAL_TILE` +
	TILE_COVERAGE_CLIP_GLSL +
	`
#endif
    highp vec4 pattern_from;
#if defined(HAS_UNIFORM_u_pattern_from)
    pattern_from = MLN_tilePropsVector_pattern_from;
#else
    pattern_from = v_pattern_from;
#endif
    highp vec4 pattern_to;
#if defined(HAS_UNIFORM_u_pattern_to)
    pattern_to = MLN_tilePropsVector_pattern_to;
#else
    pattern_to = v_pattern_to;
#endif

    vec2 pattern_tl_a = pattern_from.xy;
    vec2 pattern_br_a = pattern_from.zw;
    vec2 pattern_tl_b = pattern_to.xy;
    vec2 pattern_br_b = pattern_to.zw;
    vec2 texsize = MLN_tilePropsVector_texsize;

    // A crossfade at 0 or 1 shows one pattern, so skip the other.
    vec4 color1 = vec4(0.0);
    if (props.fade < 1.0) {
        vec2 imagecoord = mod(v_pos_a, 1.0);
        highp vec2 pos = atlas_pos(pattern_tl_a / texsize, (pattern_br_a - pattern_tl_a) / texsize * imagecoord);
        color1 = texture(u_image, pos);
    }
    vec4 color2 = vec4(0.0);
    if (props.fade > 0.0) {
        vec2 imagecoord_b = mod(v_pos_b, 1.0);
        highp vec2 pos2 = atlas_pos(pattern_tl_b / texsize, (pattern_br_b - pattern_tl_b) / texsize * imagecoord_b);
        color2 = texture(u_image, pos2);
    }

    highp vec4 lighting = v_lighting;
#ifdef SHADOWS
#ifdef WALL_OCCLUSION
    lighting.x *= 1.0 - shadow_weight;
#else
    lighting = mix(lighting, v_shadow_lighting, shadow_weight);
#endif
#endif
#ifdef WALL_OCCLUSION
    highp vec3 lit = lit_color(vec3(1.0), lighting.z, lighting.x, lighting.y, wall_occlusion(v_wall_height));
    lighting = vec4(lit, 1.0) * lighting.w;
#endif
    highp vec4 color = mix(color1, color2, props.fade) * lighting;
    fragColor = mln_fog(color, gl_FragCoord.w);
}
`


@(private, rodata)
glsl_fill_extrusion_pattern := mln_gfx.Glsl_Source {
	vertex   = PATTERN_POS + `
invariant gl_Position;

MLN_LOC(0) out vec4 v_lighting;
#ifdef PARTIAL_TILE
MLN_LOC(8) out highp vec2 v_tile_at;
#endif
MLN_LOC(1) out vec2 v_pos_a;
MLN_LOC(2) out vec2 v_pos_b;

#if !defined(HAS_UNIFORM_u_pattern_from)
MLN_LOC(3) flat out highp vec4 v_pattern_from;
#endif

#if !defined(HAS_UNIFORM_u_pattern_to)
MLN_LOC(4) flat out highp vec4 v_pattern_to;
#endif
#ifdef SHADOWS
#ifndef WALL_OCCLUSION
MLN_LOC(6) out vec4 v_shadow_lighting;
#endif
MLN_LOC(7) out highp vec4 v_shadow_coord;
#endif
` + WALL_HEIGHT_START + "5" + WALL_HEIGHT_END + LIGHT_AT + SHADING + mln_engine.SHADOW_GLSL_PROJECT + `
void main() {
    highp float base;
#if defined(HAS_UNIFORM_u_base)
    base = props.base;
#else
    base = row_number(uint(a_feature), MLN_drawableVector_row_layout, 4u, MLN_drawableVector_base_t);
#endif

    highp float height;
#if defined(HAS_UNIFORM_u_height)
    height = max(props.height, base);
#else
    height = max(row_number(uint(a_feature), MLN_drawableVector_row_layout, 8u, MLN_drawableVector_height_t), base);
#endif

    highp float opacity;
#if defined(HAS_UNIFORM_u_opacity)
    opacity = props.opacity;
#else
    opacity = clamp(row_number(uint(a_feature), MLN_drawableVector_row_layout, 12u, MLN_drawableVector_opacity_t), 0.0, 1.0) * props.opacity;
    // An extrusion at 0 draws nothing, so it hides nothing behind it.
    if (opacity <= 0.0) {
        gl_Position = vec4(0.0);
        return;
    }
#endif
` + ROOF_SURFACE + `
    float t = 1.0;
    // Over terrain, the extrusion stands on the ground under its polygon's
    // centroid.
#ifdef TERRAIN
    float ele = a_ground_height;
#else
    float ele = 0.0;
#endif
    float z = top + ele;
#ifdef PARTIAL_TILE
    v_tile_at = (roof_pos - MLN_drawableVector_tile_part.xy) * MLN_drawableVector_tile_part.zw;
#endif
    gl_Position = projectTileFor3D(roof_pos, z);
#ifdef WALL_OCCLUSION
    v_wall_height = 1.0e9;
#endif

    highp vec4 pattern_from;
#if defined(HAS_UNIFORM_u_pattern_from)
    pattern_from = MLN_tilePropsVector_pattern_from;
#else
    pattern_from = row_block(uint(a_feature), MLN_drawableVector_row_layout, 20u);
    v_pattern_from = pattern_from;
#endif

    highp vec4 pattern_to;
#if defined(HAS_UNIFORM_u_pattern_to)
    pattern_to = MLN_tilePropsVector_pattern_to;
#else
    pattern_to = row_block(uint(a_feature), MLN_drawableVector_row_layout, 20u);
    v_pattern_to = pattern_to;
#endif

    vec2 pattern_tl_a = pattern_from.xy;
    vec2 pattern_br_a = pattern_from.zw;
    vec2 pattern_tl_b = pattern_to.xy;
    vec2 pattern_br_b = pattern_to.zw;

    float pixel_ratio_a;
    float pixel_ratio_b;
#if defined(HAS_UNIFORM_u_pattern_pixel_ratio)
    pixel_ratio_a = MLN_tilePropsVector_pixel_ratio_from;
    pixel_ratio_b = MLN_tilePropsVector_pixel_ratio_to;
#else
    pixel_ratio_a = row_block(uint(a_feature), MLN_drawableVector_row_layout, 24u).x;
    pixel_ratio_b = row_block(uint(a_feature), MLN_drawableVector_row_layout, 24u).x;
#endif
    float tileZoomRatio = MLN_drawableVector_tile_ratio;
    float fromScale = props.from_scale;
    float toScale = props.to_scale;

    vec2 display_size_a = (pattern_br_a - pattern_tl_a) / pixel_ratio_a;
    vec2 display_size_b = (pattern_br_b - pattern_tl_b) / pixel_ratio_b;

    vec2 pos = roof_pos; // extrusion top

    float ndotl = clamp(dot(normal, light_at(pos)), 0.0, 1.0);
    highp float peak = max(0.5 + props.light_intensity, 1.0);
    float gradient = 1.0;

    if (normal.z == 0.0) {
        float fMin = mix(0.7, 0.98, 1.0 - props.light_intensity);
        float factor = clamp((t + max(base, 0.0)) * sqrt(max(height, 0.0) / 150.0), fMin, 1.0);
        gradient = (1.0 - props.vertical_gradient) + (props.vertical_gradient * factor);
    }

#ifdef WALL_OCCLUSION
    v_lighting = vec4(ndotl, gradient, peak, opacity);
#else
    v_lighting = vec4(lit_color(vec3(1.0), peak, ndotl, gradient, 1.0), 1.0) * opacity;
#ifdef SHADOWS
    v_shadow_lighting = vec4(lit_color(vec3(1.0), peak, 0.0, gradient, 1.0), 1.0) * opacity;
#endif
#endif
#ifdef SHADOWS
    v_shadow_coord = vec4(
        shadow_coord_3d(
            pos,
            z,
            MLN_drawableVector_shadow_flat,
            props.shadow_flat_z,
            MLN_drawableVector_shadow_globe.xyz,
            props.shadow_globe_row0.xyz,
            props.shadow_globe_row1.xyz,
            props.shadow_globe_row2.xyz
        ),
        ndotl
    );
#endif
    v_pos_a = get_pattern_pos(MLN_drawableVector_pixel_coord_upper, MLN_drawableVector_pixel_coord_lower, fromScale * display_size_a, tileZoomRatio, pos);
    v_pos_b = get_pattern_pos(MLN_drawableVector_pixel_coord_upper, MLN_drawableVector_pixel_coord_lower, toScale * display_size_b, tileZoomRatio, pos);
}
`,
	fragment = PATTERN_FRAGMENT,
}

// Not written after start.
@(private)
glsl_fill_extrusion_pattern_es := mln_gfx.glsl_source_es(
	&glsl_fill_extrusion_pattern,
	&glsl_fill_extrusion_declarations,
)

@(private, rodata)
glsl_fill_extrusion_pattern_instanced := mln_gfx.Glsl_Source {
	vertex   = PATTERN_POS + WALL_NORMAL + `
invariant gl_Position;

MLN_LOC(0) out vec4 v_lighting;
#ifdef PARTIAL_TILE
MLN_LOC(8) out highp vec2 v_tile_at;
#endif
MLN_LOC(1) out vec2 v_pos_a;
MLN_LOC(2) out vec2 v_pos_b;

#if !defined(HAS_UNIFORM_u_pattern_from)
MLN_LOC(3) flat out highp vec4 v_pattern_from;
#endif

#if !defined(HAS_UNIFORM_u_pattern_to)
MLN_LOC(4) flat out highp vec4 v_pattern_to;
#endif
#ifdef SHADOWS
#ifndef WALL_OCCLUSION
MLN_LOC(6) out vec4 v_shadow_lighting;
#endif
MLN_LOC(7) out highp vec4 v_shadow_coord;
#endif
` + WALL_HEIGHT_START + "5" + WALL_HEIGHT_END + LIGHT_AT + SHADING + mln_engine.SHADOW_GLSL_PROJECT + `
void main() {
    vec2 instancePos = vec2(a_outline_pos);
    vec2 instanceDecimalsEd = vec2(a_decimals_ed);

    highp float base;
#if defined(HAS_UNIFORM_u_base)
    base = props.base;
#else
    base = row_number(uint(a_feature), MLN_drawableVector_row_layout, 4u, MLN_drawableVector_base_t);
#endif

    highp float height;
#if defined(HAS_UNIFORM_u_height)
    height = max(props.height, base);
#else
    height = max(row_number(uint(a_feature), MLN_drawableVector_row_layout, 8u, MLN_drawableVector_height_t), base);
#endif

    highp float opacity;
#if defined(HAS_UNIFORM_u_opacity)
    opacity = props.opacity;
#else
    opacity = clamp(row_number(uint(a_feature), MLN_drawableVector_row_layout, 12u, MLN_drawableVector_opacity_t), 0.0, 1.0) * props.opacity;
    // An extrusion at 0 draws nothing, so it hides nothing behind it.
    if (opacity <= 0.0) {
        gl_Position = vec4(0.0);
        return;
    }
#endif
    bool isDiscarded = mod(instanceDecimalsEd.x, 2.0) > 0.0;
    if (isDiscarded) {
        gl_Position = vec4(0.0);
        return;
    }

    vec2 nextInstancePos = vec2(a_next_outline_pos);
    vec2 nextInstanceDecimalsEd = vec2(a_next_decimals_ed);

    vec2 p1 = instancePos;
    vec2 p2 = nextInstancePos;
    vec2 edgevector = normalize(p2 - p1);
    vec2 own = vec2(-edgevector.y, edgevector.x);

    vec2 pos_xy = vec2(a_pos);
    vec3 normal = vec3(pos_xy.x == 0.0 ? wall_normal(uint(a_decimals_ed.x), own) : wall_normal(uint(a_next_decimals_ed.x), own), 0.0);
    float edgedistance = pos_xy.x == 0.0 ? nextInstanceDecimalsEd.y : instanceDecimalsEd.y;
    float t = pos_xy.y;
` + WALL_TOP + `
    // Over terrain, the extrusion stands on the ground under its polygon's
    // centroid, its base 10 m lower where it is at the ground, so that it
    // meets a slope.
#ifdef TERRAIN
    float ele = a_ground_height.x;
    float z = t > 0.0 ? top + ele : base + ele - (base != 0.0 ? 0.0 : 10.0);
#else
    float ele = 0.0;
    float z = t > 0.0 ? top : base;
#endif

    vec2 at = pos_xy.x == 0.0 ? p1 : p2;
#ifdef PARTIAL_TILE
    v_tile_at = (at - MLN_drawableVector_tile_part.xy) * MLN_drawableVector_tile_part.zw;
#endif
    gl_Position = projectTileFor3D(at, z);
#ifdef WALL_OCCLUSION
#ifdef TERRAIN
    v_wall_height = z - (pos_xy.x == 0.0 ? a_ground_height.y : a_ground_height.z);
#else
    v_wall_height = z;
#endif
#endif

    highp vec4 pattern_from;
#if defined(HAS_UNIFORM_u_pattern_from)
    pattern_from = MLN_tilePropsVector_pattern_from;
#else
    pattern_from = row_block(uint(a_feature), MLN_drawableVector_row_layout, 20u);
    v_pattern_from = pattern_from;
#endif

    highp vec4 pattern_to;
#if defined(HAS_UNIFORM_u_pattern_to)
    pattern_to = MLN_tilePropsVector_pattern_to;
#else
    pattern_to = row_block(uint(a_feature), MLN_drawableVector_row_layout, 20u);
    v_pattern_to = pattern_to;
#endif

    vec2 pattern_tl_a = pattern_from.xy;
    vec2 pattern_br_a = pattern_from.zw;
    vec2 pattern_tl_b = pattern_to.xy;
    vec2 pattern_br_b = pattern_to.zw;

    float pixel_ratio_a;
    float pixel_ratio_b;
#if defined(HAS_UNIFORM_u_pattern_pixel_ratio)
    pixel_ratio_a = MLN_tilePropsVector_pixel_ratio_from;
    pixel_ratio_b = MLN_tilePropsVector_pixel_ratio_to;
#else
    pixel_ratio_a = row_block(uint(a_feature), MLN_drawableVector_row_layout, 24u).x;
    pixel_ratio_b = row_block(uint(a_feature), MLN_drawableVector_row_layout, 24u).x;
#endif
    float tileZoomRatio = MLN_drawableVector_tile_ratio;
    float fromScale = props.from_scale;
    float toScale = props.to_scale;

    vec2 display_size_a = (pattern_br_a - pattern_tl_a) / pixel_ratio_a;
    vec2 display_size_b = (pattern_br_b - pattern_tl_b) / pixel_ratio_b;

    vec2 pos = vec2(edgedistance, z * MLN_drawableVector_height_factor); // extrusion side

    float ndotl = clamp(dot(normal, light_at(at)), 0.0, 1.0);
    highp float peak = max(0.5 + props.light_intensity, 1.0);
    float gradient = 1.0;

    if (normal.z == 0.0) {
        float fMin = mix(0.7, 0.98, 1.0 - props.light_intensity);
        float factor = clamp((t + max(base, 0.0)) * sqrt(max(height, 0.0) / 150.0), fMin, 1.0);
        gradient = (1.0 - props.vertical_gradient) + (props.vertical_gradient * factor);
    }

#ifdef WALL_OCCLUSION
    v_lighting = vec4(ndotl, gradient, peak, opacity);
#else
    v_lighting = vec4(lit_color(vec3(1.0), peak, ndotl, gradient, 1.0), 1.0) * opacity;
#ifdef SHADOWS
    v_shadow_lighting = vec4(lit_color(vec3(1.0), peak, 0.0, gradient, 1.0), 1.0) * opacity;
#endif
#endif
#ifdef SHADOWS
    v_shadow_coord = vec4(
        shadow_coord_3d(
            at,
            z,
            MLN_drawableVector_shadow_flat,
            props.shadow_flat_z,
            MLN_drawableVector_shadow_globe.xyz,
            props.shadow_globe_row0.xyz,
            props.shadow_globe_row1.xyz,
            props.shadow_globe_row2.xyz
        ),
        ndotl
    );
#endif
    v_pos_a = get_pattern_pos(MLN_drawableVector_pixel_coord_upper, MLN_drawableVector_pixel_coord_lower, fromScale * display_size_a, tileZoomRatio, pos);
    v_pos_b = get_pattern_pos(MLN_drawableVector_pixel_coord_upper, MLN_drawableVector_pixel_coord_lower, toScale * display_size_b, tileZoomRatio, pos);
}
`,
	fragment = PATTERN_FRAGMENT,
}

// Not written after start.
@(private)
glsl_fill_extrusion_pattern_instanced_es := mln_gfx.glsl_source_es(
	&glsl_fill_extrusion_pattern_instanced,
	&glsl_fill_extrusion_declarations,
)

// The ground's occlusion around the walls: an instance is a wall, as the
// instanced walls', and draws a quad that lies on the ground and reaches
// the ground occlusion's radius past the wall, on both sides and beyond
// both ends. A fragment is as dark as it is near the wall; the resolve
// variant (`OCCLUSION_RESOLVE`) draws the same quads onto the frame, which
// darkens by what the first drew into the layer's target at its pixel.
@(private, rodata)
glsl_fill_extrusion_ground_occlusion := mln_gfx.Glsl_Source {
	vertex   = `
#ifdef PARTIAL_TILE
MLN_LOC(8) out highp vec2 v_tile_at;
#endif
#ifndef OCCLUSION_RESOLVE
MLN_LOC(0) out highp vec2 v_from_wall;
MLN_LOC(1) flat out highp vec2 v_wall;
#endif

void main() {
#ifndef OCCLUSION_RESOLVE
    v_from_wall = vec2(0.0);
    v_wall = vec2(0.0);
#endif

    // An instance that ends a ring has no wall.
    if (mod(float(a_decimals_ed.x), 2.0) > 0.0) {
        gl_Position = vec4(0.0);
        return;
    }

    highp float base;
#if defined(HAS_UNIFORM_u_base)
    base = max(props.base, 0.0);
#else
    base = max(row_number(uint(a_feature), MLN_drawableVector_row_layout, 4u, MLN_drawableVector_base_t), 0.0);
#endif

    highp float height;
#if defined(HAS_UNIFORM_u_height)
    height = max(props.height, 0.0);
#else
    height = max(row_number(uint(a_feature), MLN_drawableVector_row_layout, 8u, MLN_drawableVector_height_t), 0.0);
#endif

    highp float opacity;
#if defined(HAS_UNIFORM_u_opacity)
    opacity = props.opacity;
#else
    opacity = clamp(row_number(uint(a_feature), MLN_drawableVector_row_layout, 12u, MLN_drawableVector_opacity_t), 0.0, 1.0) * props.opacity;
#endif

    // What stands on the ground darkens it: a base in the air fades as the
    // ground does away from a wall, and a wall lower than the radius darkens
    // less.
    highp float radius = MLN_drawableVector_ground_occlusion_radius.x;
    highp float lifted = 1.0 - clamp(base / radius, 0.0, 1.0);
    highp float strength = MLN_drawableVector_ground_occlusion_intensity * opacity * lifted * sqrt(lifted) * clamp((height - base) / radius, 0.0, 1.0);
    if (strength <= 0.0) {
        gl_Position = vec4(0.0);
        return;
    }

    // The quad's corner: x picks the wall's end, y the side of the wall.
    highp vec2 p1 = vec2(a_outline_pos);
    highp vec2 p2 = vec2(a_next_outline_pos);
    highp float span = distance(p1, p2);
    highp vec2 along = span > 0.0 ? (p2 - p1) / span : vec2(1.0, 0.0);
    highp vec2 corner = vec2(a_pos);
    highp float end = corner.x;
    highp float side = 2.0 * corner.y - 1.0;
    highp float reach = MLN_drawableVector_ground_occlusion_radius.y;
    highp vec2 at = mix(p1, p2, end) + (along * (2.0 * end - 1.0) + vec2(-along.y, along.x) * side) * reach;
#ifdef PARTIAL_TILE
    v_tile_at = (at - MLN_drawableVector_tile_part.xy) * MLN_drawableVector_tile_part.zw;
#endif
    gl_Position = projectTileFor3D(at, 0.0);

#ifndef OCCLUSION_RESOLVE
    // Along the wall from its first end and across it, in radii, then the
    // wall's length in radii and how much it darkens the ground at it.
    v_from_wall = vec2(mix(-1.0, span / reach + 1.0, end), side);
    v_wall = vec2(span / reach, strength);
#endif
}
`,
	fragment = `
#ifdef PARTIAL_TILE
MLN_LOC(8) in highp vec2 v_tile_at;
#endif
#ifndef OCCLUSION_RESOLVE
MLN_LOC(0) in highp vec2 v_from_wall;
MLN_LOC(1) flat in highp vec2 v_wall;
#endif

void main() {
#ifdef PARTIAL_TILE` + TILE_COVERAGE_CLIP_GLSL + `
#endif
#ifdef OCCLUSION_RESOLVE
    // The target's texel at the fragment's pixel.
    highp float occluded = texture(u_ground_occlusion, gl_FragCoord.xy / paintParams.world_size).r;
    fragColor = vec4(0.0, 0.0, 0.0, occluded);
#else
    // The distance to the wall, in radii.
    highp float beyond = max(max(-v_from_wall.x, v_from_wall.x - v_wall.x), 0.0);
    highp float nearness = max(1.0 - length(vec2(beyond, v_from_wall.y)), 0.0);
    fragColor = vec4(v_wall.y * nearness * sqrt(nearness));
#endif
}
`,
}

// Not written after start.
@(private)
glsl_fill_extrusion_ground_occlusion_es := mln_gfx.glsl_source_es(
	&glsl_fill_extrusion_ground_occlusion,
	&glsl_fill_extrusion_declarations,
)
