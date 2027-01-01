package mln_engine

// The drapes: a texture for each terrain tile and stack of draped layers,
// which the stack's layers draw into, flat, as a small frame of their own,
// and which the tile's draw of the stack samples.
//
// A drape draws the frame's layers with the map's camera, so zoom, bearing and
// line widths are the map's, through a projection of the tile's square of the
// world onto its texture (`transform_parameters_for_drape`). On the globe
// the camera is the map's on Mercator (`view_mercator`), so the layers draw
// as flat as on a Mercator map, but size what they size in pixels at the
// globe's pixel scale, as the globe shows it at the equator
// (`transform_params.pixel_scale`). A drape draws the tiles over its own tile: on
// Mercator those of its world copy; on the globe, which has no copies, those
// of any, in its own, so that near the antimeridian it holds the tiles that
// the cover puts in the next copy. Each draped layer has draws of its own in
// each drape of its stack, which the layer makes as it makes the frame's, for
// the drape's frame (`render_layer_update_drape_draws`), and which the
// engine draws with the drape's uniforms, clip masks and stencil. The drapes
// draw the layer's values of its tiles, which it keeps once for the frame and
// every drape a tile overlaps.
//
// A drape draws again only when what its layers would draw it from differs
// from what they last drew it from (`Drape_Key`), or its side changes;
// otherwise it keeps its texels. A drape whose layers make no draw has no
// texture, so a stack that draws nothing in a tile holds no memory there.
//
// The drapes of tiles that leave the view are kept for a while, up to
// `MAX_CACHED_DRAPE_BYTES`, for tiles that come back (`Drapes.cached`).
//
// A drape's side is twice its tile's, and on a screen of a high pixel ratio up to
// four times where the tile spans more pixels there (`drape_size_for_span`), but
// no more than the device's largest texture. Where the map sets a byte cap
// (`Terrain_Options.drape_memory_limit`), it lowers the sides of the tiles
// farthest from the view's center, last in the cover, where the drapes'
// textures and the depth and stencil they draw with would hold more; it never
// drops a tile. The sides are settled before the layers update their draws, so
// a drape that changes takes its tile's side at once, but while the camera moves
// the larger sides of a high pixel ratio wait until it rests. The cap counts as
// holding a texture every drape that does, and every drape whose layers draw
// from something new, which may draw something.
//
// A draped layer with a layer opacity below 1 or a layer blend other than
// `normal` draws as a whole inside each drape, as in 2D
// (`Layer_Composite`): into a texture of the drape's side, composited onto
// the drape. The drapes of a side share one such composite, which each
// drape's pass uses in turn and which holds textures only in a frame where
// such a drape draws. A drape with a layer that blends in the shader draws
// into the composite's frame texture, which is copied into the drape before
// its mips, so a blend's backdrop is the drape's own texels.

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:mem"
import "core:slice"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The format of the texture of a drape that holds colors.
@(private = "file")
COLOR :: mln_gfx.Texture_Format.Rgba8_Unorm
// The format of the texture of a drape that the surface shades, which holds
// slopes: shading amplifies their rounding, so 8 bits show as terraces where the
// DEM is magnified. Of `COLOR`'s bytes a texel. Its alpha has only 2 bits, so the
// surface doesn't read coverage from it.
@(private = "file")
LIT_COLOR :: mln_gfx.Texture_Format.Rgb10a2_Unorm
// The format of the depth and stencil the drapes draw with.
@(private)
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8
// The most samples the terrain takes of a drape along a pixel's footprint.
@(private = "file")
MAX_ANISOTROPY :: u8(16)
// How far the map's zoom may drift from a drape's last drawn zoom while
// actively zooming before the drape redraws; once zoom stops changing, a
// follow-up frame refines any deferred drapes to the exact zoom.
@(private = "file")
ZOOM_DRAPE_STEP :: f64(0.5)
// How long zoom may remain unchanged during ongoing camera motion before
// zoom-deferred drapes treat zoom as settled and refine. Keeps input gaps
// (e.g. a display refreshing faster than input events arrive) from flushing
// all deferred drapes mid-motion while still refining when motion pauses.
@(private = "file")
ZOOM_SETTLE_DELAY :: 100 * time.Millisecond
// Maximum number of staggerable drapes (already-textured stale drapes during
// motion/refinement, tile-arrival redraws, and brand-new child drapes backed
// by a retired ancestor stand-in) to render in one frame, nearest-tile-first.
@(private = "file")
MAX_DRAPES_PER_FRAME :: int(2)
// Maximum number of dropped drape textures kept in the recycle pool while
// terrain is actively panning or zooming.
@(private = "file")
MAX_POOLED_TEXTURES :: int(6)
// The most bytes of textures kept of the drapes of tiles that left the view,
// which a tile that comes back, as when a pan, a turn or a tilt goes back and
// forth, shows again without a draw.
@(private = "file")
MAX_CACHED_DRAPE_BYTES :: u64(64 << 20)
// How long after the camera's last move the drapes of tiles out of view are
// kept, so that an idle map holds no memory for them.
@(private = "file")
CACHE_IDLE_DELAY :: 5 * time.Second
// The most texels a side of a drape. With terrain tiles of at most 512 pixels,
// it has a texel for each pixel of a screen of a pixel ratio of 2 at every zoom,
// and stays sharp at 3.
@(private = "file")
MAX_DRAPE_SIZE :: u32(2048)
// A drape doubles its side once the tile spans more physical pixels on screen
// than this times the side, and halves it once the tile spans at most
// `DRAPE_SHRINK_RATIO` times the half, so that a tile near the edge between two
// sides doesn't flip.
@(private = "file")
DRAPE_GROW_RATIO :: f64(1.25)
@(private = "file")
DRAPE_SHRINK_RATIO :: f64(1.1)

@(private = "file")
Camera_Stamp :: struct {
	zoom:   f64,
	angle:  f64,
	pitch:  f64,
	center: [2]f64,
}

@(private = "file", require_results)
camera_stamp_of :: proc(view: ^View) -> Camera_Stamp {
	center := view_center(view, .Unwrapped)
	return {
		zoom = view_zoom(view),
		angle = -view_bearing_rad(view),
		pitch = view_pitch(view),
		center = {center.lat, center.lon},
	}
}

@(private = "file", require_results)
is_idle :: proc(repaint: Repaint) -> bool {
	_, idle := repaint.(Repaint_Idle)
	return idle
}

@(private = "file")
IDENTITY_DRAPE_COORDS :: [4]f32{1.0, 0.0, 0.0, 0.0}

// UV transform `{scale, offset_x, offset_y, 0.0}` mapping `child`'s `[0, 1]`
// tile UVs into `parent`'s drape texture when `child` is a strict descendant
// of `parent` (in the same world copy on Mercator, or any copy on the globe).
@(private, require_results)
ancestor_drape_coords :: proc(child, parent: Overscaled_Tile_ID, globe: bool) -> (coords: [4]f32, ok: bool) {
	if (!globe && child.wrap != parent.wrap) || child.canonical.z <= parent.canonical.z {
		return
	}
	if !mln_style.canonical_tile_id_is_child_of(child.canonical, parent.canonical) {
		return
	}
	dz := child.canonical.z - parent.canonical.z
	if dz >= 32 {
		return
	}
	factor := u32(1) << dz
	scale := 1.0 / f32(factor)
	offset_x := f32(child.canonical.x - (parent.canonical.x << dz)) * scale
	offset_y := f32(child.canonical.y - (parent.canonical.y << dz)) * scale
	return {scale, offset_x, offset_y, 0.0}, true
}

// Squared distance in normalized world coordinates from `center` to `tile`'s
// center, putting mixed-LOD zooms and wrapped copies in a common coordinate
// space so the redraw budget always prefers nearer tiles.
@(private, require_results)
tile_distance_sq :: proc(tile: Overscaled_Tile_ID, center: [2]f64, globe: bool) -> f64 {
	tiles := f64(u32(1) << tile.canonical.z)
	tx := f64(tile.wrap) + (f64(tile.canonical.x) + 0.5) / tiles
	ty := (f64(tile.canonical.y) + 0.5) / tiles
	dx := tx - center.x
	if globe {
		dx = support.rem_euclid(dx + 0.5, 1.0) - 0.5
	}
	dy := ty - center.y
	return dx * dx + dy * dy
}

// The most texels a side of the drapes of terrain tiles of `tile_size` pixels, on
// a screen of `pixel_ratio` and a device whose textures have at most
// `max_texture_size` texels a side: twice the tile's, or four times, up to
// `MAX_DRAPE_SIZE`, where the ratio is above 1.
@(private, require_results)
max_drape_size :: proc(tile_size: u16, pixel_ratio: f32, max_texture_size: u32) -> u32 {
	times := u32(4) if pixel_ratio > 1.0 else 2
	return max(min(u32(tile_size) * times, MAX_DRAPE_SIZE, max_texture_size), 1)
}

// How many physical pixels a side of `tile` spans on a screen of `pixel_ratio`,
// in `view` through `proj_matrix`; 0 where that isn't known.
@(private, require_results)
tile_physical_span_px :: proc(
	view: ^View,
	proj_matrix: matrix[4, 4]f64,
	pixel_ratio: f32,
	tile: Unwrapped_Tile_ID,
) -> f64 {
	tile_matrix := view_tile_matrix(view, tile)
	extent := f64(mln_style.EXTENT)
	flat_span := abs(tile_matrix[0, 0]) * extent
	if !support.is_finite(flat_span) || flat_span <= 0.0 {
		return 0.0
	}

	transition := camera_view_projection_transition(view)
	// On the globe, a tile is smaller by its cosine of latitude over the
	// center's.
	latitude_scale := f64(1.0)
	if transition > 0.0 {
		tiles := f64(u32(1) << (tile.canonical.z & 31))
		north := f64(tile.canonical.y) / tiles
		south := (f64(tile.canonical.y) + 1.0) / tiles
		// Of the tile's edge nearest the equator.
		tile_cos := f64(1.0)
		if north > 0.5 || south < 0.5 {
			y := north if north > 0.5 else south
			latitude := 2.0 * support.atan(math.exp(f64(math.PI) * (1.0 - 2.0 * y))) - f64(math.PI) / 2.0
			tile_cos = math.cos(latitude)
		}
		center_cos := math.cos(math.to_radians(view_center(view, .Unwrapped).lat))
		latitude_scale = 1.0 + transition * (tile_cos / support.max_num(center_cos, 1e-6) - 1.0)
	}

	// On a flat map, a tile's size on screen goes by how far its center is from
	// the camera, on the plane at the center's altitude. No more than half as
	// much again, since nearer tiles are split. Without pitch every tile is as far
	// as the center, so moving or turning the map changes no span.
	perspective := f64(1.0)
	if transition < 1.0 {
		m := glam.d_mat4_mul_mat4(proj_matrix, tile_matrix)
		origin_w := m[3, 3] + m[3, 2] * view_center_altitude(view)
		center_w := origin_w + (m[3, 0] + m[3, 1]) * (extent * 0.5)
		flat_perspective := f64(1.5)
		if !(center_w <= support.max_num(view_near_z(view), 1e-6)) {
			flat_perspective = support.clamp_nan(view_camera_to_center_distance(view) / center_w, 0.5, 1.5)
		}
		perspective = 1.0 + (1.0 - transition) * (flat_perspective - 1.0)
	}

	return flat_span * latitude_scale * perspective * f64(support.max_num(pixel_ratio, 0.0))
}

// The side in texels of the drapes of a tile that spans `physical_px` physical
// pixels on screen: a power of two times twice `tile_size`, at most
// `max_drape_size`. It keeps `current_side`, what the tile's drapes had in the last
// frame if any, until the span is clearly past it.
@(private, require_results)
drape_size_for_span :: proc(
	tile_size: u16,
	pixel_ratio: f32,
	physical_px: f64,
	current_side: Maybe(u32),
	max_texture_size: u32,
) -> u32 {
	max_side := max_drape_size(tile_size, pixel_ratio, max_texture_size)
	// Not less where the tile spans less: slopes and the globe's curve blur what
	// has a texel for each pixel.
	min_side := max(min(u32(tile_size) * 2, max_side), 1)
	if !support.is_finite(physical_px) || physical_px <= 0.0 {
		return min_side
	}
	side := min_side
	current, has_current := current_side.?
	if has_current {
		side = clamp(current, min_side, max_side)
	}
	for side < max_side && physical_px > f64(side) * DRAPE_GROW_RATIO {
		side = min(side * 2, max_side)
	}
	for has_current && side > min_side && physical_px <= f64(side / 2) * DRAPE_SHRINK_RATIO {
		side = max(side / 2, min_side)
	}
	return side
}

// The most texels a side of a surface-lit hillshade drape of terrain tiles of
// `tile_size` pixels: `tile_size`, capped to `max_texture_size`.
@(private, require_results)
lit_drape_size :: proc(tile_size: u16, max_texture_size: u32) -> u32 {
	return max(min(u32(tile_size), max_texture_size), 1)
}

// The bytes of a drape's texture of `side` texels a side, plain or surface-lit,
// whose formats take the same, with its mips, as `texture2_d_bytes` counts them.
@(private, require_results)
texture_bytes :: proc(side: u32) -> u64 {
	bytes_ := attachment_bytes({side, side}, COLOR)
	return bytes_ + bytes_ / 3
}

// The bytes held by plain drapes (at `sizes[i]`) and surface-lit drapes (at
// `min(sizes[i], largest_lit)`), plus one depth-stencil attachment per distinct
// side in use. `held_plain` and `held_lit` are as long as `sizes`.
@(private, require_results)
held_bytes_with_lit :: proc(sizes: []u32, held_plain, held_lit: []int, largest_lit: u32) -> u64 {
	sides := make([dynamic]u32, context.temp_allocator)
	bytes_: u64
	for size, i in sizes {
		plain := held_plain[i]
		if plain > 0 {
			held := support.saturating_mul(u64(plain), texture_bytes(size))
			bytes_ = intrinsics.saturating_add(bytes_, held)
			if !slice.contains(sides[:], size) {
				append(&sides, size)
			}
		}
		lit := held_lit[i]
		if lit > 0 {
			lit_side := min(size, largest_lit)
			held := support.saturating_mul(u64(lit), texture_bytes(lit_side))
			bytes_ = intrinsics.saturating_add(bytes_, held)
			if !slice.contains(sides[:], lit_side) {
				append(&sides, lit_side)
			}
		}
	}
	depth_stencils: u64
	for side in sides {
		depth_stencils += attachment_bytes({side, side}, DEPTH_STENCIL)
	}
	return intrinsics.saturating_add(bytes_, depth_stencils)
}

// Lowers `sizes`, nearest the view's center first, until plain and surface-lit
// drapes hold at most `cap_` bytes (`held_bytes_with_lit`).
@(private)
cap_sizes_with_lit :: proc(sizes: []u32, held_plain, held_lit: []int, largest_lit: u32, cap_: u64) {
	limit: u32
	for size in sizes {
		limit = max(limit, size)
	}
	for held_bytes_with_lit(sizes, held_plain, held_lit, largest_lit) > cap_ && limit > 1 {
		lower := limit / 2
		#reverse for &size in sizes {
			if size > lower {
				size = lower
				if held_bytes_with_lit(sizes, held_plain, held_lit, largest_lit) <= cap_ {
					return
				}
			}
		}
		limit = lower
	}
}

// What a drape keeps of a layer: its draws there, with the style they
// were made for. Free it with `drape_layer_destroy`.
@(private = "file")
Drape_Layer :: struct {
	style: ^mln_style.Erased_Layer_Style, // Strong.
	draws: Draws, // Owned.
}

@(private = "file")
drape_layer_destroy :: proc(self: ^Drape_Layer) {
	mln_style.erased_layer_style_release(self.style)
	draws_destroy(&self.draws)
	self^ = {}
}

// What a draped layer draws a drape with: its style, evaluated values, and
// passes. Free it with `layer_key_destroy`.
@(private = "file")
Layer_Key :: struct {
	style:     ^mln_style.Erased_Layer_Style, // Strong.
	evaluated: ^Erased_Evaluated_Layer, // Strong.
	passes:    Passes,
	// The number of the layer's tiles among the key's.
	tiles:     int,
	// The revisions of the layer's paint and of the resources that its update
	// asked for.
	resources: [2]u64,
}

@(private = "file")
layer_key_destroy :: proc(self: ^Layer_Key) {
	mln_style.erased_layer_style_release(self.style)
	erased_evaluated_layer_release(self.evaluated)
	self^ = {}
}

// What a drape's layers draw it from, but for its side: their values,
// what they draw of their tiles, the global paint values their draws read
// if a layer draws by zoom, and the map's bearing if a layer draws by it.
// A drape drawn from the same at the same side would get the same texels.
//
// The images of the style, and the feature state of the tiles' buckets,
// aren't in it: a change of them makes the drapes they show in draw again
// (`drapes_redraw`, `drapes_mark_changed`).
//
// Made by `drape_key_default`; free it with `drape_key_destroy`.
@(private)
Drape_Key :: struct {
	// The draped layers, in drawing order.
	layers:         [dynamic]Layer_Key, // Owned.
	// The layers' tiles, each layer's after the one before's.
	tiles:          [dynamic]Tile_Stamp, // Owned.
	// The style's global state when keyed, so a state edit while zooming
	// never defers; nil until keyed.
	global_state:   ^mln_style.Shared_Global_State_Map, // Strong.
	// The global paint values of the drape's draws, without its side, or
	// nil when no layer in the stack draws by zoom.
	paint:          Maybe(mln_gfx.Global_Paint_Params_UBO),
	// The map zoom when keyed; ignored by `drape_key_same`, used by
	// `drape_key_same_except_zoom` to bound zoom drift while
	// actively zooming.
	zoom:           f64,
	// The map's bearing, which a layer draws by, or nil.
	bearing:        Maybe(f64),
	// Whether the terrain surface shades this stack's drapes (slopes rather
	// than shaded colors).
	lit:            bool,
	// Flat RGB factor and inherited mix baked into a mixed blend.
	blend_light:    Maybe([4]f32),
	// Whether any layer in this stack had an active paint transition or
	// continuous/scheduled repaint during evaluation or draw preparation.
	has_transition: bool,
}

// A key of no layers, whose lists grow in memory from `allocator`. Free it with
// `drape_key_destroy`.
@(private, require_results)
drape_key_default :: proc(allocator := context.allocator) -> Drape_Key {
	return {layers = make([dynamic]Layer_Key, allocator), tiles = make([dynamic]Tile_Stamp, allocator)}
}

@(private)
drape_key_destroy :: proc(self: ^Drape_Key) {
	support.destroy_list(&self.layers, layer_key_destroy)
	delete(self.tiles)
	support.arc_release(self.global_state)
	self^ = {}
}

// The format of the texture of a drape that is drawn from the key.
@(private = "file", require_results)
drape_key_format :: proc(self: ^Drape_Key) -> mln_gfx.Texture_Format {
	return LIT_COLOR if self.lit else COLOR
}

// What the drapes of the key's stack are, to its layers.
@(private = "file", require_results)
drape_key_target :: proc(self: ^Drape_Key) -> Draws_Into {
	if self.blend_light != nil {
		return Draws_Into_Blended_Drape{}
	}
	return Draws_Into_Drape{lit = self.lit}
}

// Whether a drape drawn from `drawn` holds what this key would draw:
// the same layers' values, from the same tiles, with the same lighting
// mode, the same global paint values if a layer draws by zoom, and at
// the same bearing if a layer draws by it.
@(private, require_results)
drape_key_same :: proc(self, drawn: ^Drape_Key) -> bool {
	same_paint := self.paint == nil && drawn.paint == nil
	if paint, ok := &self.paint.?; ok {
		if other, has_other := &drawn.paint.?; has_other {
			same_paint = slice.equal(mem.ptr_to_bytes(paint), mem.ptr_to_bytes(other))
		}
	}
	if self.lit != drawn.lit ||
	   self.blend_light != drawn.blend_light ||
	   !slice.equal(self.tiles[:], drawn.tiles[:]) ||
	   self.bearing != drawn.bearing ||
	   !same_paint ||
	   len(self.layers) != len(drawn.layers) {
		return false
	}
	for layer, i in self.layers {
		other := drawn.layers[i]
		if layer.evaluated != other.evaluated || layer.tiles != other.tiles || layer.resources != other.resources {
			return false
		}
	}
	return true
}

// Whether `drawn` has the same stack structure (lighting mode, bearing,
// global state, layer styles, render passes, non-zoom paint parameters,
// and no transitions on either key).
@(private, require_results)
drape_key_can_stand_in :: proc(self, drawn: ^Drape_Key) -> bool {
	same_non_zoom_paint := self.paint == nil && drawn.paint == nil
	if a, ok := &self.paint.?; ok {
		if b, has_b := &drawn.paint.?; has_b {
			same_non_zoom_paint =
				transmute(u32)a.aspect_ratio == transmute(u32)b.aspect_ratio &&
				transmute(u32)a.camera_to_center_distance == transmute(u32)b.camera_to_center_distance &&
				transmute(u32)a.symbol_fade_change == transmute(u32)b.symbol_fade_change &&
				a.shows_horizon == b.shows_horizon
		}
	}
	if self.lit != drawn.lit ||
	   self.blend_light != drawn.blend_light ||
	   self.has_transition ||
	   drawn.has_transition ||
	   self.bearing != drawn.bearing ||
	   self.global_state != drawn.global_state ||
	   !same_non_zoom_paint ||
	   len(self.layers) != len(drawn.layers) {
		return false
	}
	for layer, i in self.layers {
		other := drawn.layers[i]
		if layer.style != other.style || layer.passes != other.passes || layer.resources != other.resources {
			return false
		}
	}
	return true
}

// Whether a drape drawn from `drawn` differs only by a zoom change within
// `ZOOM_DRAPE_STEP`.
@(private, require_results)
drape_key_same_except_zoom :: proc(self, drawn: ^Drape_Key) -> bool {
	if !(abs(self.zoom - drawn.zoom) < ZOOM_DRAPE_STEP) ||
	   !slice.equal(self.tiles[:], drawn.tiles[:]) ||
	   !drape_key_can_stand_in(self, drawn) {
		return false
	}
	// As many layers, as the drape can stand in.
	for layer, i in self.layers {
		if layer.tiles != drawn.layers[i].tiles {
			return false
		}
	}
	return true
}

// Whether a bucket in `changed` is among the key's.
@(private = "file", require_results)
drape_key_holds :: proc(self: ^Drape_Key, changed: ^Changed_Buckets) -> bool {
	for tile in self.tiles {
		bucket := tile.bucket.? or_continue
		if changed_buckets_contains_for(changed, bucket, tile.tile.wrap) ||
		   (tile.source_wrap != tile.tile.wrap && changed_buckets_contains_for(changed, bucket, tile.source_wrap)) {
			return true
		}
	}
	return false
}

// A drape's texture of a tile that left the cover, and what it was drawn from.
// Free it with `retired_stack_destroy`.
@(private = "file")
Retired_Stack :: struct {
	texture: Texture, // Owned.
	side:    u32,
	drawn:   Drape_Key, // Owned.
}

@(private = "file")
retired_stack_destroy :: proc(self: ^Retired_Stack) {
	store_shared_destroy(&self.texture)
	drape_key_destroy(&self.drawn)
	self^ = {}
}

// The drapes of a tile that left the cover. Free it with
// `retired_drape_destroy`.
@(private = "file")
Retired_Drape :: struct {
	tile:        Overscaled_Tile_ID,
	// What `Drape.target_size` was, so that the side of a tile that comes back
	// keeps the hysteresis of `drape_size_for_span`.
	target_size: u32,
	stacks:      [dynamic]Maybe(Retired_Stack), // Owned.
}

@(private = "file")
retired_drape_destroy :: proc(self: ^Retired_Drape) {
	for &slot in self.stacks {
		if stack, ok := &slot.?; ok {
			retired_stack_destroy(stack)
		}
	}
	delete(self.stacks)
	self^ = {}
}

// A drape's texture and its side in texels, also of `Drapes.pool`.
@(private = "file")
Stack_Drape_Texture :: struct {
	texture: Texture, // Owned.
	size:    u32,
}

// A stand-in's texture, its UV transform and the ancestor it is of.
@(private = "file")
Stack_Drape_Stand_In :: struct {
	texture:      Texture, // Owned.
	uv_transform: [4]f32,
	tile_id:      Overscaled_Tile_ID,
}

// The drape of a terrain tile for one stack of draped layers.
//
// Made by `stack_drape_default`; free it with `stack_drape_destroy`.
@(private = "file")
Stack_Drape :: struct {
	// The texture, and its side in texels, while the stack's layers draw
	// something in the tile.
	texture:         Maybe(Stack_Drape_Texture), // Owned.
	// The settled target side in texels of this stack's drape in the frame.
	size:            u32,
	// An ancestor's texture, UV transform, and tile id used as a temporary
	// stand-in while this brand-new drape waits for its turn to render.
	stand_in:        Maybe(Stack_Drape_Stand_In), // Owned.
	// What the drape keeps of the stack's layers, in drawing order.
	layers:          [dynamic]Drape_Layer, // Owned.
	// What it kept of the layers in the last frame that this frame's
	// layers haven't taken yet, which goes once it has updated them.
	previous:        [dynamic]Drape_Layer, // Owned.
	// The groups of the layers' draws, which set the pass's depths and the
	// masks it clips to.
	groups:          Draw_Groups, // Owned.
	// What the layers last drew it from, or found nothing to draw in it
	// from; nil before they first do, and once it must draw again.
	drawn:           Maybe(Drape_Key), // Owned.
	// What the frame's layers would draw it from.
	key:             Drape_Key, // Owned.
	// Whether any layer in this stack draws by the map's zoom in this frame.
	by_zoom:         bool,
	// Whether any layer in this stack is actively cross-fading a pattern or
	// dasharray in this frame.
	crossfading:     bool,
	// Whether this drape deferred a redraw because zoom is within
	// `ZOOM_DRAPE_STEP`.
	zoom_deferred:   bool,
	// Whether this drape waits for the camera to rest before it draws at its
	// side.
	size_deferred:   bool,
	// Whether this drape deferred a redraw due to the per-frame budget
	// (stale redraw or brand-new drape using a parent stand-in).
	budget_deferred: bool,
	// Whether the frame's layers update its draws, and it draws again
	// if they draw something.
	updated:         bool,
}

// A drape that nothing drew yet, whose lists grow in memory from `allocator`.
// Free it with `stack_drape_destroy`.
@(private = "file", require_results)
stack_drape_default :: proc(allocator := context.allocator) -> Stack_Drape {
	return {
		layers = make([dynamic]Drape_Layer, allocator),
		previous = make([dynamic]Drape_Layer, allocator),
		key = drape_key_default(allocator),
	}
}

@(private = "file")
stack_drape_destroy :: proc(self: ^Stack_Drape) {
	if texture, ok := &self.texture.?; ok {
		store_shared_destroy(&texture.texture)
	}
	stack_drape_destroy_stand_in(self)
	drape_layers_clear(&self.layers)
	delete(self.layers)
	drape_layers_clear(&self.previous)
	delete(self.previous)
	draw_groups_destroy(&self.groups)
	stack_drape_destroy_drawn(self)
	drape_key_destroy(&self.key)
	self^ = {}
}

// Drops the layers and keeps the list.
@(private = "file")
drape_layers_clear :: proc(layers: ^[dynamic]Drape_Layer) {
	support.destroy_all(layers[:], drape_layer_destroy)
	clear(layers)
}

// Drops the stand-in's texture, if there is one.
@(private = "file")
stack_drape_destroy_stand_in :: proc(self: ^Stack_Drape) {
	if stand_in, ok := &self.stand_in.?; ok {
		store_shared_destroy(&stand_in.texture)
	}
	self.stand_in = nil
}

// Drops what the drape was drawn from, if it was.
@(private = "file")
stack_drape_destroy_drawn :: proc(self: ^Stack_Drape) {
	if drawn, ok := &self.drawn.?; ok {
		drape_key_destroy(drawn)
	}
	self.drawn = nil
}

// The drape was drawn from its key, which `allocator` makes anew.
@(private = "file")
stack_drape_set_drawn :: proc(self: ^Stack_Drape, allocator: runtime.Allocator) {
	stack_drape_destroy_drawn(self)
	self.drawn = self.key
	self.key = drape_key_default(allocator)
}

// The drapes of a terrain tile, one for each stack, which share the clip
// masks of the tile's projection. Free it with `drape_destroy`.
@(private = "file")
Drape :: struct {
	tile:        Overscaled_Tile_ID,
	transform:   Transform_Parameters, // Owned.
	// The side in texels that its drapes would have without the byte cap
	// (`drape_size_for_span`).
	target_size: u32,
	// The side in texels of its drapes in the frame, after the byte cap.
	size:        u32,
	clip_masks:  Clip_Masks, // Owned.
	stacks:      [dynamic]Stack_Drape, // Owned.
}

// Whether a drape draws with `texture`. Cached drapes go on sampling their layers'
// last pictures until they are drawn again.
@(private, require_results)
drapes_use_texture :: proc(self: ^Drapes, context_: ^Draw_Context, texture: ^Texture) -> bool {
	for &drape in self.drapes {
		for &stack in drape.stacks {
			for &layer in stack.layers {
				if draws_use_texture(&layer.draws, context_, texture) {
					return true
				}
			}
		}
	}
	return false
}

@(private = "file")
drape_destroy :: proc(self: ^Drape) {
	transform_parameters_destroy(&self.transform)
	clip_masks_destroy(&self.clip_masks)
	support.destroy_list(&self.stacks, stack_drape_destroy)
	self^ = {}
}

// What the drapes of one side draw with, one after another: a depth and
// stencil, and what their layers drawn as a whole draw into and composite
// with. Free it with `targets_destroy`.
@(private = "file")
Targets :: struct {
	side:            u32,
	depth_stencil:   Maybe(Gpu_Texture), // Owned.
	layer_composite: Layer_Composite, // Owned.
}

@(private = "file")
targets_destroy :: proc(self: ^Targets) {
	if depth_stencil, ok := &self.depth_stencil.?; ok {
		gpu_texture_destroy(depth_stencil)
	}
	layer_composite_destroy(&self.layer_composite)
	self^ = {}
}

// The drapes of the terrain tiles of a frame, in the cover's order.
//
// Made by `drapes_default`; free it with `drapes_destroy`.
@(private)
Drapes :: struct {
	drapes:               [dynamic]Drape, // Owned.
	// The drapes' tiles, in id order.
	tiles:                [dynamic]Overscaled_Tile_ID, // Owned.
	// Whether the frame's view is on the globe, where a drape draws the
	// tiles over its own whatever their world copy.
	globe:                bool,
	// The cover's tile size in logical pixels, and the device's largest texture.
	tile_size:            u16,
	max_texture_size:     u32,
	// The most texels a side of a surface-lit hillshade drape
	// (`lit_drape_size`).
	largest_lit:          u32,
	// The most bytes the drapes' textures and depths and stencils hold
	// before the tiles farthest from the view's center take fewer texels.
	byte_cap:             u64,
	// What the drapes draw with, for each side that a drape's texture has.
	targets:              [dynamic]Targets, // Owned.
	// Recently dropped ancestor drapes retained only while active child
	// drapes sample them as temporary stand-ins.
	retired:              [dynamic]Retired_Drape, // Owned.
	// The drapes of other tiles that left the cover, the last to leave last, of
	// at most `MAX_CACHED_DRAPE_BYTES`.
	cached:               [dynamic]Retired_Drape, // Owned.
	// When `cached` is dropped if the camera stays at rest.
	cache_deadline:       Maybe(time.Tick),
	// Recently released drape textures kept briefly for same-side reuse during
	// panning and zooming so GPU textures are not destroyed and reallocated
	// every time a tile scrolls across the viewport edge.
	pool:                 [dynamic]Stack_Drape_Texture, // Owned.
	// Deadline by which unused textures in `pool` are released once motion
	// pauses, ensuring an idle map retains no extra GPU memory.
	pool_deadline:        Maybe(time.Tick),
	// Frame clock passed to the most recent `drapes_choose` call.
	last_time_point:      Maybe(time.Tick),
	// Camera state of the previous frame and motion tracking, to detect
	// continuous camera/zoom movement even when driven by `jump_to`.
	last_camera:          Maybe(Camera_Stamp),
	was_camera_moving:    bool,
	camera_changing:      bool,
	zoom_changing:        bool,
	last_camera_moved_at: Maybe(time.Tick),
	last_zoom_moved_at:   Maybe(time.Tick),
	// Follow-up repaint needed for any deferred drapes from the last frame.
	repaint:              Repaint,
	allocator:            runtime.Allocator,
}

// No drapes. Returns memory from `allocator`, which is what every update makes
// its own from; free it with `drapes_destroy`.
@(private, require_results)
drapes_default :: proc(allocator := context.allocator) -> Drapes {
	return {
		drapes = make([dynamic]Drape, allocator),
		tiles = make([dynamic]Overscaled_Tile_ID, allocator),
		targets = make([dynamic]Targets, allocator),
		retired = make([dynamic]Retired_Drape, allocator),
		cached = make([dynamic]Retired_Drape, allocator),
		pool = make([dynamic]Stack_Drape_Texture, allocator),
		allocator = allocator,
	}
}

@(private)
drapes_destroy :: proc(self: ^Drapes) {
	support.destroy_list(&self.drapes, drape_destroy)
	delete(self.tiles)
	support.destroy_list(&self.targets, targets_destroy)
	support.destroy_list(&self.retired, retired_drape_destroy)
	support.destroy_list(&self.cached, retired_drape_destroy)
	drapes_clear_pool(self)
	delete(self.pool)
	self^ = {}
}

// Drops the drapes of tiles out of view.
@(private = "file")
drapes_clear_cached :: proc(self: ^Drapes) {
	support.destroy_all(self.cached[:], retired_drape_destroy)
	clear(&self.cached)
	self.cache_deadline = nil
}

// Drops the drapes of tiles out of view and the textures kept for drapes to come.
// The cover's drapes stay, with the ancestors that stand in for them.
@(private)
drapes_clear_offscreen :: proc(self: ^Drapes) {
	drapes_clear_cached(self)
	drapes_clear_pool(self)
	self.pool_deadline = nil
	deferred := false
	for &drape in self.drapes {
		for &stack in drape.stacks {
			for &layer in stack.layers {
				draws_sweep_bindings(&layer.draws)
			}
			deferred ||= stack.budget_deferred || stack.zoom_deferred || stack.size_deferred
		}
	}
	if !deferred {
		// Only what is gone had asked for a repaint.
		self.repaint = Repaint_Idle{}
	}
}

// Drops the pooled textures.
@(private = "file")
drapes_clear_pool :: proc(self: ^Drapes) {
	for &pooled in self.pool {
		store_shared_destroy(&pooled.texture)
	}
	clear(&self.pool)
}

// Starts a frame's update of the drapes, those of `cover`'s tiles in
// `view`, and of `stacks` stacks: keeps the drapes of the tiles and stacks
// it had, with what they keep of their layers and what they were drawn
// from, and drops the others. Each tile's drapes take the side that the tile's
// span on a screen of `pixel_ratio` through `proj_matrix` calls for, at most
// `max_texture_size` (`drape_size_for_span`), lowered where they would hold more
// than `byte_cap` bytes (`drapes_choose`). The
// frame's draped layers then give their keys
// (`drapes_key_layer`), from which `drapes_choose` picks the drapes
// whose draws they update (`drapes_update_layer`). The
// layers draw into the drapes as on Mercator, on the globe too
// (`view_mercator`).
@(private)
drapes_begin :: proc(
	self: ^Drapes,
	view: ^View,
	proj_matrix: matrix[4, 4]f64,
	pixel_ratio: f32,
	cover: ^Terrain_Cover,
	stacks: int,
	byte_cap: u64,
	max_texture_size: u32,
) {
	self.tile_size = cover.tile_size
	self.max_texture_size = max_texture_size
	self.largest_lit = lit_drape_size(cover.tile_size, max_texture_size)
	self.globe = view_is_globe(view)
	self.byte_cap = byte_cap
	prev_stacks := drapes_stacks(self)
	if prev_stacks != stacks {
		retired_drapes_recycle(&self.retired, &self.pool)
		retired_drapes_recycle(&self.cached, &self.pool)
	}
	kept := self.drapes
	self.drapes = make([dynamic]Drape, 0, len(cover.tiles), self.allocator)
	defer delete(kept)
	flat := view_mercator(view, self.allocator)
	defer view_destroy(&flat)
	pixel_scale := projection_pixel_scale(view_projection(view), view)
	for tile in cover.tiles {
		unwrapped := overscaled_tile_id_to_unwrapped(tile.id)
		transform := transform_parameters_for_drape(&flat, pixel_scale, unwrapped, self.allocator)
		span := tile_physical_span_px(view, proj_matrix, pixel_ratio, unwrapped)
		drape: Drape
		found := false
		for &candidate, index in kept {
			if candidate.tile == tile.id {
				drape = candidate
				unordered_remove(&kept, index)
				found = true
				break
			}
		}
		if found {
			tile_projections_destroy(&transform.tile_projections)
			transform.tile_projections = tile_projections_recycle(drape.transform.tile_projections)
			drape.transform.tile_projections = {}
			transform_parameters_destroy(&drape.transform)
			drape.transform = transform
			current: Maybe(u32)
			if drape.target_size > 0 {
				current = drape.target_size
			}
			drape.target_size = drape_size_for_span(cover.tile_size, pixel_ratio, span, current, max_texture_size)
		} else {
			drape = Drape {
				tile       = tile.id,
				transform  = transform,
				clip_masks = clip_masks_default(self.allocator),
				stacks     = make([dynamic]Stack_Drape, self.allocator),
			}
			current: Maybe(u32)
			if restored, out_of_view := drapes_take_offscreen(self, tile.id); out_of_view {
				if restored.target_size > 0 {
					current = restored.target_size
				}
				drape.size = restored.target_size
				for &slot in restored.stacks {
					stack_drape := stack_drape_default(self.allocator)
					if stack, ok := slot.?; ok {
						stack_drape.texture = Stack_Drape_Texture{stack.texture, stack.side}
						stack_drape.size = stack.side
						stack_drape.drawn = stack.drawn
						slot = nil
					}
					append(&drape.stacks, stack_drape)
				}
				retired_drape_destroy(&restored)
			}
			drape.target_size = drape_size_for_span(cover.tile_size, pixel_ratio, span, current, max_texture_size)
		}
		for index in stacks ..< len(drape.stacks) {
			stack_drape_destroy(&drape.stacks[index])
		}
		had := len(drape.stacks)
		resize(&drape.stacks, stacks)
		for index in had ..< stacks {
			drape.stacks[index] = stack_drape_default(self.allocator)
		}
		for &stack in drape.stacks {
			support.destroy_all(stack.key.layers[:], layer_key_destroy)
			clear(&stack.key.layers)
			clear(&stack.key.tiles)
			support.arc_release(stack.key.global_state)
			stack.key.global_state = nil
			stack.key.paint = nil
			stack.key.bearing = nil
			stack.key.lit = false
			stack.key.blend_light = nil
			stack.key.has_transition = false
			stack.by_zoom = false
			stack.crossfading = false
			stack.zoom_deferred = false
			stack.size_deferred = false
			stack.budget_deferred = false
			stack_drape_destroy_stand_in(&stack)
		}
		append(&self.drapes, drape)
	}
	// Keep dropped tiles' textured drapes in `retired` as candidate
	// ancestor stand-ins for any newly entered child tiles this frame, which
	// `drapes_choose` moves into `cached` where none samples them, or
	// recycle their textures into `pool` when stacks changed / undrawn.
	if prev_stacks == stacks {
		for &dropped in kept {
			retired := Retired_Drape {
				tile        = dropped.tile,
				target_size = dropped.target_size,
				stacks      = make([dynamic]Maybe(Retired_Stack), 0, len(dropped.stacks), self.allocator),
			}
			any_ := false
			for &stack in dropped.stacks {
				slot: Maybe(Retired_Stack)
				if texture, textured := stack.texture.?; textured {
					if drawn, ok := stack.drawn.?; ok {
						slot = Retired_Stack {
							texture = texture.texture,
							side    = texture.size,
							drawn   = drawn,
						}
						stack.drawn = nil
						any_ = true
					} else {
						recycle_into(&self.pool, texture.texture, texture.size)
					}
					stack.texture = nil
				}
				append(&retired.stacks, slot)
				stack_drape_destroy(&stack)
			}
			drape_destroy(&dropped)
			if !any_ {
				retired_drape_destroy(&retired)
				continue
			}
			existing: ^Retired_Drape
			for &candidate in self.retired {
				if candidate.tile == retired.tile {
					existing = &candidate
					break
				}
			}
			if existing != nil {
				replaced := existing^
				existing^ = retired
				retired_drape_recycle(&replaced, &self.pool)
			} else {
				append(&self.retired, retired)
			}
		}
	} else {
		for &dropped in kept {
			for &stack in dropped.stacks {
				stack_drape_recycle_texture(&stack, &self.pool)
				stack_drape_destroy(&stack)
			}
			drape_destroy(&dropped)
		}
	}
	clear(&self.tiles)
	for drape in self.drapes {
		append(&self.tiles, drape.tile)
	}
	slice.sort_by_cmp(self.tiles[:], overscaled_tile_id_cmp)
	resize(&self.tiles, len(slice.unique(self.tiles[:])))
}

// Empties `drapes`, whose textures go into `pool`.
@(private = "file")
retired_drapes_recycle :: proc(drapes: ^[dynamic]Retired_Drape, pool: ^[dynamic]Stack_Drape_Texture) {
	for &drape in drapes {
		retired_drape_recycle(&drape, pool)
	}
	clear(drapes)
}

// Takes the drapes of `tile`, if it left the cover with some, out of `cached` or
// `retired`. The caller owns the result, and frees it with
// `retired_drape_destroy`.
@(private = "file", require_results)
drapes_take_offscreen :: proc(self: ^Drapes, tile: Overscaled_Tile_ID) -> (drape: Retired_Drape, ok: bool) {
	for candidate, index in self.cached {
		if candidate.tile == tile {
			ordered_remove(&self.cached, index)
			return candidate, true
		}
	}
	for candidate, index in self.retired {
		if candidate.tile == tile {
			unordered_remove(&self.retired, index)
			return candidate, true
		}
	}
	return
}

// Adds `entry` to `cached` as the last to leave the cover, with what `cached` has
// of its tile's other stacks. Takes ownership of `entry`; the textures that it
// replaces go into the pool.
@(private = "file")
drapes_cache :: proc(self: ^Drapes, entry: Retired_Drape) {
	entry := entry
	for &candidate, index in self.cached {
		if candidate.tile != entry.tile {
			continue
		}
		existing := candidate
		ordered_remove(&self.cached, index)
		if len(existing.stacks) == len(entry.stacks) {
			for &slot, i in entry.stacks {
				if slot == nil {
					slot, existing.stacks[i] = existing.stacks[i], nil
				}
			}
		}
		retired_drape_recycle(&existing, &self.pool)
		break
	}
	append(&self.cached, entry)
}

// Moves the textures of the drapes longest out of view into the pool, until the
// textures of `cached` hold at most `budget` bytes.
@(private = "file")
drapes_evict_cached :: proc(self: ^Drapes, budget: u64) {
	total: u64
	for &entry in self.cached {
		total = intrinsics.saturating_add(total, retired_drape_bytes(&entry))
	}
	evicted := 0
	for &entry in self.cached {
		if total <= budget {
			break
		}
		total = intrinsics.saturating_sub(total, retired_drape_bytes(&entry))
		retired_drape_recycle(&entry, &self.pool)
		evicted += 1
	}
	remove_range(&self.cached, 0, evicted)
}

// The bytes of the drapes' textures.
@(private = "file", require_results)
retired_drape_bytes :: proc(self: ^Retired_Drape) -> u64 {
	bytes_: u64
	for slot in self.stacks {
		stack := slot.? or_continue
		bytes_ = intrinsics.saturating_add(bytes_, texture_bytes(stack.side))
	}
	return bytes_
}

// Drops a retired ancestor but for its textures, which go into `pool`.
@(private = "file")
retired_drape_recycle :: proc(self: ^Retired_Drape, pool: ^[dynamic]Stack_Drape_Texture) {
	for &slot in self.stacks {
		retired_slot_recycle(&slot, pool)
	}
	retired_drape_destroy(self)
}

// Drops those of `drapes` without a texture.
@(private = "file")
retired_drapes_prune :: proc(drapes: ^[dynamic]Retired_Drape) {
	kept := 0
	for &drape in drapes {
		textured := false
		for slot in drape.stacks {
			textured ||= slot != nil
		}
		if textured {
			drapes[kept] = drape
			kept += 1
		} else {
			retired_drape_destroy(&drape)
		}
	}
	resize(drapes, kept)
}

// Empties a retired ancestor's slot, whose texture, if any, goes into `pool`.
@(private = "file")
retired_slot_recycle :: proc(slot: ^Maybe(Retired_Stack), pool: ^[dynamic]Stack_Drape_Texture) {
	if stack, ok := &slot.?; ok {
		recycle_into(pool, stack.texture, stack.side)
		stack.texture = {}
		retired_stack_destroy(stack)
	}
	slot^ = nil
}

// The drape lets go of its texture, if it has one, which goes into `pool`.
@(private = "file")
stack_drape_recycle_texture :: proc(self: ^Stack_Drape, pool: ^[dynamic]Stack_Drape_Texture) {
	if texture, ok := self.texture.?; ok {
		self.texture = nil
		recycle_into(pool, texture.texture, texture.size)
	}
}

// How many stacks the drapes of each tile are of.
@(private, require_results)
drapes_stacks :: proc(self: ^Drapes) -> int {
	return len(self.drapes[0].stacks) if len(self.drapes) > 0 else 0
}

// Adds `layer`, a layer of `stack` that drapes, which draws from
// `source`, to the key of every drape of the stack. The stack's layers
// come in drawing order. A stack that the surface `lit` holds what
// doesn't turn with the map.
@(private)
drapes_key_layer :: proc(
	self: ^Drapes,
	stack: int,
	layer: ^Render_Layer,
	source: Maybe(Frame_Source_Tiles),
	lit: bool,
	blend_light: Maybe([4]f32),
) {
	base := render_layer_base(layer)
	by_bearing := !lit && base.evaluation.drapes_by_bearing
	by_zoom := !lit && base.evaluation.drapes_by_zoom
	transitioning := render_layer_has_transition(layer) || !is_idle(render_layer_repaint(layer))
	crossfading := render_layer_has_crossfade(layer)
	source_, has_source := source.?
	found, has_found := render_layer_found(layer).?
	for &drape in self.drapes {
		if stack >= len(drape.stacks) {
			continue
		}
		stack_drape := &drape.stacks[stack]
		key := &stack_drape.key
		start := len(key.tiles)
		// What the layer draws of each tile it draws the drape from, without
		// what makes no difference to the drape, such as the tiles' order by
		// their distance from the camera.
		if has_source && has_found {
			stamps := frame_source_tiles_stamps(
				source_,
				found,
				overscaled_tile_id_to_unwrapped(drape.tile),
				self.globe,
			)
			for stamp in frame_source_tiles_stamps_next(&stamps) {
				append(&key.tiles, stamp)
			}
			canonicalize_layer_tiles(&key.tiles, start, self.globe)
		}
		if by_bearing {
			key.bearing = -view_bearing_rad(&drape.transform.view)
		}
		key.lit = lit
		key.blend_light = blend_light
		key.has_transition ||= transitioning
		stack_drape.by_zoom ||= by_zoom
		stack_drape.crossfading ||= crossfading
		append(
			&key.layers,
			Layer_Key {
				style = mln_style.erased_layer_style_retain(base.style),
				evaluated = erased_evaluated_layer_retain(base.evaluated_properties),
				passes = base.passes,
				tiles = len(key.tiles) - start,
				resources = render_layer_paint_resources_revision(layer),
			},
		)
	}
}

// Leaves out those of the tiles from `start` on, a layer's in a drape, that
// neither draw, fade nor cover part of a tile that draws, and sorts the others.
@(private)
canonicalize_layer_tiles :: proc(tiles: ^[dynamic]Tile_Stamp, start: int, globe: bool) {
	layer_tiles := tiles[start:]
	active := false
	min_bucket_z := max(u8)
	for stamp in layer_tiles {
		active ||= stamp.fading || stamp.bucket != nil
		if stamp.bucket != nil {
			min_bucket_z = min(min_bucket_z, stamp.tile.canonical.z)
		}
	}
	if !active {
		resize(tiles, start)
		return
	}
	if len(layer_tiles) == 1 {
		return
	}
	// Whether a tile above `stamp`'s has a bucket, and so clips to it.
	clips :: proc(layer_tiles: []Tile_Stamp, stamp: Tile_Stamp, globe: bool) -> bool {
		for other in layer_tiles {
			if other.bucket != nil &&
			   (globe || other.tile.wrap == stamp.tile.wrap) &&
			   mln_style.canonical_tile_id_is_child_of(stamp.tile.canonical, other.tile.canonical) {
				return true
			}
		}
		return false
	}
	// Tiles with a bucket only move towards `start`, so `clips` finds them all
	// while the others go.
	kept := 0
	for stamp in layer_tiles {
		if stamp.bucket != nil ||
		   stamp.fading ||
		   (stamp.tile.canonical.z > min_bucket_z && clips(layer_tiles, stamp, globe)) {
			layer_tiles[kept] = stamp
			kept += 1
		}
	}
	resize(tiles, start + kept)
	support.sort_unstable_by_cmp(tiles[start:], proc(a, b: Tile_Stamp) -> slice.Ordering {
		if order := overscaled_tile_id_cmp(a.tile, b.tile); order != .Equal {
			return order
		}
		return slice.cmp(a.source_wrap, b.source_wrap)
	})
}

// Settles the side of each tile's drapes and chooses the drapes whose
// draws the frame's layers update, once every draped layer gave its
// key, with the frame's `parameters`.
//
// Each tile's drapes take the side that its span calls for, lowered where the drapes
// that hold a texture, and the depth and stencil of each side, would
// hold more than the byte cap (`cap_sizes_with_lit`). The cap counts the
// drapes that have a texture and keep their key, and those whose key
// changed, which may draw something. A drape updates where its key
// differs from the one it was drawn from, or it has a texture of another
// side than its tile's.
//
// Borrows `global_state`; each key takes a reference of its own.
@(private)
drapes_choose :: proc(
	self: ^Drapes,
	parameters: ^Paint_Parameters,
	global_state: ^mln_style.Shared_Global_State_Map,
	time_point: Maybe(time.Tick),
	allow_defer: bool,
) {
	camera := camera_stamp_of(&parameters.transform_params.view)
	zoom := camera.zoom
	prev_camera, has_prev_camera := self.last_camera.?
	zoom_moved := has_prev_camera && prev_camera.zoom != zoom
	camera_moved := has_prev_camera && prev_camera != camera
	if zoom_moved {
		self.last_zoom_moved_at = time_point
	}
	if camera_moved {
		self.last_camera_moved_at = time_point
	}
	// Keep zoom- and size-deferred drapes deferred across brief gaps between
	// input updates (< ZOOM_SETTLE_DELAY), unless `camera_moving` just dropped
	// from true to false (gesture/animation ended: refine immediately).
	settling :: proc(last_moved_at, time_point: Maybe(time.Tick)) -> bool {
		now := time_point.? or_return
		last := last_moved_at.? or_return
		return time.tick_diff(last, now) < ZOOM_SETTLE_DELAY
	}
	motion_ended := self.was_camera_moving && !parameters.camera_moving
	within_settle := !motion_ended && self.zoom_changing && settling(self.last_zoom_moved_at, time_point)
	within_camera_settle := !motion_ended && self.camera_changing && settling(self.last_camera_moved_at, time_point)
	active_zoom := !motion_ended && (parameters.camera_moving || self.zoom_changing if zoom_moved else within_settle)
	active_camera :=
		!motion_ended && (parameters.camera_moving || self.camera_changing if camera_moved else within_camera_settle)
	if !active_zoom {
		self.last_zoom_moved_at = nil
	}
	if !active_camera {
		self.last_camera_moved_at = nil
	}
	zooming := allow_defer && active_zoom
	moving := allow_defer && active_camera
	stagger :=
		allow_defer &&
		(parameters.camera_moving || self.camera_changing || self.zoom_changing || !is_idle(self.repaint))
	self.was_camera_moving = parameters.camera_moving
	self.zoom_changing = (zoom_moved && !motion_ended) || within_settle
	self.camera_changing = (camera_moved && !motion_ended) || within_camera_settle
	self.last_camera = camera
	self.last_time_point = time_point
	if camera_moved {
		if now, timed := time_point.?; timed {
			self.pool_deadline = time.tick_add(now, ZOOM_SETTLE_DELAY)
			self.cache_deadline = time.tick_add(now, CACHE_IDLE_DELAY)
		} else {
			self.pool_deadline = nil
			self.cache_deadline = nil
		}
	}
	self.repaint = Repaint_Idle{}

	// Rank tiles nearest-to-view-center in normalized world coordinates so
	// the per-frame budget favors nearer tiles even on mixed-LOD or wrapped
	// covers, while leaving `self.drapes` in `cover.tiles` order.
	center := view_center_world(&parameters.transform_params.view)
	Ranking :: struct {
		drapes: []Drape,
		center: [2]f64,
		globe:  bool,
	}
	ranking := Ranking {
		drapes = self.drapes[:],
		center = center,
		globe  = self.globe,
	}
	n := len(self.drapes)
	order := make([]int, n, context.temp_allocator)
	for &tile_idx, i in order {
		tile_idx = i
	}
	mln_style.sort_indices_by(order, proc(a, b: int, ranking: ^Ranking) -> slice.Ordering {
			return support.total_cmp(
				tile_distance_sq(ranking.drapes[a].tile, ranking.center, ranking.globe),
				tile_distance_sq(ranking.drapes[b].tile, ranking.center, ranking.globe),
			)
		}, &ranking)

	budget := MAX_DRAPES_PER_FRAME
	held_plain := make([]int, n, context.temp_allocator)
	held_lit := make([]int, n, context.temp_allocator)
	live_plain := make([]int, n, context.temp_allocator)
	live_lit := make([]int, n, context.temp_allocator)
	for tile_idx in order {
		tile_drape := &self.drapes[tile_idx]
		paint: Maybe(mln_gfx.Global_Paint_Params_UBO)
		for &drape in tile_drape.stacks {
			if drape.by_zoom {
				paint = drape_paint_params(&tile_drape.transform)
				break
			}
		}
		for &drape, stack_idx in tile_drape.stacks {
			support.arc_release(drape.key.global_state)
			drape.key.global_state = support.arc_clone(global_state)
			drape.key.paint = paint if drape.by_zoom else nil
			drape.key.zoom = zoom
			drawn, was_drawn := &drape.drawn.?
			exact := was_drawn && drape_key_same(&drape.key, drawn)
			zoom_defer := !exact && zooming && was_drawn && drape_key_same_except_zoom(&drape.key, drawn)
			tiles_changed := was_drawn && !slice.equal(drape.key.tiles[:], drawn.tiles[:])
			budget_defer := false
			if exact || zoom_defer {
				// Kept.
			} else if allow_defer && drape.texture == nil && !was_drawn {
				// Brand-new drape with a compatible ancestor out of the cover:
				// render progressively while sampling the ancestor sub-rect.
				ancestor, ancestor_tile, coords := drapes_best_ancestor(self, tile_drape.tile, stack_idx, &drape.key)
				if ancestor != nil {
					if budget > 0 {
						budget -= 1
					} else {
						stack_drape_destroy_stand_in(&drape)
						drape.stand_in = Stack_Drape_Stand_In {
							texture      = store_shared_clone(&ancestor.texture),
							uv_transform = coords,
							tile_id      = ancestor_tile,
						}
						budget_defer = true
					}
				} else {
					// A brand-new drape with no ancestor stand-in
					// (e.g. zooming out to parent tiles or panning onto new
					// ground) has nothing to display if deferred, so draw
					// it immediately while still counting it against this
					// frame's stagger budget.
					budget = max(budget - 1, 0)
				}
			} else if allow_defer &&
			   (stagger || tiles_changed || drape.crossfading) &&
			   drape.texture != nil &&
			   was_drawn &&
			   drape_key_can_stand_in(&drape.key, drawn) {
				if budget > 0 {
					budget -= 1
				} else {
					budget_defer = true
				}
			} else {
				budget = max(budget - 1, 0)
			}
			drape.zoom_deferred = zoom_defer
			drape.budget_deferred = budget_defer
			kept := exact || zoom_defer || budget_defer
			drape.updated = !kept
			live := !kept || drape.texture != nil
			// Count waiting stand-in children in `held` too so `cap_sizes_with_lit`
			// stays stable as they drain instead of shrinking active drapes
			// on later frames.
			reserved := live || drape.stand_in != nil
			if drape.key.lit {
				live_lit[tile_idx] += int(live)
				held_lit[tile_idx] += int(reserved)
			} else {
				live_plain[tile_idx] += int(live)
				held_plain[tile_idx] += int(reserved)
			}
		}
	}
	sizes := make([]u32, n, context.temp_allocator)
	for &drape, i in self.drapes {
		sizes[i] = drape.target_size
	}
	cap_sizes_with_lit(sizes, held_plain, held_lit, self.largest_lit, self.byte_cap)
	// Keep in `retired` the textures that a stand-in samples, and in `cached`
	// the others, and drop all stand-ins only if the textures and attachments
	// that actually coexist this frame (`live` + `retired_bytes`) would exceed
	// `byte_cap`. `held` already counts waiting children, so `sizes` remains
	// unchanged. `cached` takes what is left, so it goes before the drapes of
	// the view shrink.
	for index := 0; index < len(self.cached); {
		if drapes_stands_in(self, self.cached[index].tile) {
			append(&self.retired, self.cached[index])
			ordered_remove(&self.cached, index)
		} else {
			index += 1
		}
	}
	retired_bytes: u64
	for &ancestor in self.retired {
		out_of_view := Retired_Drape {
			tile        = ancestor.tile,
			target_size = ancestor.target_size,
		}
		for &slot, stack_idx in ancestor.stacks {
			stack := slot.? or_continue
			if drapes_stands_in(self, ancestor.tile, stack_idx) {
				retired_bytes = intrinsics.saturating_add(retired_bytes, texture_bytes(stack.side))
				continue
			}
			if out_of_view.stacks == nil {
				out_of_view.stacks = make([dynamic]Maybe(Retired_Stack), len(ancestor.stacks), self.allocator)
			}
			out_of_view.stacks[stack_idx], slot = stack, nil
		}
		if out_of_view.stacks != nil {
			drapes_cache(self, out_of_view)
		}
	}
	live_bytes := held_bytes_with_lit(sizes, live_plain, live_lit, self.largest_lit)
	if self.byte_cap < max(u64) &&
	   retired_bytes > 0 &&
	   intrinsics.saturating_add(live_bytes, retired_bytes) > self.byte_cap {
		for &drape in self.drapes {
			for &stack in drape.stacks {
				if stack.stand_in != nil {
					stack_drape_destroy_stand_in(&stack)
					stack.budget_deferred = false
					stack.updated = true
				}
			}
		}
		retired_drapes_recycle(&self.retired, &self.pool)
		retired_bytes = 0
	} else {
		retired_drapes_prune(&self.retired)
	}
	under_cap := self.byte_cap < max(u64)
	cache_budget := MAX_CACHED_DRAPE_BYTES
	if under_cap {
		used := intrinsics.saturating_add(live_bytes, retired_bytes)
		cache_budget = min(intrinsics.saturating_sub(self.byte_cap, used), cache_budget)
	}
	drapes_evict_cached(self, cache_budget)
	// The side that new drapes take while the camera moves.
	min_motion_side := max(min(u32(self.tile_size) * 2, self.max_texture_size), 1)
	any_budget_deferred := false
	any_zoom_deferred := false
	any_size_deferred := false
	for tile_idx in order {
		size := sizes[tile_idx]
		drape := &self.drapes[tile_idx]
		drape.size = size
		for &stack in drape.stacks {
			stack_size := min(size, self.largest_lit) if stack.key.lit else size
			stack.size = stack_size
			if texture, textured := stack.texture.?; textured && texture.size != stack_size && !stack.updated {
				// Shrinking under a byte cap must happen immediately to stay
				// within it. Otherwise a drape keeps its side while the camera
				// moves, as a tile's span can go back and forth over the edge
				// between two sides, and then takes its own behind the
				// per-frame budget.
				if under_cap && texture.size > stack_size {
					stack.updated = true
				} else if moving {
					stack.size_deferred = true
				} else if allow_defer && stagger {
					if budget > 0 {
						budget -= 1
						stack.updated = true
					} else {
						stack.budget_deferred = true
					}
				} else {
					stack.updated = true
				}
			}
			// A drape that draws while the camera moves takes no more than the
			// side of a screen of a ratio of 1, where it has no larger texture
			// yet: four times the texels wait until the camera rests.
			if stack.updated && moving && !stack.key.lit && stack_size > min_motion_side {
				if texture, textured := stack.texture.?; !textured || texture.size <= min_motion_side {
					stack.size = min_motion_side
					stack.size_deferred = true
				}
			}
			if stack.updated {
				stack.zoom_deferred = false
				stack.budget_deferred = false
				stack_drape_destroy_stand_in(&stack)
				drape_layers_clear(&stack.previous)
				stack.previous, stack.layers = stack.layers, stack.previous
			}
			any_budget_deferred ||= stack.budget_deferred
			any_zoom_deferred ||= stack.zoom_deferred
			any_size_deferred ||= stack.size_deferred
		}
	}
	if any_budget_deferred {
		self.repaint = Repaint_Now{}
	} else if any_zoom_deferred || any_size_deferred {
		if now, timed := time_point.?; timed {
			moved_at := now
			if any_zoom_deferred {
				moved_at = self.last_zoom_moved_at.? or_else now
			}
			if any_size_deferred {
				camera_moved_at := self.last_camera_moved_at.? or_else now
				if !any_zoom_deferred || time.tick_diff(camera_moved_at, moved_at) > 0 {
					moved_at = camera_moved_at
				}
			}
			self.repaint = Repaint_At(time.tick_add(moved_at, ZOOM_SETTLE_DELAY))
		} else {
			self.repaint = Repaint_Now{}
		}
	} else {
		self.repaint = Repaint_Idle{}
	}
}

// The drape of the stack `stack_idx` that can stand in for one of `tile` that
// would be drawn from `key`: of the ancestors out of the cover that have one,
// the deepest's, with its tile and where `tile` is in it; nil for none.
// Borrowed: valid until `retired` or `cached` changes.
@(private = "file", require_results)
drapes_best_ancestor :: proc(
	self: ^Drapes,
	tile: Overscaled_Tile_ID,
	stack_idx: int,
	key: ^Drape_Key,
) -> (
	best: ^Retired_Stack,
	best_tile: Overscaled_Tile_ID,
	best_coords: [4]f32,
) {
	for ancestors in ([2][]Retired_Drape{self.retired[:], self.cached[:]}) {
		for &ancestor in ancestors {
			coords := ancestor_drape_coords(tile, ancestor.tile, self.globe) or_continue
			if stack_idx >= len(ancestor.stacks) {
				continue
			}
			stack := (&ancestor.stacks[stack_idx].?) or_continue
			if !drape_key_can_stand_in(key, &stack.drawn) {
				continue
			}
			// The last of the deepest.
			if best == nil || ancestor.tile.canonical.z >= best_tile.canonical.z {
				best, best_tile, best_coords = stack, ancestor.tile, coords
			}
		}
	}
	return best, best_tile, best_coords
}

// Whether a drape of the stack `stack_idx`, or of any stack for nil, samples the
// drape of `tile`, which left the cover, as its stand-in.
@(private = "file", require_results)
drapes_stands_in :: proc(self: ^Drapes, tile: Overscaled_Tile_ID, stack_idx: Maybe(int) = nil) -> bool {
	for drape in self.drapes {
		for stack, index in drape.stacks {
			if stack_idx != nil && stack_idx != index {
				continue
			}
			if stand_in, ok := stack.stand_in.?; ok && stand_in.tile_id == tile {
				return true
			}
		}
	}
	return false
}

// Makes the draws of `layer`, a layer of `stack` that drapes, in every
// drape of the stack that `drapes_choose` chose, with the
// drape's `parameters` and `source`, in drawing order.
@(private)
drapes_update_layer :: proc(
	self: ^Drapes,
	stack: int,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	layer: ^Render_Layer,
	source: Maybe(Frame_Source_Tiles),
	stores: Frame_Stores,
) {
	style := mln_style.erased_layer_style_retain(render_layer_base(layer).style)
	defer mln_style.erased_layer_style_release(style)
	was_idle := is_idle(render_layer_repaint(layer))
	for &drape in self.drapes {
		if stack >= len(drape.stacks) || !drape.stacks[stack].updated {
			continue
		}
		stack_drape := &drape.stacks[stack]
		// What was made for another style of the layer goes, as the
		// layer's own draws do.
		kept: Drape_Layer
		for candidate, index in stack_drape.previous {
			if candidate.style == style {
				kept = candidate
				unordered_remove(&stack_drape.previous, index)
				break
			}
		}
		if kept.style == nil {
			kept = Drape_Layer {
				style = mln_style.erased_layer_style_retain(style),
				draws = draws_default(self.allocator),
			}
		}
		drape_parameters := paint_parameters_drape(
			parameters,
			&drape.transform,
			&drape.clip_masks,
			nil,
			{stack_drape.size, stack_drape.size},
			drape_key_target(&stack_drape.key),
		)
		defer paint_parameters_destroy(&drape_parameters)
		drape_tile := Drape_Tile {
			tile   = drape.tile,
			globe  = self.globe,
			tiles  = self.tiles[:],
			stores = stores,
		}
		render_layer_update_drape_draws(layer, gpu, &drape_parameters, source, drape_tile, &kept.draws)
		append(&stack_drape.layers, kept)
	}
	if was_idle && !is_idle(render_layer_repaint(layer)) {
		drapes_mark_repainting(self, stack)
	}
}

// A layer can first request a repaint in prepare, after this frame's
// stand-ins were chosen. Keep those textures for this frame, but prevent
// them from standing in for the layer's next evaluation.
@(private)
drapes_mark_repainting :: proc(self: ^Drapes, stack: int) {
	for &drape in self.drapes {
		if stack >= len(drape.stacks) {
			continue
		}
		slot := &drape.stacks[stack]
		if slot.updated {
			slot.key.has_transition = true
		} else if drawn, ok := &slot.drawn.?; ok {
			drawn.has_transition = true
		}
	}
	for ancestors in ([2][]Retired_Drape{self.retired[:], self.cached[:]}) {
		for &ancestor in ancestors {
			if stack >= len(ancestor.stacks) {
				continue
			}
			if slot, ok := &ancestor.stacks[stack].?; ok {
				slot.drawn.has_transition = true
			}
		}
	}
}

// Ends the frame's update of the drapes: what they kept of layers that
// no longer drape in their stack goes. An updated drape whose layers draw
// something has a texture of its stack's side, recycled from the pool or
// made in the stores of `context_`, which it draws again; one whose layers
// draw nothing lets go of its texture and draws no pass.
@(private)
drapes_finish_update :: proc(self: ^Drapes, context_: ^Draw_Context) {
	pool_len_before := len(self.pool)
	for &tile_drape in self.drapes {
		for &drape in tile_drape.stacks {
			drape_layers_clear(&drape.previous)
			if !drape.updated {
				continue
			}
			draws := false
			for &layer in drape.layers {
				for &group in draws_groups(&layer.draws) {
					draws ||= group_draws(&group)
				}
			}
			texture, textured := &drape.texture.?
			format := drape_key_format(&drape.key)
			if !draws {
				stack_drape_recycle_texture(&drape, &self.pool)
				drape.updated = false
				stack_drape_set_drawn(&drape, self.allocator)
			} else if !textured || texture.size != drape.size || !has_format(context_, &texture.texture, format) {
				stack_drape_recycle_texture(&drape, &self.pool)
				drape.texture = Stack_Drape_Texture {
					texture = take_or_create_texture(&self.pool, context_, drape.size, format),
					size    = drape.size,
				}
			}
		}
	}
	if len(self.pool) != pool_len_before {
		if now, timed := self.last_time_point.?; timed {
			self.pool_deadline = time.tick_add(now, ZOOM_SETTLE_DELAY)
		} else {
			self.pool_deadline = nil
		}
	}
	if !(self.was_camera_moving || self.camera_changing || self.zoom_changing || !is_idle(self.repaint)) {
		drapes_clear_pool(self)
		self.pool_deadline = nil
	} else {
		drapes_trim_pool(self)
	}
	// The drapes of tiles out of view go once the camera has been at rest, or at
	// once without a clock to tell when.
	if len(self.cached) == 0 {
		self.cache_deadline = nil
	} else if now, timed := self.last_time_point.?; timed {
		deadline := self.cache_deadline.? or_else time.tick_add(now, CACHE_IDLE_DELAY)
		self.cache_deadline = deadline
		if !self.camera_changing && !self.zoom_changing && time.tick_diff(deadline, now) >= 0 {
			drapes_clear_cached(self)
		} else {
			switch requested in self.repaint {
			case Repaint_Idle:
				self.repaint = Repaint_At(deadline)
			case Repaint_At:
				if time.tick_diff(deadline, time.Tick(requested)) > 0 {
					self.repaint = Repaint_At(deadline)
				}
			case Repaint_Now:
			}
		}
	} else if is_idle(self.repaint) {
		drapes_clear_cached(self)
	}
}

// Keeps the pooled textures within the byte cap while the map moves, and drops
// them once it rests, for which it asks for a repaint.
@(private = "file")
drapes_trim_pool :: proc(self: ^Drapes) {
	// Keep pooled textures within the configured byte cap.
	if self.byte_cap < max(u64) && len(self.pool) > 0 {
		sides := make([dynamic]u32, context.temp_allocator)
		used: u64
		for drape in self.drapes {
			for stack in drape.stacks {
				texture := stack.texture.? or_continue
				used = intrinsics.saturating_add(used, texture_bytes(texture.size))
				if !slice.contains(sides[:], texture.size) {
					append(&sides, texture.size)
				}
			}
		}
		for drapes in ([2][]Retired_Drape{self.retired[:], self.cached[:]}) {
			for &drape in drapes {
				used = intrinsics.saturating_add(used, retired_drape_bytes(&drape))
			}
		}
		for side in sides {
			used = intrinsics.saturating_add(used, attachment_bytes({side, side}, DEPTH_STENCIL))
		}
		pooled: u64
		kept := 0
		for &texture in self.pool {
			bytes_ := texture_bytes(texture.size)
			held := intrinsics.saturating_add(intrinsics.saturating_add(used, pooled), bytes_)
			if held <= self.byte_cap {
				pooled = intrinsics.saturating_add(pooled, bytes_)
				self.pool[kept] = texture
				kept += 1
			} else {
				store_shared_destroy(&texture.texture)
			}
		}
		resize(&self.pool, kept)
	}
	if len(self.pool) == 0 {
		self.pool_deadline = nil
	} else if now, timed := self.last_time_point.?; timed {
		if self.pool_deadline == nil {
			self.pool_deadline = time.tick_add(now, ZOOM_SETTLE_DELAY)
		}
		deadline := self.pool_deadline.? or_else now
		if time.tick_diff(deadline, now) >= 0 {
			drapes_clear_pool(self)
			self.pool_deadline = nil
		} else if is_idle(self.repaint) {
			self.repaint = Repaint_At(deadline)
		}
	} else if is_idle(self.repaint) {
		drapes_clear_pool(self)
		self.pool_deadline = nil
	}
}

when ODIN_TEST {
	// A drape's tile and the meshes its draws draw.
	@(private)
	Drapes_Meshes_Result :: struct {
		tile_id: Overscaled_Tile_ID,
		meshes:  [dynamic]i64, // Owned.
	}

	// The meshes that the draws of each drape of `stack` that has a texture
	// draw, by their order (`objects_mesh_seq`), in the cover's order. Returns
	// memory from `allocator`: free each element's `meshes`, then the list,
	// with `delete`.
	@(private, require_results)
	drapes_meshes :: proc(self: ^Drapes, stack: int, allocator := context.allocator) -> []Drapes_Meshes_Result {
		results := make([dynamic]Drapes_Meshes_Result, allocator)
		for drape in self.drapes {
			if stack >= len(drape.stacks) || drape.stacks[stack].texture == nil {
				continue
			}
			meshes := make([dynamic]i64, allocator)
			for &layer in drape.stacks[stack].layers {
				for &group in draws_groups(&layer.draws) {
					for &draw in group.draws {
						append(&meshes, objects_mesh_seq(&draw.mesh))
					}
				}
			}
			append(&results, Drapes_Meshes_Result{drape.tile, meshes})
		}
		return results[:]
	}

	// A drape's tile and stack, of `drapes_textured` and `drapes_drawn`.
	@(private)
	Drapes_Textured_Result :: struct {
		tile_id: Overscaled_Tile_ID,
		stack:   int,
	}

	// The tile and stack of each drape that has a texture, in the cover's
	// order. Returns memory from `allocator`; free it with `delete`.
	@(private, require_results)
	drapes_textured :: proc(self: ^Drapes, allocator := context.allocator) -> []Drapes_Textured_Result {
		results := make([dynamic]Drapes_Textured_Result, allocator)
		for drape in self.drapes {
			for stack, index in drape.stacks {
				if stack.texture != nil {
					append(&results, Drapes_Textured_Result{drape.tile, index})
				}
			}
		}
		return results[:]
	}

	// The tile and stack of each drape that the last frame drew, in the
	// cover's order. Returns memory from `allocator`; free it with `delete`.
	@(private, require_results)
	drapes_drawn :: proc(self: ^Drapes, allocator := context.allocator) -> []Drapes_Textured_Result {
		results := make([dynamic]Drapes_Textured_Result, allocator)
		for drape in self.drapes {
			for stack, index in drape.stacks {
				if stack.updated && stack.texture != nil && stack.drawn != nil {
					append(&results, Drapes_Textured_Result{drape.tile, index})
				}
			}
		}
		return results[:]
	}

	// A drape's tile and the side its drapes take.
	@(private)
	Drapes_Sizes_Result :: struct {
		tile_id: Overscaled_Tile_ID,
		size:    u32,
	}

	// The tiles of the drapes and the side their drapes take. Returns memory
	// from `allocator`; free it with `delete`.
	@(private, require_results)
	drapes_sizes :: proc(self: ^Drapes, allocator := context.allocator) -> []Drapes_Sizes_Result {
		results := make([dynamic]Drapes_Sizes_Result, 0, len(self.drapes), allocator)
		for drape in self.drapes {
			append(&results, Drapes_Sizes_Result{drape.tile, drape.size})
		}
		return results[:]
	}

	// The side of a drape's texture.
	@(private)
	Drapes_Texture_Sides_Result :: struct {
		tile_id: Overscaled_Tile_ID,
		stack:   int,
		side:    u32,
	}

	// The tile, stack and side of each texture, in the cover's order. Returns
	// memory from `allocator`; free it with `delete`.
	@(private, require_results)
	drapes_texture_sides :: proc(self: ^Drapes, allocator := context.allocator) -> []Drapes_Texture_Sides_Result {
		results := make([dynamic]Drapes_Texture_Sides_Result, allocator)
		for drape in self.drapes {
			for stack, index in drape.stacks {
				texture := stack.texture.? or_continue
				append(&results, Drapes_Texture_Sides_Result{drape.tile, index, texture.size})
			}
		}
		return results[:]
	}

	// A drape's tile and stack, and the UV transform of its stand-in.
	@(private)
	Drapes_Stand_Ins_Result :: struct {
		tile_id:      Overscaled_Tile_ID,
		stack:        int,
		uv_transform: [4]f32,
	}

	// The tile, stack, and UV transform of each drape currently sampling a
	// retired ancestor stand-in texture, in the cover's order. Returns memory
	// from `allocator`; free it with `delete`.
	@(private, require_results)
	drapes_stand_ins :: proc(self: ^Drapes, allocator := context.allocator) -> []Drapes_Stand_Ins_Result {
		results := make([dynamic]Drapes_Stand_Ins_Result, allocator)
		for drape in self.drapes {
			for stack, index in drape.stacks {
				if stand_in, ok := stack.stand_in.?; ok {
					append(&results, Drapes_Stand_Ins_Result{drape.tile, index, stand_in.uv_transform})
				}
			}
		}
		return results[:]
	}

	// How many retired ancestor tiles are currently held for stand-ins.
	@(private, require_results)
	drapes_retired_count :: proc(self: ^Drapes) -> int {
		return len(self.retired)
	}
}

// The texture and UV transform of the drape of `stack` of the terrain
// tile `tile`: its own texture with identity UVs, or an ancestor stand-in
// texture with sub-rect UVs while the tile's own drape renders; false
// where the stack draws nothing in the tile. The texture is Borrowed: valid
// until the drapes change.
@(private, require_results)
drapes_texture :: proc(
	self: ^Drapes,
	stack: int,
	tile: Overscaled_Tile_ID,
) -> (
	texture: ^Texture,
	coords: [4]f32,
	ok: bool,
) {
	for &drape in self.drapes {
		if drape.tile != tile {
			continue
		}
		if stack >= len(drape.stacks) {
			return
		}
		stack_drape := &drape.stacks[stack]
		if own, drawn := &stack_drape.texture.?; drawn {
			return &own.texture, IDENTITY_DRAPE_COORDS, true
		}
		if stand_in, waiting := &stack_drape.stand_in.?; waiting {
			return &stand_in.texture, stand_in.uv_transform, true
		}
		return
	}
	return
}

// Makes the drapes that show the buckets in `changed`, which changed,
// draw again.
@(private)
drapes_mark_changed :: proc(self: ^Drapes, changed: ^Changed_Buckets) {
	for &tile_drape in self.drapes {
		for &drape in tile_drape.stacks {
			if drawn, ok := &drape.drawn.?; ok && drape_key_holds(drawn, changed) {
				stack_drape_destroy_drawn(&drape)
			}
		}
	}
	for drapes in ([2][]Retired_Drape{self.retired[:], self.cached[:]}) {
		for &retired in drapes {
			for &slot in retired.stacks {
				if stack, ok := &slot.?; ok && drape_key_holds(&stack.drawn, changed) {
					retired_stack_destroy(stack)
					slot = nil
				}
			}
		}
	}
	retired_drapes_prune(&self.cached)
	if len(self.cached) == 0 {
		self.cache_deadline = nil
	}
}

// Makes every drape draw again: what they show changed in a way that
// their keys don't tell, such as the style's images, or the frame that
// drew them failed.
@(private)
drapes_redraw :: proc(self: ^Drapes) {
	self.repaint = Repaint_Idle{}
	if deadline, ok := self.pool_deadline.?; ok && len(self.pool) > 0 {
		self.repaint = Repaint_At(deadline)
	}
	self.last_zoom_moved_at = nil
	self.last_camera_moved_at = nil
	support.destroy_all(self.retired[:], retired_drape_destroy)
	clear(&self.retired)
	drapes_clear_cached(self)
	for &tile_drape in self.drapes {
		for &drape in tile_drape.stacks {
			stack_drape_destroy_drawn(&drape)
			stack_drape_destroy_stand_in(&drape)
		}
	}
}

when ODIN_TEST {
	// How many textures are currently retained in the recycle pool.
	@(private, require_results)
	drapes_pooled_count :: proc(self: ^Drapes) -> int {
		return len(self.pool)
	}

	// Of how many tiles out of view there are drapes.
	@(private, require_results)
	drapes_cached_count :: proc(self: ^Drapes) -> int {
		return len(self.cached)
	}
}

// Counts in the rendering stats of `context_` the drapes whose textures
// are made, and the bytes of their textures (including those of tiles out of view
// and pooled ones, if still resident on the GPU) and of the depths, stencils and
// composites they draw with.
@(private)
drapes_count :: proc(self: ^Drapes, context_: ^Draw_Context) {
	// The bytes of the texture of `handle`, `ok` false where the GPU has none.
	made_bytes :: proc(context_: ^Draw_Context, handle: ^Texture) -> (bytes_: int, ok: bool) {
		texture := draw_context_texture(context_, handle)
		if texture == nil || texture.texture == nil {
			return 0, false
		}
		return texture2_d_bytes(texture), true
	}
	drapes, bytes_: int
	for &tile_drape in self.drapes {
		for &drape in tile_drape.stacks {
			texture := (&drape.texture.?) or_continue
			texture_bytes_ := made_bytes(context_, &texture.texture) or_continue
			drapes += 1
			bytes_ = intrinsics.saturating_add(bytes_, texture_bytes_)
		}
	}
	for &retired in self.retired {
		for &slot in retired.stacks {
			stack := (&slot.?) or_continue
			texture_bytes_ := made_bytes(context_, &stack.texture) or_continue
			drapes += 1
			bytes_ = intrinsics.saturating_add(bytes_, texture_bytes_)
		}
	}
	for &entry in self.cached {
		for &slot in entry.stacks {
			stack := (&slot.?) or_continue
			texture_bytes_ := made_bytes(context_, &stack.texture) or_continue
			bytes_ = intrinsics.saturating_add(bytes_, texture_bytes_)
		}
	}
	for &pooled in self.pool {
		texture_bytes_ := made_bytes(context_, &pooled.texture) or_continue
		bytes_ = intrinsics.saturating_add(bytes_, texture_bytes_)
	}
	depth_stencil, composite: u64
	for &targets in self.targets {
		if targets.depth_stencil != nil {
			depth_stencil += attachment_bytes({targets.side, targets.side}, DEPTH_STENCIL)
		}
		composite += layer_composite_bytes(&targets.layer_composite)
	}
	held := intrinsics.saturating_add(intrinsics.saturating_add(u64(bytes_), depth_stencil), composite)
	stats := &context_.device.stats.terrain
	stats.drapes = drapes
	stats.mem_drapes = int(min(held, u64(max(int))))
}

// Makes what the drapes that draw again draw with, and uploads the GPU
// objects of their draws and the masks of the tiles they clip to,
// through `gpu`, the context of `parameters`, the frame's. The drapes
// of a side share what they draw with, kept while a drape's texture has
// that side: a depth and stencil, made once one of them draws, and a
// layer composite, which takes the composited draw groups of those that
// draw again, and drops its textures where there are none.
@(private)
drapes_upload :: proc(self: ^Drapes, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	sides := make([dynamic]u32, context.temp_allocator)
	for drape in self.drapes {
		for stack in drape.stacks {
			texture := stack.texture.? or_continue
			append(&sides, texture.size)
		}
	}
	kept := 0
	for &targets in self.targets {
		if slice.contains(sides[:], targets.side) {
			self.targets[kept] = targets
			kept += 1
		} else {
			targets_destroy(&targets)
		}
	}
	resize(&self.targets, kept)
	for side in sides {
		if drapes_targets(self, side) == nil {
			append(&self.targets, Targets{side = side, layer_composite = layer_composite_default(self.allocator)})
		}
	}
	context_ := parameters.context_
	for &targets in self.targets {
		if targets.depth_stencil != nil || !drapes_redraw_at(self, targets.side) {
			continue
		}
		// The drapes of the side then fail to draw.
		depth_stencil, err := resources_device_attachment(
			&context_.device,
			gpu,
			"drape depth and stencil",
			{targets.side, targets.side},
			DEPTH_STENCIL,
		)
		if err == nil {
			targets.depth_stencil = depth_stencil
		} else {
			draw_context_fail(context_, draw_error_message("Making the drapes' depth and stencil failed", err))
		}
	}
	for &tile_drape in self.drapes {
		any_updated := false
		for drape in tile_drape.stacks {
			any_updated ||= drape.updated
		}
		if !any_updated {
			continue
		}
		for &drape in tile_drape.stacks {
			if !drape.updated {
				continue
			}
			groups := draw_groups_make(self.allocator)
			for &layer in drape.layers {
				draw_groups_add(&groups, draws_groups(&layer.draws))
			}
			draw_groups_finish(&groups)
			draw_groups_destroy(&drape.groups)
			drape.groups = groups
			for &layer in drape.layers {
				draws_upload(&layer.draws, gpu, context_, nil)
			}
		}
		// The masks of the tiles of every stack that draws again, which
		// their passes clip to in turn.
		clip_tiles := make([dynamic]Unwrapped_Tile_ID, context.temp_allocator)
		for drape in tile_drape.stacks {
			if drape.updated {
				append(&clip_tiles, ..drape.groups.clip_tiles[:])
			}
		}
		support.sort_unstable_by_cmp(clip_tiles[:], unwrapped_tile_id_cmp)
		masked := slice.unique(clip_tiles[:])
		projections := make([]mln_gfx.Projection_UBO, len(masked), context.temp_allocator)
		for tile, i in masked {
			data := transform_parameters_projection_data_for_tile(&tile_drape.transform, tile, false)
			projections[i] = projection_data_ubo(&data)
		}
		clip_masks_update(&tile_drape.clip_masks, gpu, context_, false, masked, projections)
	}
	for &targets in self.targets {
		composited := make([dynamic]Draw_Groups_Composited, context.temp_allocator)
		for &tile_drape in self.drapes {
			for &drape in tile_drape.stacks {
				if stack_drape_redraws_at(&drape, targets.side) {
					append(&composited, ..drape.groups.composited[:])
				}
			}
		}
		layer_composite_update(
			&targets.layer_composite,
			gpu,
			context_,
			{size = {targets.side, targets.side}, formats = Frame_Copy_Formats{color = COLOR}, sample_count = 1},
			composited[:],
		)
	}
}

// What the drapes of `side` texels draw with, or nil. Borrowed: valid until
// `targets` changes.
@(private = "file", require_results)
drapes_targets :: proc(self: ^Drapes, side: u32) -> ^Targets {
	for &targets in self.targets {
		if targets.side == side {
			return &targets
		}
	}
	return nil
}

// Whether the drape draws again into a texture of `side` texels a side.
@(private = "file", require_results)
stack_drape_redraws_at :: proc(self: ^Stack_Drape, side: u32) -> bool {
	texture := self.texture.? or_return
	return self.updated && texture.size == side
}

// Whether a drape draws again into a texture of `side` texels a side.
@(private = "file", require_results)
drapes_redraw_at :: proc(self: ^Drapes, side: u32) -> bool {
	for &tile_drape in self.drapes {
		for &drape in tile_drape.stacks {
			if stack_drape_redraws_at(&drape, side) {
				return true
			}
		}
	}
	return false
}

// Draws each drape that draws again into its texture, through `gpu`,
// the context of `parameters`, the frame's, outside any pass, after
// the targets of its layers' draws, and then its texture's mips: its layers'
// opaque draws front to back, then
// their translucent ones back to front, over transparent texels. A
// drape with a layer that blends in the shader draws into the layer
// composite's frame texture, which is then copied into its own. A drape
// that fails to draw fails the frame, and draws again in the next.
@(private)
drapes_render :: proc(self: ^Drapes, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	for &tile_drape in self.drapes {
		for &drape in tile_drape.stacks {
			if !drape.updated {
				continue
			}
			texture := (&drape.texture.?) or_continue
			stack_drape_destroy_drawn(&drape)
			// Without its side's depth and stencil, the upload said why.
			targets := drapes_targets(self, texture.size)
			if targets == nil {
				continue
			}
			depth_stencil := (&targets.depth_stencil.?) or_continue
			err := drape_render(&tile_drape, &drape, targets, depth_stencil.id, gpu, parameters)
			if message, failed := err.?; failed {
				draw_context_fail(parameters.context_, message)
				continue
			}
			stack_drape_set_drawn(&drape, self.allocator)
			parameters.context_.device.stats.terrain.drapes_drawn += 1
		}
	}
}

// Draws `drape`, a drape of `tile_drape` with a texture, with `targets`, whose
// depth and stencil is `depth_stencil`: the body of `drapes_render`'s loop.
// Returns why it failed, nil for success, in temp memory.
@(private = "file", require_results)
drape_render :: proc(
	tile_drape: ^Drape,
	drape: ^Stack_Drape,
	targets: ^Targets,
	depth_stencil: mln_gfx.Texture_Id,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
) -> Maybe(string) {
	texture, textured := &drape.texture.?
	if !textured {
		return nil
	}
	layer_composite := &targets.layer_composite
	size := mln_gfx.Size{texture.size, texture.size}
	// The targets of the layers' draws, which they sample.
	for &layer in drape.layers {
		draws_render_targets(&layer.draws, gpu, parameters)
	}
	color, color_err := draw_context_create_texture(parameters.context_, gpu, &texture.texture)
	if color_err != nil {
		return draw_error_message("Making a drape's texture failed", color_err)
	}
	clear_: mln_gfx.Load_Op(mln_gfx.Rgba) = {0.0, 0.0, 0.0, 0.0}
	format := drape_key_format(&drape.key)
	frame_texture, has_frame_texture := layer_composite_frame_texture_for(layer_composite, drape.groups.composited[:])
	pass := Open_Pass {
		label = "drape",
		color = mln_gfx.Color_Attachment{texture = frame_texture if has_frame_texture else color, load = clear_},
		// The side's depth and stencil, which only the drape's
		// pass reads.
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard),
		size = size,
		targets = {color = COLOR if has_frame_texture else format, depth_stencil = DEPTH_STENCIL, sample_count = 1},
	}
	// The layers above the lowest group that draws without depth
	// draw after the opaque pass, in their order.
	state := pass_state_make(
		.Opaque,
		layer_depth_layout_for_groups(drape.groups.count, false),
		mln_gfx.scissor_whole(size),
	)
	opaque_pass_cutoff: Maybe(u32)
	stencil_budget := 0
	new_pass_clears := parameters.context_.caps.stencil_clear == .New_Pass
	for &layer in drape.layers {
		for &group in draws_groups(&layer.draws) {
			step_opaque_cutoff(&opaque_pass_cutoff, group_bypasses_depth(&group))
			pass_state_account_group(&state, &group, layer_composite, &stencil_budget, new_pass_clears)
		}
	}
	state.opaque_pass_cutoff = opaque_pass_cutoff.? or_else 0
	drape_parameters := paint_parameters_drape(
		parameters,
		&tile_drape.transform,
		&tile_drape.clip_masks,
		layer_composite,
		size,
		drape_key_target(&drape.key),
	)
	outer, err := paint_parameters_enter_pass(&drape_parameters, gpu, pass, state)
	if err == nil {
		drape_draw_layers(drape, gpu, &drape_parameters)
		presented: mln_gfx.Gpu_Error
		if has_frame_texture {
			// It drew into the composite's frame texture: a drape whose frame
			// doesn't reach it failed, as one whose pass did.
			present := Open_Pass {
				label = "drape",
				color = mln_gfx.Color_Attachment{texture = color, load = clear_},
				size = size,
				targets = {color = format, sample_count = 1},
			}
			presented = paint_parameters_present_frame(&drape_parameters, gpu, present)
		}
		err = paint_parameters_leave_pass(&drape_parameters, gpu, outer)
		if err == nil {
			err = presented
		}
	}
	paint_parameters_destroy(&drape_parameters)
	if err == nil {
		err = draw_context_generate_mipmaps(parameters.context_, gpu, &texture.texture)
	}
	if err != nil {
		return draw_error_message("Drawing a drape failed", err)
	}
	return nil
}

// Draws a drape's layers in its open pass.
@(private = "file")
drape_draw_layers :: proc(drape: ^Stack_Drape, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	parameters.pass_state.pass = .Opaque
	parameters.pass_state.current_layer = 0
	#reverse for &layer in drape.layers {
		draws_render(&layer.draws, gpu, parameters, .Top_Down)
	}
	parameters.pass_state.pass = .Translucent
	parameters.pass_state.current_layer = u32(drape.groups.count) - 1 // Wraps where no layer draws.
	for &layer in drape.layers {
		draws_render(&layer.draws, gpu, parameters, .Bottom_Up)
	}
}

// Stores a dropped drape texture in `pool` for same-side reuse while below
// `MAX_POOLED_TEXTURES`, else drops it. Takes ownership of `texture`.
@(private = "file")
recycle_into :: proc(pool: ^[dynamic]Stack_Drape_Texture, texture: Texture, side: u32) {
	texture := texture
	if len(pool) < MAX_POOLED_TEXTURES {
		append(pool, Stack_Drape_Texture{texture, side})
	} else {
		store_shared_destroy(&texture)
	}
}

// Whether `texture`, of `context_`'s store, is of `format`.
@(private = "file", require_results)
has_format :: proc(context_: ^Draw_Context, texture: ^Texture, format: mln_gfx.Texture_Format) -> bool {
	stored := draw_context_texture(context_, texture)
	return stored != nil && stored.format == format
}

// Reuses a pooled drape texture of `side` texels and `format` if available,
// otherwise allocates a new one in `context_`. The caller owns the result.
@(private = "file", require_results)
take_or_create_texture :: proc(
	pool: ^[dynamic]Stack_Drape_Texture,
	context_: ^Draw_Context,
	side: u32,
	format: mln_gfx.Texture_Format,
) -> Texture {
	for &pooled, index in pool {
		if pooled.size == side && has_format(context_, &pooled.texture, format) {
			texture := pooled.texture
			unordered_remove(pool, index)
			return texture
		}
	}
	return drape_texture(context_, side, format)
}

// A drape's texture of `side` texels a side and `format`, made in `context_`'s store,
// mipmapped and sampled through its mips, anisotropically, clamped to its
// edges. The caller owns the result.
@(private = "file", require_results)
drape_texture :: proc(context_: ^Draw_Context, side: u32, format: mln_gfx.Texture_Format) -> Texture {
	texture := TEXTURE2_D_DEFAULT
	texture.size = {side, side}
	texture.format = format
	texture.render_target = true
	texture.mipmapped = true
	texture.sampler = {
		filter         = .Linear,
		wrap_u         = .Clamp,
		wrap_v         = .Clamp,
		max_anisotropy = MAX_ANISOTROPY,
		mipmapped      = true,
	}
	return draw_context_add_texture(context_, texture)
}
