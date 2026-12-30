package mln_plugins_debug_overlays

import "core:fmt"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The style layer type name for `Tile_Boundaries_Plugin`.
TILE_BOUNDARIES_LAYER_TYPE :: "org.maplibre.mlnrs.plugin.tile-boundaries"

@(private = "file")
SLOT_COLOR :: u32(0)
@(private = "file")
SLOT_WIDTH :: u32(1)
@(private = "file")
SLOT_LABEL_COLOR :: u32(2)
@(private = "file")
SLOT_LABEL_BACKGROUND_COLOR :: u32(3)

// Each entry is what `mln_plugin.property_desc_paint` returns for it, written
// out: `transitions` is true for colors and floats. Not written after start.
@(private = "file")
tile_boundaries_properties := [?]mln_plugin.Property_Desc {
	{
		name = "tile-boundaries-color",
		scope = .Paint,
		default = mln_plugin.Color{1.0, 0.0, 0.0, 1.0},
		transitions = true,
	},
	{
		name = "tile-boundaries-width",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
	{name = "tile-boundaries-label-color", scope = .Paint, default = mln_plugin.COLOR_BLACK, transitions = true},
	{
		name = "tile-boundaries-label-background-color",
		scope = .Paint,
		default = mln_plugin.Color{1.0, 1.0, 1.0, 0.75},
		transitions = true,
	},
}

// A tile's extent, in the units of its points.
@(private = "file")
EXTENT :: f64(8192.0)
// How many segments each edge of a tile is drawn in, which follow it where
// the projection or the terrain bends it.
@(private = "file")
EDGE_SEGMENTS :: u32(16)
// How wide a dot of a label's glyphs is, in pixels.
@(private = "file")
LABEL_DOT :: f32(2.0)
// How far a label is from its tile's corner, and its background reaches
// past its text, in pixels.
@(private = "file")
LABEL_OFFSET :: f32(4.0)
@(private = "file")
LABEL_PADDING :: f32(2.0)

// Layer plugin for `org.maplibre.mlnrs.plugin.tile-boundaries`: a layer of a
// source of any type that draws the edges of the tiles the source renders, and
// each tile's id at its top-left corner: `z/x/y`, then the zoom it draws at
// where that differs (`z15`), then its world copy where it isn't the first
// (`w1`). The zero value is ready to add.
Tile_Boundaries_Plugin :: struct {
	program: ^mln_plugin.Program, // Strong.
}

tile_boundaries_plugin_destroy :: proc(plugin: ^Tile_Boundaries_Plugin) {
	mln_plugin.program_destroy(plugin.program)
	plugin^ = {}
}

// Per-layer render-thread instance for `Tile_Boundaries_Plugin`.
Tile_Boundaries_Instance :: struct {
	meshes: Quad_Meshes, // Owned.
	quads:  Quads, // Owned.
}

tile_boundaries_instance_destroy :: proc(instance: ^Tile_Boundaries_Instance) {
	quad_meshes_destroy(&instance.meshes)
	quads_destroy(&instance.quads)
}

// The type of `Tile_Boundaries_Plugin`, which `register` adds. Not written
// after start.
tile_boundaries_plugin_type := mln_plugin.Layer_Plugin_Type(
	Tile_Boundaries_Plugin,
	Tile_Boundaries_Instance,
	struct {},
) {
	instance_type   = &tile_boundaries_instance_type,
	desc            = tile_boundaries_plugin_desc,
	init            = tile_boundaries_plugin_init,
	create_instance = tile_boundaries_plugin_create_instance,
	destroy         = tile_boundaries_plugin_destroy,
}

@(private = "file")
tile_boundaries_plugin_desc :: proc(plugin: ^Tile_Boundaries_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = TILE_BOUNDARIES_LAYER_TYPE,
		input = .Source_Tiles,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		properties = tile_boundaries_properties[:],
	}
}

@(private = "file")
tile_boundaries_plugin_init :: proc(
	plugin: ^Tile_Boundaries_Plugin,
	host: ^mln_plugin.Host,
) -> (
	err: mln_plugin.Error,
) {
	program := create_program(host, "TileBoundariesShader") or_return
	tile_boundaries_plugin_destroy(plugin)
	plugin.program = program
	return nil
}

@(private = "file")
tile_boundaries_plugin_create_instance :: proc(
	plugin: ^Tile_Boundaries_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Tile_Boundaries_Instance,
	err: mln_plugin.Error,
) {
	if plugin.program == nil {
		return {}, mln_plugin.error_invalid_state("TileBoundariesPlugin::init must run before create_instance")
	}
	return {
			meshes = Quad_Meshes {
				program = mln_plugin.program_clone(plugin.program),
				meshes = make([dynamic]^mln_plugin.Mesh),
				allocator = context.allocator,
			},
			quads = quads_default(),
		},
		nil
}

@(private, rodata)
tile_boundaries_instance_type := mln_plugin.Layer_Instance_Type(Tile_Boundaries_Instance, struct {}) {
	evaluate = tile_boundaries_instance_evaluate,
	prepare  = tile_boundaries_instance_prepare,
	destroy  = tile_boundaries_instance_destroy,
}

@(private = "file")
tile_boundaries_instance_evaluate :: proc(
	instance: ^Tile_Boundaries_Instance,
	cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}}
}

@(private = "file")
tile_boundaries_instance_prepare :: proc(
	instance: ^Tile_Boundaries_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) {
	evaluated := cx.evaluated
	color := mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_COLOR) or_else {}
	width := support.max_num(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_WIDTH) or_else 1.0, 0.0)
	label_color := mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_LABEL_COLOR) or_else {}
	label_background := mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_LABEL_BACKGROUND_COLOR) or_else {}
	frame := cx.frame
	tiles := make([dynamic]mln_plugin.Draw_Tile_Id, context.temp_allocator)
	it := mln_plugin.prepare_cx_tiles(cx)
	for tile in mln_plugin.prepare_cx_tiles_next(&it) {
		append(&tiles, mln_plugin.tile_draw_id(tile))
	}

	clear(&instance.quads.vertices)
	if width > 0.0 {
		for tile in tiles {
			edges(&instance.quads, frame, tile, width, color)
		}
	}
	// The labels draw over every edge.
	for tile in tiles {
		label_text := label(mln_plugin.Tile_Id(tile))
		size := text_size(label_text, LABEL_DOT)
		at := label_position(frame, tile, size) or_continue
		quads_rect(&instance.quads, at - LABEL_PADDING, at + size + LABEL_PADDING, label_background)
		text(&instance.quads, at, LABEL_DOT, label_text, label_color)
	}
	variant := cx.projection_variant
	res := mln_plugin.prepare_cx_resources(cx)
	_ = quad_meshes_draw(&instance.meshes, res, draws, variant, &instance.quads)
}

// Draws the edges of `tile`, `width` wide, where they show.
@(private = "file")
edges :: proc(
	quads: ^Quads,
	frame: ^mln_plugin.Frame,
	tile: mln_plugin.Draw_Tile_Id,
	width: f32,
	color: mln_plugin.Color,
) {
	corners := [5][2]f64{{0.0, 0.0}, {EXTENT, 0.0}, {EXTENT, EXTENT}, {0.0, EXTENT}, {0.0, 0.0}}
	for end, i in corners[1:] {
		start := corners[i]
		a, a_shows := to_screen(frame, tile, start.x, start.y)
		for step in 1 ..= EDGE_SEGMENTS {
			t := f64(step) / f64(EDGE_SEGMENTS)
			place := start + (end - start) * t
			b, b_shows := to_screen(frame, tile, place.x, place.y)
			if a_shows && b_shows {
				quads_line(quads, a, b, width, color)
			}
			a, a_shows = b, b_shows
		}
	}
}

// Where the top-left corner of `tile`'s label of `size` goes: by the
// tile's top-left corner, or, in a flat view of north up, where that is
// past the view's top or left edge, by that edge. `ok` is false where the corner
// doesn't show, or the label doesn't fit in the box the tile's corners
// span.
@(private = "file")
label_position :: proc(
	frame: ^mln_plugin.Frame,
	tile: mln_plugin.Draw_Tile_Id,
	size: [2]f32,
) -> (
	position: [2]f32,
	ok: bool,
) {
	a := to_screen(frame, tile, 0.0, 0.0) or_return
	b, b_shows := to_screen(frame, tile, EXTENT, 0.0)
	c_, c_shows := to_screen(frame, tile, EXTENT, EXTENT)
	d, d_shows := to_screen(frame, tile, 0.0, EXTENT)
	info := mln_plugin.view_info(mln_plugin.frame_view(frame))
	// Elsewhere the view's edges cross tiles at an angle, where a label at
	// the edge would stand by no corner of its tile.
	flat := info.angle_rad == 0.0 && info.pitch_rad == 0.0 && !info.is_globe
	at := a
	if flat {
		at = {support.max_num(a.x, 0.0), support.max_num(a.y, 0.0)}
	}
	at += LABEL_OFFSET
	if b_shows && c_shows && d_shows {
		max_ := [2]f32 {
			support.max_num(support.max_num(support.max_num(a.x, b.x), c_.x), d.x),
			support.max_num(support.max_num(support.max_num(a.y, b.y), c_.y), d.y),
		}
		if at.x + size.x + LABEL_PADDING > max_.x || at.y + size.y + LABEL_PADDING > max_.y {
			return {}, false
		}
	}
	return at, true
}

// Where `(x, y)` of `tile`, on the ground, is in the view, in logical
// pixels from its top-left corner; `ok` is false where it doesn't show.
@(private = "file")
to_screen :: proc(frame: ^mln_plugin.Frame, tile: mln_plugin.Draw_Tile_Id, x, y: f64) -> (point: [2]f32, ok: bool) {
	height := f64(0.0)
	if mln_plugin.frame_info(frame).has_ground {
		height = f64(mln_plugin.frame_ground_height(frame, tile, f32(x), f32(y)))
	}
	view := mln_plugin.frame_view(frame)
	at, err := mln_plugin.view_project_tile_point(view, tile, x, y, height)
	if err != nil || at.occluded || at.signed_distance_from_camera <= 0.0 {
		return {}, false
	}
	info := mln_plugin.view_info(view)
	return {f32((at.clip_x + 1.0) * f64(info.width) * 0.5), f32((1.0 - at.clip_y) * f64(info.height) * 0.5)}, true
}

// `tile`'s label: its `z/x/y`, the zoom it draws at where that differs,
// and its world copy where it isn't the first. Returns memory from
// `allocator`, temp memory by default.
@(private)
label :: proc(tile: mln_plugin.Tile_Id, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "%d/%d/%d", tile.canonical_z, tile.canonical_x, tile.canonical_y)
	if tile.overscaled_z != tile.canonical_z {
		fmt.sbprintf(&b, " z%d", tile.overscaled_z)
	}
	if tile.wrap != 0 {
		fmt.sbprintf(&b, " w%d", tile.wrap)
	}
	return strings.to_string(b)
}
