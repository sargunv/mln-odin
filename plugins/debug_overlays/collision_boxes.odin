package mln_plugins_debug_overlays

import mln_plugin "mln:plugin_sdk"
import "mln:support"

// The style layer type name for `Collision_Boxes_Plugin`.
COLLISION_BOXES_LAYER_TYPE :: "org.maplibre.mlnrs.plugin.collision-boxes"

@(private = "file")
SLOT_PLACED_COLOR :: u32(0)
@(private = "file")
SLOT_COLLIDED_COLOR :: u32(1)
@(private = "file")
SLOT_WIDTH :: u32(2)

// Each entry is what `mln_plugin.property_desc_paint` returns for it, written
// out: `transitions` is true for colors and floats. Not written after start.
@(private = "file")
collision_boxes_properties := [?]mln_plugin.Property_Desc {
	{
		name = "collision-boxes-placed-color",
		scope = .Paint,
		default = mln_plugin.Color{0.0, 0.0, 1.0, 0.5},
		transitions = true,
	},
	{
		name = "collision-boxes-collided-color",
		scope = .Paint,
		default = mln_plugin.Color{1.0, 0.0, 0.0, 0.5},
		transitions = true,
	},
	{
		name = "collision-boxes-width",
		scope = .Paint,
		default = mln_plugin.Property_Default_Float(1.0),
		transitions = true,
	},
}

// Layer plugin for `org.maplibre.mlnrs.plugin.collision-boxes`: a layer without
// a source that draws the boxes and circles symbol placement tested for the
// frame's labels and icons, in one color where they placed and another where
// they didn't. The zero value is ready to add.
Collision_Boxes_Plugin :: struct {
	program: ^mln_plugin.Program, // Strong.
}

collision_boxes_plugin_destroy :: proc(plugin: ^Collision_Boxes_Plugin) {
	mln_plugin.program_destroy(plugin.program)
	plugin^ = {}
}

// Per-layer render-thread instance for `Collision_Boxes_Plugin`.
Collision_Boxes_Instance :: struct {
	meshes: Quad_Meshes, // Owned.
	quads:  Quads, // Owned.
}

collision_boxes_instance_destroy :: proc(instance: ^Collision_Boxes_Instance) {
	quad_meshes_destroy(&instance.meshes)
	quads_destroy(&instance.quads)
}

// The type of `Collision_Boxes_Plugin`, which `register` adds. Not written
// after start.
collision_boxes_plugin_type := mln_plugin.Layer_Plugin_Type(
	Collision_Boxes_Plugin,
	Collision_Boxes_Instance,
	struct {},
) {
	instance_type   = &collision_boxes_instance_type,
	desc            = collision_boxes_plugin_desc,
	init            = collision_boxes_plugin_init,
	create_instance = collision_boxes_plugin_create_instance,
	destroy         = collision_boxes_plugin_destroy,
}

@(private = "file")
collision_boxes_plugin_desc :: proc(plugin: ^Collision_Boxes_Plugin) -> mln_plugin.Layer_Desc {
	return {
		name = COLLISION_BOXES_LAYER_TYPE,
		input = .Frame,
		tile_order = .By_Id,
		terrain_mode = .Flat,
		properties = collision_boxes_properties[:],
	}
}

@(private = "file")
collision_boxes_plugin_init :: proc(
	plugin: ^Collision_Boxes_Plugin,
	host: ^mln_plugin.Host,
) -> (
	err: mln_plugin.Error,
) {
	program := create_program(host, "CollisionBoxesShader") or_return
	collision_boxes_plugin_destroy(plugin)
	plugin.program = program
	return nil
}

@(private = "file")
collision_boxes_plugin_create_instance :: proc(
	plugin: ^Collision_Boxes_Plugin,
	evaluated: ^mln_plugin.Evaluated_Layer,
) -> (
	instance: Collision_Boxes_Instance,
	err: mln_plugin.Error,
) {
	if plugin.program == nil {
		return {}, mln_plugin.error_invalid_state("CollisionBoxesPlugin::init must run before create_instance")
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
collision_boxes_instance_type := mln_plugin.Layer_Instance_Type(Collision_Boxes_Instance, struct {}) {
	evaluate = collision_boxes_instance_evaluate,
	prepare  = collision_boxes_instance_prepare,
	destroy  = collision_boxes_instance_destroy,
}

@(private = "file")
collision_boxes_instance_evaluate :: proc(
	instance: ^Collision_Boxes_Instance,
	cx: ^mln_plugin.Evaluate_Cx,
) -> mln_plugin.Evaluation {
	return {passes = {.Translucent}, reads_collision_shapes = true}
}

@(private = "file")
collision_boxes_instance_prepare :: proc(
	instance: ^Collision_Boxes_Instance,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	draws: ^mln_plugin.Draws,
) {
	evaluated := cx.evaluated
	placed := mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_PLACED_COLOR) or_else {}
	collided := mln_plugin.evaluated_layer_paint_color(evaluated, SLOT_COLLIDED_COLOR) or_else {}
	width := support.max_num(mln_plugin.evaluated_layer_paint_f32(evaluated, SLOT_WIDTH) or_else 1.0, 0.0)
	clear(&instance.quads.vertices)
	if width > 0.0 {
		shapes := mln_plugin.frame_collision_shapes(cx.frame)
		for shape in mln_plugin.frame_collision_shapes_next(&shapes) {
			color := placed if shape.placed else collided
			switch kind in shape.kind {
			case mln_plugin.Collision_Shape_Kind_Box:
				quads_outline(&instance.quads, kind.min, kind.max, width, color)
			case mln_plugin.Collision_Shape_Kind_Circle:
				quads_ring(&instance.quads, kind.center, kind.radius, width, color)
			}
		}
	}
	variant := cx.projection_variant
	res := mln_plugin.prepare_cx_resources(cx)
	_ = quad_meshes_draw(&instance.meshes, res, draws, variant, &instance.quads)
}
