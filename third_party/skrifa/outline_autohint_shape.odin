package mln_third_party_skrifa

// Shaping support for autohinting.

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// To prevent infinite recursion in contextual lookups. Matches HB
// <https://github.com/harfbuzz/harfbuzz/blob/c7ef6a2ed58ae8ec108ee0962bef46f42c73a60c/src/hb-limits.hh#L53>
//
// Package-visible for this file's tests.
@(private)
MAX_NESTING_DEPTH :: 64

// Bounds the substitution records scanned and lookups gathered across all
// feature variation records, which can share one substitution table.
//
// Package-visible for this file's tests.
@(private)
MAX_FEATURE_VARIATION_WORK :: 1 << 16

// Determines the fidelity with which we apply shaping in the
// autohinter.
//
// Shaping only affects glyph style classification and the glyphs that
// are chosen for metrics computations. We keep the `.Nominal` mode around
// to enable validation of internal algorithms against a configuration that
// is known to match FreeType. The `.Best_Effort` mode should always be
// used for actual rendering.
@(private)
Shaper_Mode :: enum u8 {
	// Characters are mapped to nominal glyph identifiers and layout tables
	// are not used for style coverage.
	//
	// This matches FreeType when HarfBuzz support is not enabled.
	Nominal,
	// Simple substitutions are applied according to script rules and layout
	// tables are used to extend style coverage beyond the character map.
	Best_Effort,
}

@(private)
Shaped_Glyph :: struct {
	id:       font_types.Glyph_Id,
	// This may be used for computing vertical alignment zones, particularly
	// for glyphs like super/subscripts which might have adjustments in GPOS.
	//
	// Note that we don't do the same in the horizontal direction which
	// means that we don't care about the x-offset.
	y_offset: i32,
}

// Container for storing the result of shaping a cluster.
//
// Some of our input "characters" for metrics computations are actually
// multi-character [grapheme clusters](https://www.unicode.org/reports/tr29/#Grapheme_Cluster_Boundaries)
// that may expand to multiple glyphs.
@(private)
Shaped_Cluster :: [dynamic]Shaped_Glyph

@(private)
Shaper_Coverage_Kind :: enum u8 {
	// Shaper coverage that traverses a specific script.
	Script,
	// Shaper coverage that also includes the `Dflt` script.
	//
	// This is used as a catch all after all styles are processed.
	Default,
}

// Maps characters to glyphs and handles extended style coverage beyond
// glyphs that are available in the character map.
//
// Roughly covers the functionality in <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c>.
//
// It borrows the context and owns nothing.
@(private)
Shaper :: struct {
	context_: ^Autohint_Context `debug:"context"`, // Borrowed: valid while the shaper is.
	mode:     Shaper_Mode,
	gsub:     Maybe(read_fonts.Gsub),
	coords:   []font_types.F2_Dot14, // Borrowed: valid while the context is.
}

@(private)
shaper_make :: proc(context_: ^Autohint_Context, mode: Shaper_Mode) -> Shaper {
	gsub: Maybe(read_fonts.Gsub)
	if mode != .Nominal {
		if table, ok := autohint_context_gsub(context_); ok {
			gsub = table
		}
	}
	return {context_ = context_, mode = mode, gsub = gsub, coords = autohint_context_coords(context_)}
}

// The lookups of the feature at `feature_ix`, in lookup list order without
// repeats: those the shaper's location selects, or with `all_locations` those
// any location can select. `ok = false` without a readable feature.
//
// Returns memory from `allocator`; free with `delete`. Package-visible for
// this file's tests.
@(private)
shaper_lookup_indices :: proc(
	self: ^Shaper,
	feature_ix: u16,
	all_locations: bool,
	allocator := context.allocator,
) -> (
	lookups: [dynamic]u16,
	ok: bool,
) {
	gsub := (&self.gsub.?) or_return
	feature_list, feature_list_err := read_fonts.gsub_feature_list(gsub)
	if feature_list_err != nil {
		return nil, false
	}
	feature, feature_err := read_fonts.feature_list_get(&feature_list, feature_ix)
	if feature_err != nil {
		return nil, false
	}
	lookups = make([dynamic]u16, allocator)
	for ix in read_fonts.layout_feature_lookup_list_indices(&feature.element) {
		append(&lookups, font_types.big_endian_get(ix))
	}
	variations, variations_err, has_variations := read_fonts.gsub_feature_variations(gsub)
	if !has_variations || variations_err != nil {
		sort_and_dedup(&lookups)
		return lookups, true
	}
	store_value: read_fonts.Item_Variation_Store
	store: ^read_fonts.Item_Variation_Store // nil for none.
	if gdef, has_gdef := autohint_context_gdef(self.context_); has_gdef {
		if value, store_err, has_store := read_fonts.gdef_item_var_store(&gdef); has_store && store_err == nil {
			store_value = value
			store = &store_value
		}
	}
	delta := read_fonts.store_deltas(store, self.coords)
	selected: Maybe(u32)
	if !all_locations {
		selected = read_fonts.feature_variations_index_for_coords_with_delta(
			&variations,
			self.coords,
			read_fonts.store_deltas_call,
			&delta,
		)
	}
	budget := MAX_FEATURE_VARIATION_WORK
	for record, index in read_fonts.feature_variations_feature_variation_records(&variations) {
		if !all_locations && selected != u32(index) {
			continue
		}
		substitution, substitution_err, has_table := read_fonts.feature_variation_record_feature_table_substitution(
			record,
			read_fonts.feature_variations_offset_data(&variations),
		)
		if !has_table || substitution_err != nil {
			continue
		}
		substitutions := read_fonts.feature_table_substitution_substitutions(&substitution)
		if len(substitutions) > budget {
			break
		}
		budget -= len(substitutions)
		alternate := feature_table_substitution_alternate(&substitution, substitutions, feature_ix) or_continue
		indices := read_fonts.layout_feature_lookup_list_indices(&alternate)
		if len(indices) > budget {
			break
		}
		budget -= len(indices)
		if !all_locations {
			clear(&lookups)
		}
		for ix in indices {
			append(&lookups, font_types.big_endian_get(ix))
		}
	}
	if lookup_variations, has_lookup_variations := read_fonts.feature_variations_lookup_variations(&variations);
	   has_lookup_variations {
		if all_locations {
			read_fonts.lookup_variations_add_all(&lookup_variations, feature_ix, &lookups)
		} else {
			read_fonts.lookup_variations_apply(
				&lookup_variations,
				feature_ix,
				self.coords,
				&lookups,
				read_fonts.store_deltas_call,
				&delta,
			)
		}
	}
	sort_and_dedup(&lookups)
	return lookups, true
}

// The alternate that a feature variation's `substitutions` give the feature at
// `feature_ix`, `ok = false` for none that can be read.
@(private = "file")
feature_table_substitution_alternate :: proc(
	self: ^read_fonts.Feature_Table_Substitution,
	substitutions: []read_fonts.Feature_Table_Substitution_Record,
	feature_ix: u16,
) -> (
	alternate: read_fonts.Layout_Feature,
	ok: bool,
) {
	for rec in substitutions {
		if read_fonts.feature_table_substitution_record_feature_index(rec) != feature_ix {
			continue
		}
		offset := read_fonts.feature_table_substitution_record_alternate_feature_offset(rec)
		if offset == 0 {
			return {}, false
		}
		value, err := read_fonts.feature_table_substitution_record_alternate_feature(
			rec,
			read_fonts.feature_table_substitution_offset_data(self),
		)
		return value, err == nil
	}
	return {}, false
}

@(private)
shaper_lookup_count :: proc(self: ^Shaper) -> u16 {
	gsub, has_gsub := &self.gsub.?
	if !has_gsub {
		return 0
	}
	list, err := read_fonts.gsub_lookup_list(gsub)
	if err != nil {
		return 0
	}
	return read_fonts.selected_lookup_list_lookup_count(&list)
}

// Returns a shaper for clusters of `style`. It borrows `self`, and its memory
// is from `allocator`; free with `cluster_shaper_destroy`.
@(private)
shaper_cluster_shaper :: proc(self: ^Shaper, style: ^Style_Class, allocator := context.allocator) -> Cluster_Shaper {
	if self.mode == .Best_Effort {
		// For now, only apply substitutions for styles with an associated
		// feature
		if feature_tag, has_feature := style.feature.?; has_feature {
			if lookup_list, feature, ok := shaper_feature_lookups(self, style, feature_tag, allocator); ok {
				return {shaper = self, lookup_list = lookup_list, kind = feature}
			}
		}
	}
	return {shaper = self, kind = Cluster_Shaper_Kind_Nominal{}}
}

// The lookup list, and the lookups that the feature `feature_tag` of the
// style's script selects from it, `ok = false` without them.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
shaper_feature_lookups :: proc(
	self: ^Shaper,
	style: ^Style_Class,
	feature_tag: font_types.Tag,
	allocator := context.allocator,
) -> (
	lookup_list: read_fonts.Substitution_Lookup_List,
	feature: [dynamic]u16,
	ok: bool,
) {
	gsub := (&self.gsub.?) or_return
	script_list, script_list_err := read_fonts.gsub_script_list(gsub)
	if script_list_err != nil {
		return
	}
	script_tags := read_fonts.script_tags_from_unicode(style.script.tag)
	selected_script := read_fonts.script_list_select(
		&script_list,
		read_fonts.script_tags_as_slice(&script_tags),
	) or_return
	script, script_err := read_fonts.script_list_get(&script_list, selected_script.index)
	if script_err != nil {
		return
	}
	lang_sys, lang_sys_err, has_default := read_fonts.script_default_lang_sys(&script.element)
	if !has_default || lang_sys_err != nil {
		return
	}
	feature_list, feature_list_err := read_fonts.gsub_feature_list(gsub)
	if feature_list_err != nil {
		return
	}
	feature_ix := read_fonts.lang_sys_feature_index_for_tag(&lang_sys, &feature_list, feature_tag) or_return
	lookups := shaper_lookup_indices(self, feature_ix, false, allocator) or_return
	list, list_err := read_fonts.gsub_lookup_list(gsub)
	if list_err != nil {
		delete(lookups)
		return
	}
	return list, lookups, true
}

// Uses layout tables to compute coverage for the given style.
//
// Returns `true` if any glyph styles were updated for this style.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L99>
@(private)
shaper_compute_coverage :: proc(
	self: ^Shaper,
	style: ^Style_Class,
	coverage_kind: Shaper_Coverage_Kind,
	glyph_styles: []Glyph_Style,
	visited_set: ^Visited_Lookup_Set,
) -> bool {
	gsub := (&self.gsub.?) or_return
	script_list, script_list_err := read_fonts.gsub_script_list(gsub)
	feature_list, feature_list_err := read_fonts.gsub_feature_list(gsub)
	lookup_list, lookup_list_err := read_fonts.gsub_lookup_list(gsub)
	if script_list_err != nil || feature_list_err != nil || lookup_list_err != nil {
		return false
	}
	script_tags: [3]Maybe(font_types.Tag)
	unicode_tags := read_fonts.script_tags_from_unicode(style.script.tag)
	for tag, i in read_fonts.script_tags_as_slice(&unicode_tags) {
		if i < len(script_tags) {
			script_tags[i] = tag
		}
	}
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L153>
	DEFAULT_SCRIPT :: font_types.Tag{'D', 'F', 'L', 'T'}
	if coverage_kind == .Default {
		if script_tags[0] == nil {
			script_tags[0] = DEFAULT_SCRIPT
		} else if script_tags[1] == nil {
			script_tags[1] = DEFAULT_SCRIPT
		} else if script_tags[1] != DEFAULT_SCRIPT {
			script_tags[2] = DEFAULT_SCRIPT
		}
	} else if tag, ok := script_tags[0].?; ok {
		// Script classes contain some non-standard tags used for special
		// purposes. We ignore these
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L167>
		is_khmer_symbols := tag == {'K', 'h', 'm', 's'}
		is_latin_subscript_fallback := tag == {'L', 'a', 't', 'b'}
		is_latin_superscript_fallback := tag == {'L', 'a', 't', 'p'}
		if is_khmer_symbols || is_latin_subscript_fallback || is_latin_superscript_fallback {
			return false
		}
	}
	// Check each requested script that is available in GSUB
	gsub_handler := gsub_handler_make(self.context_, &lookup_list, style, glyph_styles, visited_set)
	for maybe_tag in script_tags {
		tag := maybe_tag.? or_continue
		ix := read_fonts.script_list_index_for_tag(&script_list, tag) or_continue
		script_records := read_fonts.script_list_script_records(&script_list)
		if int(ix) >= len(script_records) {
			continue
		}
		script := read_fonts.script_record_script(
			script_records[ix],
			read_fonts.script_list_offset_data(&script_list),
		) or_continue
		// And all language systems for each script
		for rec in read_fonts.script_lang_sys_records(&script) {
			langsys := read_fonts.lang_sys_record_lang_sys(rec, read_fonts.script_offset_data(&script)) or_continue
			shaper_process_lang_sys(self, &langsys, &feature_list, style, &gsub_handler)
		}
		if langsys, langsys_err, has_default := read_fonts.script_default_lang_sys(&script);
		   has_default && langsys_err == nil {
			shaper_process_lang_sys(self, &langsys, &feature_list, style, &gsub_handler)
		}
	}
	range := gsub_handler_finish(&gsub_handler) or_return
	// If we get a range then we captured at least some glyphs so
	// let's try to assign our current style
	result := false
	for &glyph_style in glyph_styles[range.start:range.end] {
		// We only want to return true here if we actually assign the
		// style to avoid computing unnecessary metrics
		result |= glyph_style_maybe_assign_gsub_output_style(&glyph_style, style)
	}
	return result
}

// Processes the lookups of the style's features in one language system.
@(private = "file")
shaper_process_lang_sys :: proc(
	self: ^Shaper,
	langsys: ^read_fonts.Lang_Sys,
	feature_list: ^read_fonts.Feature_List,
	style: ^Style_Class,
	gsub_handler: ^Gsub_Handler,
) {
	for be_feature_ix in read_fonts.lang_sys_feature_indices(langsys) {
		feature_ix := font_types.big_endian_get(be_feature_ix)
		feature_records := read_fonts.feature_list_feature_records(feature_list)
		if int(feature_ix) >= len(feature_records) {
			continue
		}
		// If our style has a feature tag, we only look at that specific
		// feature; otherwise, handle all of them
		if tag, ok := style.feature.?;
		   ok && tag != read_fonts.feature_record_feature_tag(feature_records[feature_ix]) {
			continue
		}
		// Style coverage is shared by all instances, so
		// include every possible conditional lookup.
		lookups := shaper_lookup_indices(self, feature_ix, true) or_continue
		defer delete(lookups)
		// And now process associated lookups
		for index in lookups {
			// We only care about errors here for testing
			_ = gsub_handler_process_lookup(gsub_handler, index)
		}
	}
}

// Destroy with `cluster_shaper_destroy`.
@(private)
Cluster_Shaper :: struct {
	shaper:      ^Shaper, // Borrowed: valid while the cluster shaper is.
	lookup_list: Maybe(read_fonts.Substitution_Lookup_List),
	kind:        Cluster_Shaper_Kind, // Owned.
}

// Frees the lookups.
@(private)
cluster_shaper_destroy :: proc(self: ^Cluster_Shaper) {
	if lookups, ok := self.kind.([dynamic]u16); ok {
		delete(lookups)
	}
	self^ = {}
}

// Replaces the content of `output` with the glyphs of `input`.
@(private)
cluster_shaper_shape :: proc(self: ^Cluster_Shaper, input: string, output: ^Shaped_Cluster) {
	// First fill the output cluster with the nominal character
	// to glyph id mapping
	clear(output)
	for ch in input {
		id := autohint_context_map(self.shaper.context_, u32(ch)) or_else {}
		append(output, Shaped_Glyph{id = id})
	}
	switch lookups in self.kind {
	case Cluster_Shaper_Kind_Nominal:
		// In nominal mode, reject clusters with multiple glyphs
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L639>
		if self.shaper.mode == .Nominal && len(output) > 1 {
			clear(output)
		}
	case [dynamic]u16:
		did_subst := false
		for lookup_ix in lookups {
			for glyph_ix := 0; glyph_ix < len(output); glyph_ix += 1 {
				did_subst |= cluster_shaper_apply_lookup(self, lookup_ix, output, glyph_ix, 0)
			}
		}
		// Reject clusters that weren't modified by the feature.
		// FreeType detects this by shaping twice and comparing gids
		// but we just track substitutions
		// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L528>
		if !did_subst {
			clear(output)
		}
	}
}

// Applies the lookup to the glyph at `glyph_ix`. Returns whether it replaced
// the glyph.
//
// Package-visible for this file's tests.
@(private)
cluster_shaper_apply_lookup :: proc(
	self: ^Cluster_Shaper,
	lookup_index: u16,
	cluster: ^Shaped_Cluster,
	glyph_ix: int,
	nesting_depth: int,
) -> bool {
	if nesting_depth > MAX_NESTING_DEPTH {
		return false
	}
	if glyph_ix < 0 || glyph_ix >= len(cluster) {
		return false
	}
	glyph := &cluster[glyph_ix]
	lookup_list := (&self.lookup_list.?) or_return
	lookups := read_fonts.selected_lookup_list_lookups(lookup_list, read_fonts.Substitution_Lookup)
	lookup, lookup_err := read_fonts.layout_offset_array_get(&lookups, int(lookup_index))
	if lookup_err != nil {
		return false
	}
	subtables, subtables_err := read_fonts.substitution_lookup_subtables(&lookup)
	if subtables_err != nil {
		return false
	}
	switch &tables in subtables {
	case read_fonts.Substitution_Subtables_Single:
		// For now, just applying single substitutions because we're
		// currently only handling shaping for "feature" styles like
		// c2sc (caps to small caps) which are (almost?) always
		// single substs
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Single_Subst_Format1:
				coverage := read_fonts.single_subst_format1_coverage(&table) or_continue
				_ = read_fonts.coverage_table_get(&coverage, glyph.id) or_continue
				delta := i32(read_fonts.single_subst_format1_delta_glyph_id(&table))
				glyph.id = font_types.Glyph_Id(single_subst1(u32(glyph.id), delta))
				return true
			case read_fonts.Single_Subst_Format3:
				coverage := read_fonts.single_subst_format3_coverage(&table) or_continue
				_ = read_fonts.coverage_table_get(&coverage, glyph.id) or_continue
				delta := font_types.int24_to_i32(read_fonts.single_subst_format3_delta_glyph_id(&table))
				glyph.id = font_types.Glyph_Id(u32(i32(glyph.id) + delta) & 0x00FF_FFFF)
				return true
			case read_fonts.Single_Subst_Format2:
				coverage := read_fonts.single_subst_format2_coverage(&table) or_continue
				cov_ix := read_fonts.coverage_table_get(&coverage, glyph.id) or_continue
				substs := read_fonts.single_subst_format2_substitute_glyph_ids(&table)
				if int(cov_ix) >= len(substs) {
					continue
				}
				glyph.id = font_types.Glyph_Id(font_types.big_endian_get(substs[cov_ix]))
				return true
			case read_fonts.Single_Subst_Format4:
				coverage := read_fonts.single_subst_format4_coverage(&table) or_continue
				cov_ix := read_fonts.coverage_table_get(&coverage, glyph.id) or_continue
				substs := read_fonts.single_subst_format4_substitute_glyph_ids(&table)
				if int(cov_ix) >= len(substs) {
					continue
				}
				glyph.id = font_types.glyph_id_from_glyph_id24(font_types.big_endian_get(substs[cov_ix]))
				return true
			}
		}
	case read_fonts.Substitution_Subtables_Multiple:
	case read_fonts.Substitution_Subtables_Ligature:
	case read_fonts.Substitution_Subtables_Alternate:
	case read_fonts.Substitution_Subtables_Contextual:
	case read_fonts.Substitution_Subtables_Chain_Contextual:
	case read_fonts.Substitution_Subtables_Reverse:
	case read_fonts.Substitution_Subtables_Empty_Extension:
	}
	return false
}

@(private)
Cluster_Shaper_Kind :: union #no_nil {
	Cluster_Shaper_Kind_Nominal,
	// The lookups that the style's feature selects.
	[dynamic]u16, // Owned.
}

@(private)
Cluster_Shaper_Kind_Nominal :: struct {}

// Captures glyphs from the GSUB table that aren't present in cmap.
//
// FreeType does this in a few phases:
// 1. Collect all lookups for a given set of scripts and features.
//    <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L174>
// 2. For each lookup, collect all _output_ glyphs.
//    <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L201>
// 3. If the style represents a specific feature, make sure at least one of
//    the characters in the associated blue string would be substituted by
//    those lookups. If none would be substituted, then we don't assign the
//    style to any glyphs because we don't have any modified alignment
//    zones.
//    <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afshaper.c#L264>
//
// We roll these into one pass over the lookups below so that we don't have
// to allocate a lookup set or iterate them twice. Note that since
// substitutions are checked for individual characters, we ignore ligatures
// and contextual lookups (and alternates since they aren't applicable).
//
// It borrows everything it points at. Package-visible for this file's tests.
@(private)
Gsub_Handler :: struct {
	context_:         ^Autohint_Context `debug:"context"`, // Borrowed: valid while the handler is.
	lookup_list:      ^read_fonts.Substitution_Lookup_List, // Borrowed: valid while the handler is.
	style:            ^Style_Class, // Borrowed: valid while the handler is.
	glyph_styles:     []Glyph_Style, // Borrowed: valid while the handler is.
	// Set to true when we need to check if any substitutions are available
	// for our blue strings. This is the case when style.feature != nil
	need_blue_substs: bool,
	// Keep track of our range of touched gids in the style list
	min_gid:          int,
	max_gid:          int,
	lookup_depth:     int,
	visited_set:      ^Visited_Lookup_Set, // Borrowed: valid while the handler is.
}

@(private)
gsub_handler_make :: proc(
	context_: ^Autohint_Context,
	lookup_list: ^read_fonts.Substitution_Lookup_List,
	style: ^Style_Class,
	glyph_styles: []Glyph_Style,
	visited_set: ^Visited_Lookup_Set,
) -> Gsub_Handler {
	// If we have a feature, then we need to check the blue string to see
	// if any substitutions are available. If not, we don't enable this
	// style because it won't have any affect on alignment zones
	need_blue_substs := style.feature != nil
	return {
		context_ = context_,
		lookup_list = lookup_list,
		style = style,
		glyph_styles = glyph_styles,
		need_blue_substs = need_blue_substs,
		min_gid = len(glyph_styles),
		visited_set = visited_set,
	}
}

@(private)
gsub_handler_process_lookup :: proc(self: ^Gsub_Handler, lookup_index: u16) -> Process_Lookup_Error {
	// General protection against stack overflows
	if self.lookup_depth == MAX_NESTING_DEPTH {
		return .Exceeded_Max_Depth
	}
	// Skip lookups that have already been processed
	if !visited_lookup_set_insert(self.visited_set, lookup_index) {
		return .None
	}
	self.lookup_depth += 1
	// Actually process the lookup
	result := gsub_handler_process_lookup_inner(self, lookup_index)
	// Out we go again
	self.lookup_depth -= 1
	return result
}

@(private = "file")
gsub_handler_process_lookup_inner :: proc(self: ^Gsub_Handler, lookup_index: u16) -> Process_Lookup_Error {
	lookups := read_fonts.selected_lookup_list_lookups(self.lookup_list, read_fonts.Substitution_Lookup)
	lookup, lookup_err := read_fonts.layout_offset_array_get(&lookups, int(lookup_index))
	if lookup_err != nil {
		return .None
	}
	subtables, subtables_err := read_fonts.substitution_lookup_subtables(&lookup)
	if subtables_err != nil {
		return .None
	}
	switch &tables in subtables {
	case read_fonts.Substitution_Subtables_Single:
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Single_Subst_Format1:
				coverage := read_fonts.single_subst_format1_coverage(&table) or_continue
				delta := i32(read_fonts.single_subst_format1_delta_glyph_id(&table))
				coverage_it := read_fonts.coverage_table_iter(&coverage)
				for gid in read_fonts.coverage_table_iter_next(&coverage_it) {
					gsub_handler_capture_glyph(self, single_subst1(u32(gid), delta))
				}
				// Check input coverage for blue strings if
				// required and if we're not under a contextual
				// lookup
				if self.need_blue_substs && self.lookup_depth == 1 {
					gsub_handler_check_blue_coverage(self, coverage)
				}
			case read_fonts.Single_Subst_Format3:
				coverage := read_fonts.single_subst_format3_coverage(&table) or_continue
				delta := font_types.int24_to_i32(read_fonts.single_subst_format3_delta_glyph_id(&table))
				coverage_it := read_fonts.coverage_table_iter(&coverage)
				for gid in read_fonts.coverage_table_iter_next(&coverage_it) {
					gsub_handler_capture_glyph(self, u32(i32(gid) + delta) & 0x00FF_FFFF)
				}
				// Check input coverage for blue strings if
				// required and if we're not under a contextual
				// lookup
				if self.need_blue_substs && self.lookup_depth == 1 {
					gsub_handler_check_blue_coverage(self, coverage)
				}
			case read_fonts.Single_Subst_Format2:
				for gid in read_fonts.single_subst_format2_substitute_glyph_ids(&table) {
					gsub_handler_capture_glyph(self, u32(font_types.big_endian_get(gid)))
				}
				// See above
				if self.need_blue_substs && self.lookup_depth == 1 {
					coverage, err := read_fonts.single_subst_format2_coverage(&table)
					gsub_handler_check_blue_coverage(self, coverage if err == nil else nil)
				}
			case read_fonts.Single_Subst_Format4:
				for gid in read_fonts.single_subst_format4_substitute_glyph_ids(&table) {
					gsub_handler_capture_glyph(self, font_types.glyph_id24_to_u32(font_types.big_endian_get(gid)))
				}
				// See above
				if self.need_blue_substs && self.lookup_depth == 1 {
					coverage, err := read_fonts.single_subst_format4_coverage(&table)
					gsub_handler_check_blue_coverage(self, coverage if err == nil else nil)
				}
			}
		}
	case read_fonts.Substitution_Subtables_Multiple:
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Multiple_Subst_Format1:
				seqs := read_fonts.multiple_subst_format1_sequences(&table)
				seqs_it := read_fonts.array_of_offsets_iter(&seqs)
				for {
					seq, seq_err := read_fonts.array_of_offsets_iter_next(&seqs_it) or_break
					if seq_err != nil {
						continue
					}
					for gid in read_fonts.sequence_substitute_glyph_ids(&seq) {
						gsub_handler_capture_glyph(self, u32(font_types.big_endian_get(gid)))
					}
				}
			case read_fonts.Multiple_Subst_Format2:
				seqs := read_fonts.multiple_subst_format2_sequences(&table)
				seqs_it := read_fonts.array_of_offsets_iter(&seqs)
				for {
					seq, seq_err := read_fonts.array_of_offsets_iter_next(&seqs_it) or_break
					if seq_err != nil {
						continue
					}
					for gid in read_fonts.sequence2_substitute_glyph_ids(&seq) {
						gsub_handler_capture_glyph(self, font_types.glyph_id24_to_u32(font_types.big_endian_get(gid)))
					}
				}
			}
			// See above
			if self.need_blue_substs && self.lookup_depth == 1 {
				coverage, err := read_fonts.multiple_subst_coverage(&subtable)
				gsub_handler_check_blue_coverage(self, coverage if err == nil else nil)
			}
		}
	case read_fonts.Substitution_Subtables_Ligature:
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Ligature_Subst_Format1:
				sets := read_fonts.ligature_subst_format1_ligature_sets(&table)
				sets_it := read_fonts.array_of_offsets_iter(&sets)
				for {
					set, set_err := read_fonts.array_of_offsets_iter_next(&sets_it) or_break
					if set_err != nil {
						continue
					}
					ligatures := read_fonts.ligature_set_ligatures(&set)
					ligatures_it := read_fonts.array_of_offsets_iter(&ligatures)
					for {
						lig, lig_err := read_fonts.array_of_offsets_iter_next(&ligatures_it) or_break
						if lig_err != nil {
							continue
						}
						gsub_handler_capture_glyph(self, u32(read_fonts.ligature_ligature_glyph(&lig)))
					}
				}
			case read_fonts.Ligature_Subst_Format2:
				sets := read_fonts.ligature_subst_format2_ligature_sets(&table)
				sets_it := read_fonts.array_of_offsets_iter(&sets)
				for {
					set, set_err := read_fonts.array_of_offsets_iter_next(&sets_it) or_break
					if set_err != nil {
						continue
					}
					ligatures := read_fonts.ligature_set2_ligatures(&set)
					ligatures_it := read_fonts.array_of_offsets_iter(&ligatures)
					for {
						lig, lig_err := read_fonts.array_of_offsets_iter_next(&ligatures_it) or_break
						if lig_err != nil {
							continue
						}
						gsub_handler_capture_glyph(
							self,
							font_types.glyph_id24_to_u32(read_fonts.ligature2_ligature_glyph(&lig)),
						)
					}
				}
			}
		}
	case read_fonts.Substitution_Subtables_Alternate:
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Alternate_Subst_Format1:
				sets := read_fonts.alternate_subst_format1_alternate_sets(&table)
				sets_it := read_fonts.array_of_offsets_iter(&sets)
				for {
					set, set_err := read_fonts.array_of_offsets_iter_next(&sets_it) or_break
					if set_err != nil {
						continue
					}
					for gid in read_fonts.alternate_set_alternate_glyph_ids(&set) {
						gsub_handler_capture_glyph(self, u32(font_types.big_endian_get(gid)))
					}
				}
			case read_fonts.Alternate_Subst_Format2:
				sets := read_fonts.alternate_subst_format2_alternate_sets(&table)
				sets_it := read_fonts.array_of_offsets_iter(&sets)
				for {
					set, set_err := read_fonts.array_of_offsets_iter_next(&sets_it) or_break
					if set_err != nil {
						continue
					}
					for gid in read_fonts.alternate_set2_alternate_glyph_ids(&set) {
						gsub_handler_capture_glyph(self, font_types.glyph_id24_to_u32(font_types.big_endian_get(gid)))
					}
				}
			}
		}
	case read_fonts.Substitution_Subtables_Contextual:
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Sequence_Context_Format1:
				sets := read_fonts.sequence_context_format1_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.sequence_rule_set_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.sequence_rule_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Sequence_Context_Format4:
				sets := read_fonts.sequence_context_format4_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.sequence_rule_set2_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.sequence_rule2_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Sequence_Context_Format2:
				sets := read_fonts.sequence_context_format2_class_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.class_sequence_rule_set_class_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.class_sequence_rule_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Sequence_Context_Format5:
				sets := read_fonts.sequence_context_format5_class_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.class_sequence_rule_set2_class_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.class_sequence_rule_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Sequence_Context_Format3:
				for rec in read_fonts.sequence_context_format3_seq_lookup_records(&table) {
					gsub_handler_process_lookup(
						self,
						read_fonts.sequence_lookup_record_lookup_list_index(rec),
					) or_return
				}
			case read_fonts.Sequence_Context_Format6:
				for rec in read_fonts.sequence_context_format6_seq_lookup_records(&table) {
					gsub_handler_process_lookup(
						self,
						read_fonts.sequence_lookup_record_lookup_list_index(rec),
					) or_return
				}
			}
		}
	case read_fonts.Substitution_Subtables_Chain_Contextual:
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Chained_Sequence_Context_Format1:
				sets := read_fonts.chained_sequence_context_format1_chained_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.chained_sequence_rule_set_chained_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.chained_sequence_rule_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Chained_Sequence_Context_Format4:
				sets := read_fonts.chained_sequence_context_format4_chained_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.chained_sequence_rule_set2_chained_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.chained_sequence_rule2_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Chained_Sequence_Context_Format2:
				sets := read_fonts.chained_sequence_context_format2_chained_class_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.chained_class_sequence_rule_set_chained_class_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.chained_class_sequence_rule_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Chained_Sequence_Context_Format5:
				sets := read_fonts.chained_sequence_context_format5_chained_class_seq_rule_sets(&table)
				sets_it := read_fonts.array_of_nullable_offsets_iter(&sets)
				for {
					set, set_err, has_set := read_fonts.array_of_nullable_offsets_iter_next(&sets_it) or_break
					if !has_set || set_err != nil {
						continue
					}
					rules := read_fonts.chained_class_sequence_rule_set2_chained_class_seq_rules(&set)
					rules_it := read_fonts.array_of_offsets_iter(&rules)
					for {
						rule, rule_err := read_fonts.array_of_offsets_iter_next(&rules_it) or_break
						if rule_err != nil {
							continue
						}
						for rec in read_fonts.chained_class_sequence_rule_seq_lookup_records(&rule) {
							gsub_handler_process_lookup(
								self,
								read_fonts.sequence_lookup_record_lookup_list_index(rec),
							) or_return
						}
					}
				}
			case read_fonts.Chained_Sequence_Context_Format3:
				for rec in read_fonts.chained_sequence_context_format3_seq_lookup_records(&table) {
					gsub_handler_process_lookup(
						self,
						read_fonts.sequence_lookup_record_lookup_list_index(rec),
					) or_return
				}
			}
		}
	case read_fonts.Substitution_Subtables_Reverse:
		it := read_fonts.subtables_iter(&tables)
		for {
			subtable, subtable_err := read_fonts.subtables_iter_next(&it) or_break
			if subtable_err != nil {
				continue
			}
			switch &table in subtable {
			case read_fonts.Reverse_Chain_Single_Subst_Format1:
				for gid in read_fonts.reverse_chain_single_subst_format1_substitute_glyph_ids(&table) {
					gsub_handler_capture_glyph(self, u32(font_types.big_endian_get(gid)))
				}
			case read_fonts.Reverse_Chain_Single_Subst_Format2:
				for gid in read_fonts.reverse_chain_single_subst_format2_substitute_glyph_ids(&table) {
					gsub_handler_capture_glyph(self, font_types.glyph_id24_to_u32(font_types.big_endian_get(gid)))
				}
			}
		}
	case read_fonts.Substitution_Subtables_Empty_Extension:
	}
	return .None
}

// Finishes processing for this set of GSUB lookups and returns the range of
// touched glyphs, `ok = false` for none. Clears the visited set: do not use the
// handler after this.
@(private)
gsub_handler_finish :: proc(self: ^Gsub_Handler) -> (range: support.Range(int), ok: bool) {
	visited_lookup_set_clear(self.visited_set)
	if self.min_gid > self.max_gid || len(self.glyph_styles) == 0 {
		// We didn't touch any glyphs
		return {}, false
	}
	range = {self.min_gid, self.max_gid + 1}
	if self.need_blue_substs {
		// We didn't find any substitutions for our blue strings so
		// we ignore the style. Clear the GSUB marker for any touched
		// glyphs
		if range.end > len(self.glyph_styles) {
			return {}, false
		}
		for &glyph in self.glyph_styles[range.start:range.end] {
			glyph_style_clear_from_gsub(&glyph)
		}
		return {}, false
	}
	return range, true
}

// Checks the given coverage table for any characters in the blue
// strings associated with our current style.
@(private = "file")
gsub_handler_check_blue_coverage :: proc(self: ^Gsub_Handler, coverage: Maybe(read_fonts.Coverage_Table)) {
	coverage, ok := coverage.?
	if !ok {
		return
	}
	for blue in self.style.script.blues {
		for ch in blue.chars {
			gid := autohint_context_map(self.context_, u32(ch)) or_continue
			if _, covered := read_fonts.coverage_table_get(&coverage, gid); covered {
				// Condition satisfied, so don't check any further subtables
				self.need_blue_substs = false
				return
			}
		}
	}
}

@(private = "file")
gsub_handler_capture_glyph :: proc(self: ^Gsub_Handler, gid: u32) {
	gid := int(gid)
	if gid < len(self.glyph_styles) {
		glyph_style_set_from_gsub_output(&self.glyph_styles[gid])
		self.min_gid = min(gid, self.min_gid)
		self.max_gid = max(gid, self.max_gid)
	}
}

// The lookups already processed, as a bit for each lookup index.
@(private)
Visited_Lookup_Set :: distinct []u8 // Borrowed: valid while the set is.

// If the given lookup index is not already in the set, adds it and
// returns `true`. Returns `false` otherwise, and for an index past the set's
// storage.
//
// Package-visible for this file's tests.
@(private)
visited_lookup_set_insert :: proc(self: ^Visited_Lookup_Set, lookup_index: u16) -> bool {
	byte_ix := int(lookup_index) / 8
	bit_mask := u8(1) << (lookup_index % 8)
	if byte_ix >= len(self^) || self[byte_ix] & bit_mask != 0 {
		return false
	}
	self[byte_ix] |= bit_mask
	return true
}

@(private = "file")
visited_lookup_set_clear :: proc(self: ^Visited_Lookup_Set) {
	slice.zero(self^)
}

// `.None` is success.
@(private)
Process_Lookup_Error :: enum u8 {
	None,
	Exceeded_Max_Depth,
}

// Applies a format 1 single substitution delta, which changes only the low
// 16 bits of the glyph ID.
//
// Package-visible for this file's tests.
@(private)
single_subst1 :: proc(gid: u32, delta: i32) -> u32 {
	return (gid & ~u32(0xFFFF)) | (u32(i32(gid) + delta) & 0xFFFF)
}

// Sorts lookup indices and removes duplicates, in time linear in the list
// and the largest index.
//
// Lists merged from several features are short, but they come from font
// data, so a quadratic sort is not safe, and a bitset is smaller than the
// generic sort.
//
// Package-visible for this file's tests.
@(private)
sort_and_dedup :: proc(lookups: ^[dynamic]u16) {
	if len(lookups) == 0 {
		return
	}
	max_index := slice.max(lookups[:])
	seen := make([]u64, int(max_index) / 64 + 1, lookups.allocator)
	defer delete(seen, lookups.allocator)
	for index in lookups {
		seen[index / 64] |= u64(1) << (index % 64)
	}
	clear(lookups)
	for word, word_index in seen {
		word := word
		for word != 0 {
			append(lookups, u16(word_index * 64) + u16(intrinsics.count_trailing_zeros(word)))
			word &= word - 1
		}
	}
}
