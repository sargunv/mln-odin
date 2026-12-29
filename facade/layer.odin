package mln_facade

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"

// What a package needs to write a layer type: the engine's layer contract
// (`mln_engine.Layer_Type` and its contexts, inputs, layouts and buckets, which
// `// derive(Wire)` to cross to and from tile workers), the style half
// (`Style_Layer_Type_Type`, its properties declared with `//
// derive(PropertySet(..))` and the extension members it reads, `Member`), the
// registration (`mln_engine.registry_builder_add_layer_type`), and what a layer
// draws with (engine's `draw_*` files, and the program types below) and places
// with (engine's placement.odin).
//
// Engine's `layer*` files describe the contract. The values that its
// signatures carry are those of the packages they come from: the camera and
// tiles in `mln_engine`, the style's types and expressions in `mln_style`, and
// the graphics enums in `mln_gfx`.
//
// `examples/custom_layer` writes a layer type with the plugin SDK and registers
// it beside another package's.

// What a layer draws: the frame it draws for, its meshes and their
// vertices, indexes, textures and targets, and the draws it pushes.
Draws :: mln_engine.Draws
Layer_Frame :: mln_engine.Layer_Frame
Objects_Mesh :: mln_engine.Objects_Mesh
Resources :: mln_engine.Resources

// The symbol placement that a placing layer type takes part in.
Placement_Type :: mln_engine.Placement_Type

Registry :: mln_engine.Registry
Registry_Builder :: mln_engine.Registry_Builder

Register_Error :: mln_style.Register_Error

Layer_Style :: mln_style.Layer_Style
Layer_Type_Info :: mln_style.Layer_Type_Info
No_Properties :: mln_style.No_Properties
Source_Kind :: mln_style.Source_Kind
Style_Layer_Type_Type :: mln_style.Style_Layer_Type_Type

Member :: mln_style.Member

Stage :: mln_style.Stage

// A layer type's programs: their attributes, blocks, textures and text in each
// shading language, and the projection variants they're built for.

Projection_Variant :: mln_gfx.Projection_Variant

Projection_UBO :: mln_gfx.Projection_UBO

Attribute :: mln_gfx.Attribute
Program :: mln_gfx.Program
Program_Buffer :: mln_gfx.Program_Buffer
Program_Texture :: mln_gfx.Program_Texture
Projection :: mln_gfx.Projection
Property :: mln_gfx.Property
Stages :: mln_gfx.Stages

Glsl_Es_Declarations :: mln_gfx.Glsl_Es_Declarations
Glsl_Es_Source :: mln_gfx.Glsl_Es_Source
Glsl_Source :: mln_gfx.Glsl_Source
Hlsl_Source :: mln_gfx.Hlsl_Source
Msl_Source :: mln_gfx.Msl_Source
Sources :: mln_gfx.Sources
Wgsl_Source :: mln_gfx.Wgsl_Source
