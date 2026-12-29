package mln_builtins

import mln_engine "mln:engine"
import mln_style "mln:style"

// The symbol layer type's render half: its layer (layers_symbol_layer.odin),
// the layout that turns a tile's features into labels and icons
// (`layers_symbol_layout*`, layers_symbol_feature.odin,
// layers_symbol_instance.odin), the anchors, lines and quads it places them
// along (layers_symbol_anchors.odin, layers_symbol_anchor.odin,
// layers_symbol_check_max_angle.odin, layers_symbol_merge_lines.odin,
// layers_symbol_quads.odin) and a polygon's label point
// (layers_symbol_polylabel.odin), its bucket (layers_symbol_bucket.odin), the
// projections that draw and place them (layers_symbol_projection.odin), its
// part of placement, which decides which symbols show
// (`layers_symbol_placement*`), and its programs, the blocks they read, and
// their text in each language. `symbol_register` adds the layer type to a
// registry.

// Adds the `symbol` layer type. Fails when an earlier registration took its
// name. The error lives in temp memory.
symbol_register :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	return mln_engine.registry_builder_add_placing_layer_type(builder, &symbol_placement_type)
}
