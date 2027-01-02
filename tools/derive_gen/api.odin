package mln_tools_derive_gen

// The names that generated code calls in other packages, and the writer
// of generated files.

import "core:fmt"
import "core:slice"
import "core:strings"

Api_Package :: enum {
	Wire,
	Style,
	Engine,
	Gfx,
	Serde_Json,
}

// Each package's import alias and its default import path.
@(private)
api_aliases := [Api_Package]string {
	.Wire       = "mln_wire",
	.Style      = "mln_style",
	.Engine     = "mln_engine",
	.Gfx        = "mln_gfx",
	.Serde_Json = "serde_json",
}
@(private)
api_paths := [Api_Package]string {
	.Wire       = "mln:wire",
	.Style      = "mln:style",
	.Engine     = "mln:engine",
	.Gfx        = "mln:gfx",
	.Serde_Json = "mln:third_party/serde_json",
}

Api_Name :: struct {
	pkg:  Api_Package,
	name: string,
}

// Every name of another package that generated code uses.
API_NAMES :: []Api_Name {
	{.Wire, "Writer"},
	{.Wire, "Reader"},
	{.Wire, "write_tag"},
	{.Wire, "write_varint"},
	{.Wire, "writer_push"},
	{.Wire, "reader_tag"},
	{.Wire, "reader_fail_tag"},
	{.Wire, "reader_length"},
	{.Wire, "reader_byte"},
	{.Wire, "reader_fail"},
	{.Style, "Stage"},
	{.Style, "Dependencies"},
	{.Style, "Sorted_Set"},
	{.Style, "sorted_set_extend"},
	{.Style, "sorted_set_iter"},
	{.Style, "Transition_Parameters"},
	{.Style, "Property_Evaluation_Parameters"},
	{.Style, "Property_Transition"},
	{.Style, "Style_Value_Field"},
	{.Style, "as_style_value_field"},
	{.Style, "Set_Table"},
	{.Style, "Property_Info"},
	{.Style, "Color"},
	{.Style, "transitionable_value_transition"},
	{.Style, "transitionable_value_as_property_field"},
	{.Style, "transitionable_map_transition_rows"},
	{.Style, "transitionable_map_untransitioned"},
	{.Style, "transitionable_map_as_property_field"},
	{.Style, "transitionable_map_write"},
	{.Style, "transitionable_map_read"},
	{.Style, "transitionable_map_clone"},
	{.Style, "transitionable_map_equal"},
	{.Style, "transitionable_map_destroy"},
	{.Style, "transitioning_map_has_transition"},
	{.Style, "transitioning_map_evaluate_rows"},
	{.Style, "transitioning_map_dependencies"},
	{.Style, "transitioning_map_collect_global_state_refs"},
	{.Style, "transitioning_map_collect_host_function_refs"},
	{.Style, "transitioning_map_clone"},
	{.Style, "transitioning_map_destroy"},
	{.Style, "evaluated_map_dependencies"},
	{.Style, "evaluated_map_collect_global_state_refs"},
	{.Style, "evaluated_map_collect_host_function_refs"},
	{.Style, "evaluated_map_same_for_layout"},
	{.Style, "evaluated_map_has_feature_transition"},
	{.Style, "evaluated_map_non_constant_keys_eq"},
	{.Style, "evaluated_map_is_constant"},
	{.Style, "evaluated_map_write"},
	{.Style, "evaluated_map_read"},
	{.Style, "evaluated_map_clone"},
	{.Style, "evaluated_map_equal"},
	{.Style, "evaluated_map_destroy"},
	{.Style, "transitioning_value_has_transition"},
	{.Style, "transitioning_value_evaluate"},
	{.Style, "transitioning_value_evaluate_with_previous"},
	{.Style, "property_value_clone"},
	{.Style, "property_value_dependencies"},
	{.Style, "property_value_global_state_refs"},
	{.Style, "property_value_host_function_refs"},
	{.Style, "property_value_evaluate"},
	{.Style, "color_ramp_property_value_clone"},
	{.Style, "color_ramp_property_value_dependencies"},
	{.Style, "color_ramp_property_value_global_state_refs"},
	{.Style, "color_ramp_property_value_host_function_refs"},
	{.Style, "evaluated_dependencies"},
	{.Style, "evaluated_collect_global_state_refs"},
	{.Style, "evaluated_collect_host_function_refs"},
	{.Style, "evaluated_same_for_layout"},
	{.Style, "evaluated_same_for_pattern_layout"},
	{.Style, "evaluated_transition_progress"},
	{.Style, "evaluated_is_constant"},
	{.Style, "evaluated_is_zoom_constant"},
	{.Style, "transitionable_value_write"},
	{.Style, "transitionable_value_read"},
	{.Style, "property_value_write"},
	{.Style, "property_value_read"},
	{.Style, "evaluated_write"},
	{.Style, "evaluated_read"},
	{.Style, "transitionable_value_clone"},
	{.Style, "transitioning_value_clone"},
	{.Style, "evaluated_clone"},
	{.Style, "transitionable_value_equal"},
	{.Style, "evaluated_equal"},
	{.Style, "property_value_equal"},
	{.Style, "transitionable_value_destroy"},
	{.Style, "transitioning_value_destroy"},
	{.Style, "evaluated_destroy"},
	{.Style, "property_value_destroy"},
	{.Engine, "Interleaved_Vertex_Buffer"},
	{.Engine, "Populate_Context"},
	{.Engine, "Repaint_Tile"},
	{.Engine, "row_features_record"},
	{.Engine, "row_features_visit"},
	{.Engine, "Feature_States"},
	{.Engine, "Tile_Layer"},
	{.Engine, "Uniforms"},
	{.Engine, "uniforms_insert"},
	{.Engine, "Vertex_Attribute"},
	{.Engine, "Paint_Attributes"},
	{.Engine, "Resources"},
	{.Engine, "Bucket_Geometry"},
	{.Engine, "Vertex_Buffer"},
	{.Engine, "vertex_buffer_destroy"},
	{.Engine, "geometry_list_values"},
	{.Engine, "geometry_list_is_moved"},
	{.Engine, "ROW_ALIGNMENT"},
	{.Engine, "interleaved_vertex_buffer_extend_vertex_format"},
	{.Engine, "paint_property_binder_base_set_interleaved"},
	{.Engine, "paint_property_binder_base_binder_vertex_count"},
	{.Engine, "paint_property_binder_base_populate"},
	{.Engine, "paint_property_binder_base_repopulates"},
	{.Engine, "paint_property_binder_base_update_vectors"},
	{.Engine, "paint_property_binder_base_depends_on_feature_state"},
	{.Engine, "paint_property_binder_base_is_dynamic"},
	{.Engine, "paint_property_binder_base_step"},
	{.Engine, "Paint_Step"},
	{.Engine, "bind_paint_property"},
	{.Engine, "paint_attributes"},
	{.Engine, "paint_vertices"},
	{.Engine, "Paint_Binders_Type"},
	{.Gfx, "Block"},
	{.Gfx, "Member_Type_Float"},
	{.Gfx, "Member_Type_Int"},
	{.Gfx, "Member_Type_Uint"},
	{.Gfx, "Member_Type_Vec2"},
	{.Gfx, "Member_Type_Vec3"},
	{.Gfx, "Member_Type_Vec4"},
	{.Gfx, "Member_Type_Uvec4"},
	{.Gfx, "Member_Type_Mat4"},
	{.Serde_Json, "Serializer"},
	{.Serde_Json, "Source"},
	{.Serde_Json, "Content"},
	{.Serde_Json, "Error"},
	{.Serde_Json, "serializer_null"},
	{.Serde_Json, "serializer_bool"},
	{.Serde_Json, "serializer_u64"},
	{.Serde_Json, "serializer_i64"},
	{.Serde_Json, "serializer_f32"},
	{.Serde_Json, "serializer_f64"},
	{.Serde_Json, "serializer_str"},
	{.Serde_Json, "serializer_value"},
	{.Serde_Json, "serializer_begin_array"},
	{.Serde_Json, "serializer_element"},
	{.Serde_Json, "serializer_end_array"},
	{.Serde_Json, "serializer_begin_object"},
	{.Serde_Json, "serializer_key"},
	{.Serde_Json, "serializer_end_object"},
	{.Serde_Json, "object_make"},
	{.Serde_Json, "struct_reader_begin"},
	{.Serde_Json, "struct_reader_next"},
	{.Serde_Json, "struct_reader_end"},
	{.Serde_Json, "variant_reader_begin"},
	{.Serde_Json, "variant_reader_unit"},
	{.Serde_Json, "variant_reader_value"},
	{.Serde_Json, "variant_reader_end"},
	{.Serde_Json, "read_bool"},
	{.Serde_Json, "read_string"},
	{.Serde_Json, "read_path"},
	{.Serde_Json, "read_f32"},
	{.Serde_Json, "read_f64"},
	{.Serde_Json, "read_u8"},
	{.Serde_Json, "read_u32"},
	{.Serde_Json, "read_u64"},
	{.Serde_Json, "read_i64"},
	{.Serde_Json, "read_count"},
	{.Serde_Json, "read_value"},
	{.Serde_Json, "read_vector2f64"},
	{.Serde_Json, "read_maybe"},
	{.Serde_Json, "read_box"},
	{.Serde_Json, "read_list"},
	{.Serde_Json, "read_slice"},
	{.Serde_Json, "read_array"},
	{.Serde_Json, "read_enum"},
	{.Serde_Json, "read_tagged"},
	{.Serde_Json, "value_destroy"},
}

// The field of each binder that holds its `Paint_Property_Binder_Base`.
BINDER_BASE_FIELD :: "paint_property_binder_base"

// A generated file being written.
Out :: struct {
	b:      strings.Builder,
	pkg:    ^Package,
	src:    ^Source,
	// The import aliases the code uses.
	used:   map[string]bool,
	// Where each declaration of `b` starts.
	starts: [dynamic]Start,
}

Start :: struct {
	name:   string,
	offset: int,
}

// `name` of `p`, qualified unless this is that package.
api :: proc(o: ^Out, p: Api_Package, name: string) -> string {
	listed := false
	for n in API_NAMES {
		listed ||= n.pkg == p && n.name == name
	}
	assert(listed, "a name generated code uses is missing from API_NAMES")
	alias := api_aliases[p]
	if o.pkg.clause == alias {
		return name
	}
	o.used[alias] = true
	return strings.concatenate({alias, ".", name})
}

// The qualifier `p.` for names of `p` that API_NAMES doesn't list (each type's own procs).
qual :: proc(o: ^Out, p: Api_Package) -> string {
	alias := api_aliases[p]
	if o.pkg.clause == alias {
		return ""
	}
	o.used[alias] = true
	return strings.concatenate({alias, "."})
}

// Marks an alias the code names (a type of another package, as the source spells it).
use_alias :: proc(o: ^Out, alias: string) {
	o.used[alias] = true
}

// One line of output at `depth` tabs, the concatenation of `parts`.
ln :: proc(o: ^Out, depth: int, parts: ..string) {
	for _ in 0 ..< depth {
		strings.write_byte(&o.b, '\t')
	}
	for part in parts {
		strings.write_string(&o.b, part)
	}
	strings.write_byte(&o.b, '\n')
}

itoa :: proc(n: int) -> string {
	return fmt.aprintf("%d", n)
}

// The attribute line for a generated proc of a type with `visibility`, or "".
private_attribute :: proc(visibility: Visibility, file_private: bool) -> string {
	return "@(private)" if visibility == .Package && !file_private else ""
}

// The import path of `alias` for this package: its own import, else the API default.
// `explicit` when the package's import names the alias, which the generated file then names
// too.
import_path :: proc(o: ^Out, alias: string) -> (path: string, explicit: bool, ok: bool) {
	for imp in o.src.imports {
		if imp.alias == alias {
			return imp.path, imp.explicit, true
		}
	}
	for src in o.pkg.sources {
		for imp in src.imports {
			if imp.alias == alias {
				return imp.path, imp.explicit, true
			}
		}
	}
	for a, p in api_aliases {
		if a == alias {
			return api_paths[p], false, true
		}
	}
	switch alias {
	case "intrinsics":
		return "base:intrinsics", false, true
	case "runtime":
		return "base:runtime", false, true
	}
	return
}

// A generated file: its `#+` lines, header, package clause and imports, then `body`.
finish_file :: proc(o: ^Out, tags: []string, header: string, body: string) -> string {
	b := strings.builder_make()
	for tag in tags {
		strings.write_string(&b, tag)
		strings.write_byte(&b, '\n')
	}
	strings.write_string(&b, header)
	strings.write_byte(&b, '\n')
	strings.write_string(&b, "package ")
	strings.write_string(&b, o.pkg.clause)
	strings.write_byte(&b, '\n')
	if len(o.used) > 0 {
		Line :: struct {
			path, alias: string,
			explicit:    bool,
		}
		lines: [dynamic]Line
		for alias in o.used {
			path, explicit, found := import_path(o, alias)
			if !found {
				path = alias
			}
			append(&lines, Line{path, alias, explicit})
		}
		slice.sort_by(lines[:], proc(a, b: Line) -> bool {
			a_mln := strings.has_prefix(a.path, "mln:")
			b_mln := strings.has_prefix(b.path, "mln:")
			if a_mln != b_mln {
				return !a_mln
			}
			return a.path < b.path
		})
		strings.write_byte(&b, '\n')
		for line in lines {
			default_alias := line.path[strings.last_index_any(line.path, ":/") + 1:]
			if default_alias == line.alias && !line.explicit {
				fmt.sbprintf(&b, "import \"%s\"\n", line.path)
			} else {
				fmt.sbprintf(&b, "import %s \"%s\"\n", line.alias, line.path)
			}
		}
	}
	strings.write_string(&b, body)
	return strings.to_string(b)
}
