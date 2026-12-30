package mln_plugin_sdk

import "core:math"
import "core:strings"
import "mln:support"

// Straight (non-premultiplied) extended-sRGB RGBA color.
Color :: struct {
	r: f32,
	g: f32,
	b: f32,
	a: f32,
}

COLOR_BLACK :: Color{0.0, 0.0, 0.0, 1.0}
COLOR_WHITE :: Color{1.0, 1.0, 1.0, 1.0}
COLOR_TRANSPARENT :: Color{0.0, 0.0, 0.0, 0.0}
// Sentinel representing an absent color (for example, the per-entry
// fallback of an optional color map property).
COLOR_NONE :: Color{min(f32), 0.0, 0.0, 0.0}

// Returns `true` when this color is `COLOR_NONE`.
@(require_results)
color_is_none :: proc(color: Color) -> bool {
	return color.r == min(f32)
}

// Converts this straight extended-sRGB color into clipped premultiplied
// sRGB `[r*a, g*a, b*a, a]`.
@(require_results)
color_to_premultiplied :: proc(color: Color) -> [4]f32 {
	r := support.clamp_nan(color.r, 0.0, 1.0)
	g := support.clamp_nan(color.g, 0.0, 1.0)
	b := support.clamp_nan(color.b, 0.0, 1.0)
	return {r * color.a, g * color.a, b * color.a, color.a}
}

// Geographic coordinate in WGS84 degrees.
Lat_Lng :: struct {
	latitude:  f64,
	longitude: f64,
}

// Sentinel representing an unconvertible or missing coordinate.
LAT_LNG_INVALID :: Lat_Lng{F64_NAN, F64_NAN}

// The quiet NaN without a payload, which `math.QNAN_F64` is not.
@(private)
F64_NAN :: f64(0h7FF8_0000_0000_0000)

// Returns `true` when both `latitude` and `longitude` are finite.
@(require_results)
lat_lng_is_finite :: proc(ll: Lat_Lng) -> bool {
	return support.is_finite(ll.latitude) && support.is_finite(ll.longitude)
}

// Wraps longitude into `[-180, 180]`, as `mln_style.lat_lng_wrapped` does.
@(require_results)
lat_lng_wrapped :: proc(ll: Lat_Lng) -> Lat_Lng {
	v := ll.longitude
	if -180.0 <= v && v < 180.0 {
		return ll
	}
	if v == 180.0 {
		return {ll.latitude, -180.0}
	}
	w := -180.0 + math.mod(v + 180.0, 360.0)
	return {ll.latitude, w + 360.0 if v < -180.0 else w}
}

// Geographic bounding box.
Lat_Lng_Bounds :: struct {
	southwest: Lat_Lng,
	northeast: Lat_Lng,
}

// Screen-space coordinate in logical pixels from top-left.
Screen_Point :: [2]f64

// Coordinate extent of one tile along each axis (`[0, TILE_EXTENT]`).
TILE_EXTENT :: i32(8192)

// Canonical tile coordinate (`z`, `x`, `y`).
Canonical_Tile_Id :: struct {
	z: u32,
	x: u32,
	y: u32,
}

// Overscaled and wrapped tile coordinate.
Tile_Id :: struct {
	overscaled_z: u32,
	wrap:         i32,
	canonical_z:  u32,
	canonical_x:  u32,
	canonical_y:  u32,
}

@(require_results)
tile_id_canonical :: proc(id: Tile_Id) -> Canonical_Tile_Id {
	return {z = id.canonical_z, x = id.canonical_x, y = id.canonical_y}
}

@(require_results)
tile_id_from_canonical :: proc(z, x, y: u32) -> Tile_Id {
	return {overscaled_z = z, wrap = 0, canonical_z = z, canonical_x = x, canonical_y = y}
}

@(require_results)
tile_id_with_wrap :: proc(wrap: i32, canonical: Canonical_Tile_Id) -> Tile_Id {
	return {
		overscaled_z = canonical.z,
		wrap = wrap,
		canonical_z = canonical.z,
		canonical_x = canonical.x,
		canonical_y = canonical.y,
	}
}

@(require_results)
tile_id_unwrapped :: proc(wrap: i32, z, x, y: u32) -> Tile_Id {
	return {overscaled_z = z, wrap = wrap, canonical_z = z, canonical_x = x, canonical_y = y}
}

// Converts a logical pixel distance into tile coordinate units at `zoom`.
@(require_results)
tile_id_pixels_to_tile_units :: proc(id: Tile_Id, pixels, zoom: f32) -> f32 {
	return pixels * (f32(TILE_EXTENT) / (512.0 * math.pow(f32(2.0), zoom - f32(id.canonical_z))))
}

// Where a frame draws a tile: `wrap` is the copy of the world it is drawn in.
//
// Get it from `tile_draw_id`. It can differ from `tile_id`, because terrain may
// draw a tile in another copy of the world. A layer that chooses for itself where
// to draw converts a `Tile_Id`.
Draw_Tile_Id :: distinct Tile_Id

// A tile geometry's vertex stream: the `index`-th stream added with
// `tile_geometry_builder_add_vertices`.
Vertex_Stream_Id :: distinct u32

// A tile geometry's index stream: the `index`-th stream added with
// `tile_geometry_builder_add_indexes`.
Index_Stream_Id :: distinct u32

// One indexed draw call range within a mesh.
Draw_Range :: struct {
	first_index:    u32,
	index_count:    u32,
	base_vertex:    i32,
	first_instance: u32,
	instance_count: u32,
}
#assert(size_of(Draw_Range) == 20)
#assert(offset_of(Draw_Range, index_count) == 4)
#assert(offset_of(Draw_Range, base_vertex) == 8)
#assert(offset_of(Draw_Range, first_instance) == 12)
#assert(offset_of(Draw_Range, instance_count) == 16)

@(require_results)
draw_range_indexes :: proc(index_count: u32) -> Draw_Range {
	return {index_count = index_count, instance_count = 1}
}

// Per-draw tile projection uniform block.
Projection_Ubo :: struct {
	matrix_:               [16]f32 `debug:"matrix"`,
	fallback_matrix:       [16]f32,
	tile_mercator_coords:  [4]f32,
	clipping_plane:        [4]f32,
	projection_transition: f32,
	depth_offset:          f32,
	translate:             [2]f32,
	anchor:                [4]f32,
	anchor_angles:         [4]f32,
}
#assert(size_of(Projection_Ubo) == 208)
#assert(offset_of(Projection_Ubo, fallback_matrix) == 64)
#assert(offset_of(Projection_Ubo, tile_mercator_coords) == 128)
#assert(offset_of(Projection_Ubo, clipping_plane) == 144)
#assert(offset_of(Projection_Ubo, projection_transition) == 160)
#assert(offset_of(Projection_Ubo, depth_offset) == 164)
#assert(offset_of(Projection_Ubo, translate) == 168)
#assert(offset_of(Projection_Ubo, anchor) == 176)
#assert(offset_of(Projection_Ubo, anchor_angles) == 192)

// What input data drives a plugin layer's per-frame preparation.
Layer_Input :: enum {
	// No source tiles; `prepare` renders against the frame and camera view.
	Frame,
	// No source tiles; `update` receives viewport tiles and picks tiles for `prepare`.
	Viewport_Tiles,
	// Vector/GeoJSON geometry source tiles; tile workers run `build_tile_geometry`.
	Geometry_Tiles,
	// Vector/GeoJSON geometry source whose raw tile data feeds a
	// `Feature_Transform`; the layer itself builds no buckets and draws nothing.
	Geometry_Data,
	// Decoded RGBA raster source tiles.
	Raster_Tiles,
	// Elevation DEM source tiles.
	Raster_Dem_Tiles,
	// The tiles of a source of any type, without their data: the layer
	// draws over the tiles its source renders.
	Source_Tiles,
}

// A shape that a frame's placement tested for a label or an icon
// (`frame_collision_shapes`).
Collision_Shape :: struct {
	kind:   Collision_Shape_Kind,
	// Whether the label or icon placed. One that collided, or that hides
	// for another reason, such as a part it waits for, didn't.
	placed: bool,
}

// The geometry of a `Collision_Shape`, in logical pixels from the view's
// top-left corner.
Collision_Shape_Kind :: union #no_nil {
	Collision_Shape_Kind_Box,
	Collision_Shape_Kind_Circle,
}
// An axis-aligned box, from its `min` corner to its `max` corner.
Collision_Shape_Kind_Box :: struct {
	min: [2]f32,
	max: [2]f32,
}
// A circle, which a line label's glyphs collide as.
Collision_Shape_Kind_Circle :: struct {
	center: [2]f32,
	radius: f32,
}

// Graphics backend active for a render session.
Render_Backend :: enum {
	Metal,
	Vulkan,
	Open_Gl,
	Web_Gpu,
	D3d12,
}

// When in a frame the renderer lends raw backend GPU commands to a layer.
Lend_At :: enum {
	// Outside the map's render pass, before passes begin (prerender).
	Before_Passes,
	// Inside the map's translucent render pass, at the layer's place.
	Pass,
}

// How the GPU work waited on by `after_gpu_push` ended.
Gpu_End :: enum {
	// The GPU finished the renderer's work; GPU objects can be destroyed.
	Completed,
	// The renderer's graphics objects were lost; forget GPU objects without destroying them.
	Context_Lost,
}

// Map rendering mode.
Map_Mode :: enum {
	Continuous,
	Static,
	Tile,
}

// Active projection variant for shader compilation.
Projection_Variant :: enum {
	Mercator,
	Globe,
	Mercator_Standing,
	Globe_Standing,
}

// Translate anchor or pitch alignment frame of reference.
Alignment :: enum {
	Map,
	Viewport,
}

// Vector tile feature geometry type.
Feature_Type :: enum {
	Unknown,
	Point,
	Line_String,
	Polygon,
}

// Stable identifier of a vector tile or GeoJSON feature (after applying any
// source `promoteId`). A value tree: its string is owned by the allocator
// `feature_id_clone` and `feature_id_destroy` take.
Feature_Id :: union #no_nil {
	u64,
	i64,
	string,
}

// Returns memory from `allocator`; free with `feature_id_destroy`.
feature_id_clone :: proc(id: ^Feature_Id, allocator := context.allocator) -> Feature_Id {
	if text, ok := id.(string); ok {
		return strings.clone(text, allocator)
	}
	return id^
}

// Frees `id`'s string, which was built from `allocator`.
feature_id_destroy :: proc(id: ^Feature_Id, allocator := context.allocator) {
	if text, ok := id.(string); ok {
		delete(text, allocator)
	}
	id^ = {}
}

feature_id_equal :: proc(a, b: ^Feature_Id) -> bool {
	return a^ == b^
}

// Hashes the variant's index, then its payload.
feature_id_hash :: proc(id: ^Feature_Id, h: ^support.Hasher) {
	switch v in id {
	case u64:
		support.hasher_write_u64(h, 0)
		support.hasher_write_u64(h, v)
	case i64:
		support.hasher_write_u64(h, 1)
		support.hasher_write_u64(h, u64(v))
	case string:
		support.hasher_write_u64(h, 2)
		support.hasher_write_string(h, v)
	}
}

// Metadata of a CPU-side style image stored in the map's image store.
Style_Image_Info :: struct {
	width:       u32,
	height:      u32,
	pixel_ratio: f32,
	sdf:         bool,
}

// Pixel dimensions and channel precision of a declared shared render target.
Shared_Target_Info :: struct {
	width:        u32,
	height:       u32,
	channel_type: Texture_Channel_Type,
}

// One render pass of a frame.
Render_Pass :: enum {
	Opaque,
	Translucent,
}

// A set of render passes. Its bits cross the plugin ABI.
Render_Passes :: distinct bit_set[Render_Pass;u32]

RENDER_PASSES_ALL :: Render_Passes{.Opaque, .Translucent}

// The set with these bits, unless a bit names no pass.
@(require_results)
render_passes_from_bits :: proc(bits_: u32) -> (passes: Render_Passes, ok: bool) {
	return transmute(Render_Passes)bits_, bits_ &~ transmute(u32)RENDER_PASSES_ALL == 0
}

// What of a tile's vertex data changed.
Tile_Change :: enum {
	// The paint values that read feature state.
	Paint,
	// The opacities that placement sets.
	Opacity,
	// The positions that placement moves.
	Dynamic,
	// The order of the triangles.
	Sort,
}

// The changes of a tile that `prepare_cx_take_tile_changes` reports. Its bits
// cross the plugin ABI.
Tile_Changes :: distinct bit_set[Tile_Change;u32]

TILE_CHANGES_ALL :: Tile_Changes{.Paint, .Opacity, .Dynamic, .Sort}

// The set with these bits, unless a bit names no change.
@(require_results)
tile_changes_from_bits :: proc(bits_: u32) -> (changes: Tile_Changes, ok: bool) {
	return transmute(Tile_Changes)bits_, bits_ &~ transmute(u32)TILE_CHANGES_ALL == 0
}

// Order in which tiles are passed to a layer's prepare callback.
Tile_Order :: enum {
	By_Id,
	By_Y,
}

// How a plugin layer interacts with 3D terrain.
Terrain_Mode :: enum {
	Flat,
	Stands,
	Stands_Hiding_Behind_Ground,
	Drapes,
}

// Which of the frame's projection matrices projects a tile's geometry.
Tile_Matrix :: enum {
	// The frame's standard projection matrix.
	Main,
	// The matrix whose near plane is further out, for the depth precision of
	// 3D layers.
	Near_Clipped,
	// The matrix that aligns the tile to whole pixels, for crisp images while
	// the camera stands still.
	Pixel_Aligned,
}

// Tile transform parameters for `frame_tile_projection`.
Tile_Transform :: struct {
	translate:        [2]f32,
	translate_anchor: Alignment,
	matrix_:          Tile_Matrix `debug:"matrix"`,
	// Applies backend `[0, 1]` clip-Z remapping on OpenGL so 3D volume layers
	// match built-in 3D depth values.
	volume_depth:     bool,
	// Optional clip-space depth bias (`z + depth_setback * w`), e.g. for
	// translucent depth pre-passes.
	depth_setback:    f32,
}

// Reference frame of the style's directional light.
Light_Anchor :: enum {
	Map,
	Viewport,
}

// Ambient light added to the directional light on lit surfaces.
Ambient_Light :: struct {
	color:     Color,
	intensity: f32,
}

// Snapshot of the style's evaluated light.
Light_Info :: struct {
	anchor:    Light_Anchor,
	// Cartesian direction vector in `anchor`'s space (valid across light transitions).
	position:  [3]f32,
	color:     Color,
	intensity: f32,
	// Present when the style sets either ambient property. Missing color
	// defaults to `color` and missing intensity to `1 - intensity`.
	ambient:   Maybe(Ambient_Light),
}

// The light of a style that sets none.
LIGHT_INFO_DEFAULT :: Light_Info {
	anchor    = .Viewport,
	position  = {0.0, 0.0, 1.0},
	color     = COLOR_WHITE,
	intensity = 0.5,
}

// Per-frame scalar parameters for directional shadow mapping.
Shadow_Params :: struct {
	// Effective shadow intensity in `[0, 1]`, faded near the horizon.
	intensity:        f32,
	// Ground darkening factor matching a bright horizontal roof's directional share.
	ground_darkening: f32,
	// Receiver normal-offset bias in meters.
	normal_bias_m:    f32,
	// Constant receiver depth bias in `[0, 1]` shadow-map depth units.
	depth_bias:       f32,
	// Additional receiver depth bias scaled by `1 - N·L`.
	slope_bias:       f32,
	// Reciprocal of the shadow map resolution (`1.0 / map_size`).
	texel_size:       f32,
}

// Packed `[intensity, normal_bias_m, depth_bias, slope_bias]` for shader UBOs.
@(require_results)
shadow_params_packed :: proc(p: ^Shadow_Params) -> [4]f32 {
	return {p.intensity, p.normal_bias_m, p.depth_bias, p.slope_bias}
}

// Per-frame affine shadow receiver transform shared by all tiles of a frame.
//
// Paired with `Shadow_Tile_Receiver`:
// - Flat Mercator: `u = flat.x + pos.x * flat.z + flat_z.x * elev`,
//   `v = flat.y + pos.y * flat.w + flat_z.y * elev`,
//   `depth = flat_z.w + flat_z.z * elev`.
// - Globe: `coord = globe.xyz + vec3(dot(globe_rows[0].xyz, offset), dot(globe_rows[1].xyz, offset), dot(globe_rows[2].xyz, offset))`.
Shadow_Frame_Receiver :: struct {
	// `[shear_u, shear_v, z_scale, z_offset]` for flat Mercator elevation terms.
	flat_z:     [4]f32,
	// Rows 0..2 of the globe shadow linear 3×3 transform (`w = 0`).
	globe_rows: [3][4]f32,
}

// Per-tile affine shadow receiver coordinates (`32` bytes total), paired with
// `Shadow_Frame_Receiver`.
Shadow_Tile_Receiver :: struct {
	// `[u_offset, v_offset, u_scale, v_scale]` for flat Mercator tile coordinates.
	flat:  [4]f32,
	// `[origin_u, origin_v, origin_z, 0.0]` for globe anchor-relative offsets.
	globe: [4]f32,
}

// How a placing layer's collision shapes overlap shapes placed before them.
Overlap_Mode :: enum {
	// Collides with every previously placed shape in the collision group.
	Never,
	// Collides with none (always places unless occluded or outside grid).
	Always,
	// Collides only with shapes placed with `.Never`.
	Cooperative,
}

// One declarative collision item emitted during `build_tile_geometry` for
// layers with `Layer_Desc.participates_in_placement`.
Collision_Item :: struct {
	// Tile-coordinate anchor `[x, y]` in `[0, TILE_EXTENT]`.
	anchor:         [2]f32,
	// Optional elevation offset above sea level / terrain in meters.
	elevation:      f32,
	// Base screen-space collision box `[x1, y1, x2, y2]` in logical pixels
	// around the projected anchor (before `box_scale` and perspective/map scaling).
	base_box_px:    [4]f32,
	// Per-item sort key (ascending placement priority; NaN sorts last).
	sort_key:       f32,
	// Items with the same key in one layer and world copy place at most
	// once across tiles; `0` places the item on its own.
	cross_tile_key: u64,
	// Index of the source tile feature this item represents (for
	// `query_rendered_features`).
	feature_index:  u32,
}

// Per-frame placement parameters returned by `Layer_Instance_Type.evaluate`
// for layers with `Layer_Desc.participates_in_placement`.
Placement_Params :: struct {
	overlap:          Overlap_Mode,
	ignore_placement: bool,
	pitch_with_map:   bool,
	rotate_with_map:  bool,
	translate_px:     [2]f32,
	translate_anchor: Alignment,
	box_scale:        f32,
}

PLACEMENT_PARAMS_DEFAULT :: Placement_Params {
	overlap          = .Never,
	translate_px     = {0.0, 0.0},
	translate_anchor = .Map,
	box_scale        = 1.0,
}

// Per-collision-item placement result read from `tile_placement_states`.
Placement_Item_State :: struct {
	// Opacity in `[0.0, 1.0]` as of the last placement commit.
	opacity: f32,
	// Whether the item is currently placed (fading toward `1.0` if true, `0.0` if false).
	placed:  bool,
}
#assert(size_of(Placement_Item_State) == 8)
#assert(offset_of(Placement_Item_State, placed) == 4)

// Snapshot of frame-level parameters: sizes in the pixels of the target that is
// drawn into, and `pixel_ratio` of them to a logical pixel, in a terrain drape too.
Frame_Info :: struct {
	width:                       u32,
	height:                      u32,
	pixel_ratio:                 f32,
	pixel_scale:                 f64,
	pixels_to_gl_units:          [2]f32,
	camera_moving:               bool,
	terrain:                     bool,
	composites_with_frame_depth: bool,
	drape_lit:                   bool,
	has_ground:                  bool,
	time_point_ns:               Maybe(i64),
	// Fade progress since the last placement commit (`[0.0, 1.0]`, `1.0` in
	// still modes and drapes).
	placement_fade:              f32,
}

// Snapshot of camera view parameters (sizes in logical pixels, angles in radians).
View_Info :: struct {
	width:                     u32,
	height:                    u32,
	zoom:                      f64,
	integer_zoom:              u8,
	angle_rad:                 f64,
	pitch_rad:                 f64,
	camera_to_center_distance: f64,
	is_globe:                  bool,
	world_wraps:               bool,
	center:                    Lat_Lng,
	roll_rad:                  f64,
	fov_rad:                   f64,
}

// How horizontal lengths on the ground map to a tile's units at a point of
// it, in the map's projection, with x right and y down: what a meter east and
// a meter north span there.
//
// In a projection that doesn't keep shapes, east and north can differ in
// length and needn't be perpendicular; on Web Mercator they are both the
// scale at the point's latitude, pointing right and up. Orientation-preserving
// projections keep `east.x * north.y - east.y * north.x < 0` in y-down tile
// coordinates.
Ground_Frame :: struct {
	// The tile-unit vector that a meter east spans.
	east:  [2]f32,
	// The tile-unit vector that a meter north spans.
	north: [2]f32,
}

// Result of projecting a tile point through the active projection.
Projected_Point :: struct {
	clip_x:                      f64,
	clip_y:                      f64,
	signed_distance_from_camera: f64,
	occluded:                    bool,
}

// Color blend mode preset for a mesh.
Color_Mode :: enum {
	Alpha_Blended,
	// Composite premultiplied source pixels behind the destination.
	Destination_Over,
	Unblended,
	Additive,
	Disabled,
}

// Face culling configuration for a mesh.
Cull_Face_Mode :: struct {
	enabled: bool,
	side:    Cull_Face_Side,
	winding: Cull_Face_Winding,
}

Cull_Face_Side :: enum {
	Back,
	Front,
	Front_And_Back,
}

Cull_Face_Winding :: enum {
	Ccw,
	Cw,
}

CULL_FACE_MODE_DISABLED :: Cull_Face_Mode {
	side    = .Back,
	winding = .Ccw,
}

// Primitive draw mode for a mesh.
Draw_Mode :: union #no_nil {
	Draw_Mode_Triangles,
	Draw_Mode_Triangle_Strip,
	Draw_Mode_Triangle_Fan,
	Draw_Mode_Lines,
	Draw_Mode_Line_Loop,
	Draw_Mode_Line_Strip,
	Draw_Mode_Points,
}
Draw_Mode_Triangles :: struct {}
Draw_Mode_Triangle_Strip :: struct {}
Draw_Mode_Triangle_Fan :: struct {}
Draw_Mode_Lines :: distinct f32
Draw_Mode_Line_Loop :: distinct f32
Draw_Mode_Line_Strip :: distinct f32
Draw_Mode_Points :: distinct f32

// One of the depth steps a 2D layer owns; a lower one draws beneath a higher
// one.
Sub_Layer :: enum {
	L0,
	L1,
	L2,
}

// Depth testing mode for a draw call.
Depth_Mode :: union #no_nil {
	Depth_Mode_Layer,
	Depth_Mode_Off,
	Depth_Mode_Volume,
}
Depth_Mode_Layer :: struct {
	sub_layer: Sub_Layer,
	write:     bool,
}
Depth_Mode_Off :: struct {}
Depth_Mode_Volume :: struct {
	write: bool,
}

// Per-draw submission options.
Draw_Options :: struct {
	order:  i64,
	opaque: bool,
	depth:  Depth_Mode,
	clip:   bool,
}

// Texture texel format.
Texture_Format :: enum {
	Rgba8_Unorm,
	R8_Unorm,
	R16_Float,
	R32_Float,
	Rgba16_Float,
	Rgba32_Float,
}

// Render target color channel type.
Texture_Channel_Type :: enum {
	Unsigned_Byte,
	Half_Float,
	Float,
}

// Texture sampler filter mode.
Texture_Filter :: enum {
	Nearest,
	Linear,
}

// Texture sampler wrap mode.
Texture_Wrap :: enum {
	Clamp,
	Repeat,
}

// Texture sampler configuration.
Sampler_State :: struct {
	filter:         Texture_Filter,
	wrap_u:         Texture_Wrap,
	wrap_v:         Texture_Wrap,
	max_anisotropy: u8,
	mipmapped:      bool,
}

SAMPLER_STATE_DEFAULT :: Sampler_State {
	filter = .Linear,
}

// Whether a plugin source counts tile rows from the north (XYZ) or south (TMS).
Tile_Scheme :: enum {
	Xyz,
	Tms,
}

// Cache timestamps for a delivered plugin source tile.
Tile_Times :: struct {
	modified_unix_ms: Maybe(i64),
	expires_unix_ms:  Maybe(i64),
}

// Tile urgency reported to plugin sources.
Tile_Necessity :: enum {
	Required,
	Optional,
}

// Elevation encoding for `Raster_Dem` plugin sources.
Raster_Encoding :: enum {
	Mapbox,
	Terrarium,
}

// Raw backend GPU lending types (`draws_lend` / `Layer_Instance_Type.lend`)

// Frame camera, projection, and attachment dimensions during a lent GPU callback.
Lend_Frame :: struct {
	center:                 Lat_Lng,
	zoom:                   f64,
	bearing_deg:            f64,
	pitch_deg:              f64,
	projection_matrix:      [4][4]f64,
	clip_depth_zero_to_one: bool,
	near_distance:          f64,
	far_distance:           f64,
	far_depth:              f64,
	globe:                  bool,
	width:                  u32,
	height:                 u32,
}

// Vulkan device/queue handles exposed to a lent GPU callback.
Vulkan_Context_Descriptor :: struct {
	instance:                    rawptr,
	physical_device:             rawptr,
	device:                      rawptr,
	graphics_queue:              rawptr,
	graphics_queue_family_index: u32,
	get_instance_proc_addr:      rawptr,
	get_device_proc_addr:        rawptr,
}

// Metal encoder lent before passes begin.
Metal_Encoder :: struct {
	// The `MTLCommandBuffer`. Borrowed: valid until the lend callback returns.
	command_buffer: rawptr,
}

// Vulkan command buffer lent before passes begin.
Vulkan_Encoder :: struct {
	context_:       Vulkan_Context_Descriptor `debug:"context"`,
	command_buffer: rawptr,
}

// OpenGL or WebGL2 context lent before passes begin.
Open_Gl_Encoder :: struct {
	// On the web, the session's `WebGL2RenderingContext` object ID; `0` on native platforms.
	web_context: u32,
}

// WebGPU device and command encoder object IDs lent before passes begin.
Web_Gpu_Encoder :: struct {
	device:  u32,
	encoder: u32,
}

// Direct3D 12 device and command list lent before passes begin.
D3d12_Encoder :: struct {
	device:       rawptr,
	command_list: rawptr,
}

// Metal render pass lent at a layer's place.
Metal_Pass :: struct {
	// The `MTLRenderCommandEncoder`. Borrowed: valid until the lend callback returns.
	encoder:        rawptr,
	// The `MTLCommandBuffer`. Borrowed: valid until the lend callback returns.
	command_buffer: rawptr,
	color_format:   u64,
	depth_format:   u64,
	stencil_format: u64,
	sample_count:   u32,
}

// Vulkan render pass lent at a layer's place.
Vulkan_Pass :: struct {
	context_:             Vulkan_Context_Descriptor `debug:"context"`,
	command_buffer:       rawptr,
	render_pass:          u64,
	subpass:              u32,
	sample_count:         u32,
	color_format:         u32,
	depth_stencil_format: u32,
}

// OpenGL or WebGL2 framebuffer lent at a layer's place.
Open_Gl_Pass :: struct {
	// On native platforms, the framebuffer name (`0` for the default framebuffer); always `0` on the web.
	framebuffer:     u32,
	// On the web, the session's `WebGL2RenderingContext` object ID; `0` on native platforms.
	web_context:     u32,
	// On the web, the bound `WebGLFramebuffer` object ID (`0` for the default framebuffer); `0` on native platforms.
	web_framebuffer: u32,
}

// Direct3D 12 render pass lent at a layer's place.
D3d12_Pass :: struct {
	device:               rawptr,
	command_list:         rawptr,
	render_target_view:   u64,
	color_format:         u32,
	depth_stencil_view:   u64,
	depth_stencil_format: u32,
	sample_count:         u32,
}

// Raw backend GPU encoder lent outside the map's render pass (`Lend_At.Before_Passes`).
Lend_Encoder :: union #no_nil {
	Metal_Encoder,
	Vulkan_Encoder,
	Open_Gl_Encoder,
	Web_Gpu_Encoder,
	D3d12_Encoder,
}

// Raw backend GPU render pass lent at the layer's place (`Lend_At.Pass`).
Lend_Pass :: union #no_nil {
	Metal_Pass,
	Vulkan_Pass,
	Open_Gl_Pass,
	Lend_Pass_Web_Gpu,
	D3d12_Pass,
}
Lend_Pass_Web_Gpu :: struct {
	device:               u32,
	encoder:              u32,
	// Borrowed: valid until the lend callback returns.
	color_format:         string,
	// Borrowed: valid until the lend callback returns.
	depth_stencil_format: string,
	sample_count:         u32,
}

// Stage-specific payload inside `Lend_Parameters`.
Lend_Stage :: union #no_nil {
	Lend_Stage_Before_Passes,
	Lend_Stage_Pass,
}
Lend_Stage_Before_Passes :: struct {
	backend: Render_Backend,
	encoder: Lend_Encoder,
}
Lend_Stage_Pass :: struct {
	backend:     Render_Backend,
	pass:        Lend_Pass,
	layer_depth: f64,
}
