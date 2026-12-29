package mln_engine

// The WGSL of the terrain's programs, and the snippets of the ground that
// other programs include.

import mln_gfx "mln:gfx"

TERRAIN_WGSL_GROUND_HEIGHT ::
	`
// The height in meters of the DEM's bordered texel at ` +
	"`" +
	`texel` +
	"`" +
	`, clamped to
// the texture, decoded by ` +
	"`" +
	`terrain` +
	"`" +
	`.
fn ground_texel_height(texel: vec2<i32>) -> f32 {
    let last = vec2<i32>(textureDimensions(ground_dem)) - 1;
    let rgb = round(textureLoad(ground_dem, clamp(texel, vec2<i32>(0), last), 0).rgb * 255.0);
    let unpack = terrain.unpack;
    return (rgb.r * unpack.x + rgb.g * unpack.y + rgb.b * unpack.z + unpack.w) * terrain.unpack_scale;
}

// The height in meters, exaggerated, at ` +
	"`" +
	`pos` +
	"`" +
	` in tile units of a tile that
// reads its DEM at ` +
	"`" +
	`dem_coords` +
	"`" +
	`: the DEM uv's scale and offset, then the
// DEM's width in pixels, 0 for flat ground.
fn ground_height(pos: vec2<f32>, dem_coords: vec4<f32>) -> f32 {
    let dim = dem_coords.w;
    if (dim == 0.0) {
        return 0.0;
    }
    let coord = (pos / 8192.0 * dem_coords.x + dem_coords.yz) * dim + 1.5;
    let first = floor(coord);
    let f = coord - first;
    let texel = vec2<i32>(first);
    let tl = ground_texel_height(texel);
    let tr = ground_texel_height(texel + vec2<i32>(1, 0));
    let bl = ground_texel_height(texel + vec2<i32>(0, 1));
    let br = ground_texel_height(texel + vec2<i32>(1, 1));
    let top = tl * (1.0 - f.x) + tr * f.x;
    let bottom = bl * (1.0 - f.x) + br * f.x;
    return (top * (1.0 - f.y) + bottom * f.y) * terrain.exaggeration;
}
`

// The surface's and the probe's prelude: the height rule, which the
// terrain's uniform block decodes, and the height of the surface's
// vertices.
TERRAIN_WGSL_PRELUDE ::
	TERRAIN_WGSL_GROUND_HEIGHT +
	`
// The height of the surface's vertex at ` +
	"`" +
	`pos` +
	"`" +
	`, in tile units of a tile that
// reads its DEM at ` +
	"`" +
	`dem_coords` +
	"`" +
	`: the ground's, or sea level at a pole.
fn surface_height(pos: vec2<f32>, dem_coords: vec4<f32>) -> f32 {
    if (pos.y < GLOBE_POLE_NORTH_Y || pos.y > GLOBE_POLE_SOUTH_Y) {
        return 0.0;
    }
    return ground_height(pos, dem_coords);
}
`

// The WGSL that draws the terrain's surface. Plain drapes pass two empty
// strings; else `DEFS` are the fragment stage's helpers, and `SHADE` computes
// `shaded` from `color`, `in.tile_pos` and `in.cap`.
terrain_wgsl_surface :: proc "contextless" ($DEFS, $SHADE: string) -> ^mln_gfx.Wgsl_Source {
	@(static, rodata)
	source := mln_gfx.Wgsl_Source {
		vertex   = SHADOW_WGSL_PROJECT + `
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    // Where in the drape texture, its north-west corner at 0 and its rows from
    // the north, as they are drawn.
    @location(0) drape_pos: vec2<f32>,
    // The position within the tile itself, 0 to 1 from its top left
    // corner, for custom surface shading.
    @location(1) tile_pos: vec2<f32>,
    // Past 0 on a cap to a pole, whose vertex at the pole has 1.
    @location(2) cap: f32,
#ifdef SHADOWS
    @location(3) shadow_coord: vec3<f32>,
#endif
};

@vertex
fn main(in: VertexInput) -> VertexOutput {
    let drawable = drawableVector[globalIndex.value];
    let projection = projectionVector[globalIndex.value];
    let pos = vec2<f32>(in.pos.xy);
    let skirt = f32(in.pos.z);
    let height = surface_height(pos, drawable.dem_coords);
    let elev = height - skirt * terrain.skirt_length;
    let tile_pos = clamp(pos / 8192.0, vec2<f32>(0.0), vec2<f32>(1.0));
    var out: VertexOutput;
    out.position = projectTileFor3D(pos, elev, projection);
    out.drape_pos = tile_pos * drawable.drape_coords.x + drawable.drape_coords.yz;
    out.tile_pos = tile_pos;
    out.cap = select(0.0, 1.0, pos.y < GLOBE_POLE_NORTH_Y || pos.y > GLOBE_POLE_SOUTH_Y);
#ifdef SHADOWS
    out.shadow_coord = shadow_coord_3d(
        pos,
        elev,
        drawable.shadow_flat,
        terrain.shadow_flat_z,
        drawable.shadow_globe.xyz,
        terrain.shadow_globe_row0.xyz,
        terrain.shadow_globe_row1.xyz,
        terrain.shadow_globe_row2.xyz,
        projection,
    );
#endif
    return out;
}
`,
		fragment = DEFS + SHADOW_WGSL_SAMPLE + `
struct FragmentInput {
    @builtin(position) position: vec4<f32>,
    @location(0) drape_pos: vec2<f32>,
    @location(1) tile_pos: vec2<f32>,
    @location(2) cap: f32,
#ifdef SHADOWS
    @location(3) shadow_coord: vec3<f32>,
#endif
};

@fragment
fn main(in: FragmentInput) -> @location(0) vec4<f32> {
    let color = textureSample(drape, drape_sampler, in.drape_pos);
    var shaded = color;
` + SHADE + `
#ifdef SHADOWS
    let occluded = shadow_occluded(in.shadow_coord, terrain.shadow_params.y);
    let shadow_factor = 1.0 - terrain.shadow_params.x * occluded;
    shaded = vec4<f32>(shaded.rgb * shadow_factor, shaded.a);
#endif
    return mln_fog(shaded, in.position.w);
}
`,
		prelude  = TERRAIN_WGSL_PRELUDE,
	}
	return &source
}

// The ground's depth: the surface's grid, raised and projected as
// `TERRAIN` does, writing each pixel's eye distance, an `f32`'s bits,
// least significant byte first, as the texel's channels.
@(private, rodata)
wgsl_terrain_depth := mln_gfx.Wgsl_Source {
	vertex   = `
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    // The eye distance, which interpolates exactly across a triangle.
    @location(0) distance: f32,
};

@vertex
fn main(in: VertexInput) -> VertexOutput {
    let drawable = drawableVector[globalIndex.value];
    let projection = projectionVector[globalIndex.value];
    let pos = vec2<f32>(in.pos.xy);
    let skirt = f32(in.pos.z);
    let height = surface_height(pos, drawable.dem_coords);
    var out: VertexOutput;
    out.position = projectTileFor3D(pos, height - skirt * terrain.skirt_length, projection);
    out.distance = out.position.w;
    return out;
}
`,
	fragment = `
@fragment
fn main(@location(0) distance: f32) -> @location(0) vec4<f32> {
    let bits = bitcast<u32>(distance);
    let bytes = vec4<u32>(bits, bits >> 8u, bits >> 16u, bits >> 24u) & vec4<u32>(255u);
    return vec4<f32>(bytes) / 255.0;
}
`,
	prelude  = TERRAIN_WGSL_PRELUDE,
}
