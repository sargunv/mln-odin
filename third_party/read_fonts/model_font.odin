package mln_third_party_read_fonts

// Every accessor that returns a pointer or a slice returns memory the font owns
// or borrows: it is valid while the `Font`, or a clone of it, is held.

import "base:runtime"
import "core:sync"
import "mln:support"
import font_types "mln:third_party/font_types"

// A font at one location in its design space.
//
// Cloning is cheap: clones share one instance rather than copying it. Destroy
// every font with `font_destroy`. Crosses threads: clones may be used, and
// destroyed, on any thread.
//
// What borrows a font by pointer (`Charmap`, `Outline_Glyphs`, `Glyph_Metrics`,
// ...) points at the `Font` value itself, which must not move while they live.
Font :: union #no_nil {
	// The font at its default location.
	^Shared_Font, // Strong.
	// An instance away from it.
	^Varied_Instance, // Strong.
}

// Creates a font from `source`, at its default location.
//
// `index` selects a font within the data:
//
// - SFNT: the font in a collection (`ttc` or `otc`). Data holding a
//   single font accepts only zero.
// - Standalone CFF: the font in the CFF font set.
// - Type 1: ignored, since the data holds one font.
// - `Table_Function`: ignored, since the function supplies the tables
//   of one font.
//
// Returns `ok = false` if the source holds no font in a supported format, or
// none at `index`. Type 1 fonts require `FEATURE_TYPE1`.
//
// Takes ownership of `source`, also when it fails. Returns memory from
// `allocator`, which the caches of the font and its instances use too; free
// with `font_destroy`.
font_make :: proc(source: Source, index: u32, allocator := context.allocator) -> (font: Font, ok: bool) {
	shared := shared_font_create(source, index, allocator) or_return
	return shared, true
}

// Returns the same instance again. Destroy the result with `font_destroy`.
font_clone :: proc(self: ^Font) -> Font {
	switch repr in self {
	case ^Shared_Font:
		return support.arc_clone(repr)
	case ^Varied_Instance:
		return support.arc_clone(repr)
	}
	return {}
}

font_destroy :: proc(self: ^Font) {
	switch repr in self {
	case ^Shared_Font:
		support.arc_release(repr)
	case ^Varied_Instance:
		support.arc_release(repr)
	}
	self^ = {}
}

// Returns the font's variation axes, which are empty if the font is not
// variable.
font_axes :: proc(self: ^Font) -> Axes {
	return axes_make(self)
}

// Returns the named instances defined by the font.
font_named_instances :: proc(self: ^Font) -> Named_Instances {
	return named_instances_make(self)
}

// Returns a builder for another instance of the same font.
//
// The two share everything the location does not change, so deriving one
// instance from another costs no more than reading the tables once.
//
// The builder, and the instance it builds, use `allocator`. Pass the builder
// on to `instance_builder_build`, or destroy it with
// `instance_builder_destroy`.
font_instance_builder :: proc(self: ^Font, allocator := context.allocator) -> Instance_Builder {
	return {
		font = support.arc_clone(font_shared(self)),
		coords = make(Coord_Storage, allocator),
		type1_blend = make([dynamic]font_types.Fixed, allocator),
		allocator = allocator,
	}
}

// Returns this font at its default location. Destroy the result with
// `font_destroy`.
font_default_instance :: proc(self: ^Font) -> Font {
	return support.arc_clone(font_shared(self))
}

// Returns the normalized variation coordinates for this font instance.
font_normalized_coords :: proc(self: ^Font) -> []Normalized_Coord {
	switch repr in self {
	case ^Shared_Font:
		return {}
	case ^Varied_Instance:
		return repr.coords[:]
	}
	return {}
}

// Returns the layout feature variations this instance selects.
font_feature_variations :: proc(self: ^Font) -> Selected_Feature_Variations {
	location := font_sfnt_location(self)
	if location == nil {
		// Only an SFNT font has layout tables to vary.
		return {}
	}
	return feature_vars_storage_load(&location.feature_vars, font_shared(self), font_normalized_coords(self))
}

// Returns the number of glyphs in the font.
//
// Fixed for the font: no location varies it.
font_num_glyphs :: proc(self: ^Font) -> u32 {
	return shared_font_num_glyphs(font_shared(self))
}

// Returns the size of the em square, in font units.
//
// Fixed for the font: no location varies it.
font_units_per_em :: proc(self: ^Font) -> u16 {
	return shared_font_units_per_em(font_shared(self))
}

// Returns the width, style and weight of the default instance.
//
// For an SFNT font, these come from the OS/2 table, with the `post`
// italic angle for an oblique style. If there is no OS/2 table, they
// come from `head`. These tables do not vary, so every instance of a
// variable font returns the same values. To get the attributes at a
// location, use `attributes_from_variations`.
//
// For a Type 1 or standalone CFF font, these come from the `Weight` name
// and `ItalicAngle`.
font_default_attributes :: proc(self: ^Font) -> Attributes {
	return attributes_from_font(self)
}

// Returns `true` if the font needs its TrueType instructions to draw
// correct contours.
//
// Such fonts are often called "tricky". They are recognized by family name
// or by the checksums of the `cvt`, `fpgm` and `prep` tables, and only
// fonts with `glyf` outlines qualify. The result is computed once and
// cached. See `is_hint_reliant`.
font_is_hint_reliant :: proc(self: ^Font) -> bool {
	UNKNOWN :: u8(0)
	KNOWN :: u8(1)
	// Only an SFNT font can have TrueType outlines.
	sfnt := shared_font_sfnt(font_shared(self))
	if sfnt == nil {
		return false
	}
	cell := &sfnt.hint_reliant
	state := sync.atomic_load_explicit(cell, .Relaxed)
	if state == UNKNOWN {
		answer := is_hint_reliant(font_tables(self))
		sync.atomic_store_explicit(cell, KNOWN + u8(answer), .Relaxed)
		return answer
	}
	return state > KNOWN
}

// Returns `true` if the font is a CID-keyed Type 1 or standalone CFF font, whose
// glyphs are identified by CID.
//
// A `CFF` table in an SFNT font may be CID-keyed too, but its glyphs
// are identified by glyph index, as in any SFNT font.
font_is_cid_keyed :: proc(self: ^Font) -> bool {
	if type1, is_type1 := font_kind(self).(^Type1_Font); is_type1 {
		return type1_font_is_cid_keyed(type1)
	}
	cff := shared_font_standalone_cff(font_shared(self))
	return cff != nil && cff_font_is_cid(cff)
}

// Returns the largest addressable CID in a CID-keyed font.
//
// Glyphs in a CID-keyed font can be addressed by CID, so one more than
// this value is the number of addressable glyph IDs. `ok` is false if the
// font is not CID-keyed.
// For CID-keyed Type 1, this includes missing slots through `CIDCount - 1`.
font_max_cid :: proc(self: ^Font) -> (cid: u32, ok: bool) {
	if type1, is_type1 := font_kind(self).(^Type1_Font); is_type1 {
		return type1_font_max_cid(type1)
	}
	glyphs := shared_font_cid_glyphs(font_shared(self)) or_return
	return u32(len(glyphs)) - 1, true // never empty: CID zero has a slot
}

// Returns the glyph for `cid` in a CID-keyed font.
//
// Where several glyphs have the same CID, the first is returned. Returns
// `ok = false` if the font is not CID-keyed or no glyph has `cid`.
//
// For CFF, the first call builds a table from each CID to its glyph.
// CID-keyed Type 1 fonts use CIDs directly as glyph IDs.
font_glyph_by_cid :: proc(self: ^Font, cid: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	if type1, is_type1 := font_kind(self).(^Type1_Font); is_type1 {
		return type1_font_glyph_by_cid(type1, cid)
	}
	glyphs := shared_font_cid_glyphs(font_shared(self)) or_return
	if int(cid) >= len(glyphs) {
		return {}, false
	}
	found := glyphs[cid]
	if cid != 0 && found == 0 {
		return {}, false
	}
	return font_types.Glyph_Id(u32(found)), true
}

// Returns the font's character mappings.
font_charmap :: proc(self: ^Font) -> Charmap {
	return {font = font_shared(self)}
}

// Returns the metrics describing the font as a whole, at this
// instance's location.
font_metrics :: proc(self: ^Font) -> ^Metrics {
	switch repr in self {
	case ^Shared_Font:
		// Nothing varies there, so the font already holds the answer.
		return shared_font_metrics(repr)
	case ^Varied_Instance:
		// A Type 1 font's metrics come from dictionaries that no
		// location changes.
		if _, ok := repr.kind.(Varied_Type1); ok {
			return shared_font_metrics(repr.font)
		}
		return once_get_or_init(&repr.location.metrics, proc(varied: ^Varied_Instance) -> Metrics {
				assert(len(varied.coords) != 0)
				return metrics_from_sfnt(shared_font_tables(varied.font), varied.coords[:])
			}, repr)
	}
	return nil
}

// Returns the font's style measurements at this instance's location.
//
// This reads `post` when requested; `font_metrics` does not.
font_style_metrics :: proc(self: ^Font) -> ^Style_Metrics {
	switch repr in self {
	case ^Shared_Font:
		return shared_font_style_metrics(repr)
	case ^Varied_Instance:
		if _, ok := repr.kind.(Varied_Type1); ok {
			return shared_font_style_metrics(repr.font)
		}
		return once_get_or_init(&repr.location.style_metrics, proc(varied: ^Varied_Instance) -> ^Style_Metrics {
					return new_clone(
						style_metrics_from_sfnt(shared_font_tables(varied.font), varied.coords[:]),
						varied.contents_allocator,
					)
				}, repr)^
	}
	return nil
}

// Returns measurements of individual glyphs, at this instance's
// location.
font_glyph_metrics :: proc(self: ^Font) -> Glyph_Metrics {
	return glyph_metrics_make(self, font_metrics(self), font_normalized_coords(self))
}

// Returns the font's outlines, using the source order in
// `GLYPH_SOURCE_ORDER_DEFAULT`.
font_outline_glyphs :: proc(self: ^Font) -> Outline_Glyphs {
	return outline_glyphs_make(self, GLYPH_SOURCE_ORDER_DEFAULT)
}

// Returns the font's outlines, using the source order in `order`.
//
// The first of `Glyf`, `Cff2`, `Cff` and `Type1` that the font has
// becomes the base source for every glyph. If `Varc` comes before the
// base source, it applies to the glyphs it covers, and their components
// are drawn from the base source. Sources that are not outlines are
// ignored.
font_outline_glyphs_with :: proc(self: ^Font, order: Glyph_Source_Order) -> Outline_Glyphs {
	return outline_glyphs_make(self, order)
}

// Returns the font's bitmaps, from the first of `sbix`, `CBDT` and
// `EBDT` that the font has.
font_bitmap_strikes :: proc(self: ^Font) -> Bitmap_Strikes {
	return bitmap_strikes_make(self, GLYPH_SOURCE_ORDER_BITMAPS)
}

// Returns the font's bitmaps, using the source order in `order`.
//
// The bitmaps come from the first of `Sbix`, `Cbdt` and `Ebdt` in
// `order` that the font has. Sources that are not bitmaps are ignored.
font_bitmap_strikes_with :: proc(self: ^Font, order: Glyph_Source_Order) -> Bitmap_Strikes {
	return bitmap_strikes_make(self, order)
}

// Returns the font's color glyphs.
font_color_glyphs :: proc(self: ^Font) -> Color_Glyphs {
	return {font = self, tables = font_colr_tables(self)}
}

// Returns the font's color palettes.
font_palettes :: proc(self: ^Font) -> Palettes {
	return {cpal = font_cpal(self)}
}

// Returns the underlying source of font data.
font_source :: proc(self: ^Font) -> ^Source {
	return &font_shared(self).source
}

// Returns the underlying kind of the font.
font_kind :: proc(self: ^Font) -> Kind {
	return shared_font_kind(font_shared(self))
}

// Returns an object that provides access to individual font tables.
//
// For non-SFNT fonts, this will return an empty set of tables.
font_tables :: proc(self: ^Font) -> ^Tables {
	return shared_font_tables(font_shared(self))
}

// Returns the slot for data that Skrifa derives from the font at this
// location.
//
// At the default location, the slot belongs to the shared font.
// Elsewhere, it belongs to the instance.
@(private)
font_scaling_data :: proc(self: ^Font) -> ^Once(support.Erased) {
	return &font_location_caches(self).scaling_data
}

// Returns the caches for this instance's location.
//
// At the default location, the caches belong to the shared font.
// Elsewhere, they belong to the instance.
@(private = "file")
font_location_caches :: proc(self: ^Font) -> ^Location_Caches {
	switch repr in self {
	case ^Shared_Font:
		return &repr.default_location
	case ^Varied_Instance:
		return &repr.location
	}
	return nil
}

// The allocator of what the caches of this instance's location own, the shared
// font's or the instance's.
@(private = "file")
font_contents_allocator :: proc(self: ^Font) -> runtime.Allocator {
	switch repr in self {
	case ^Shared_Font:
		return repr.contents_allocator
	case ^Varied_Instance:
		return repr.contents_allocator
	}
	return {}
}

// Returns the SFNT caches for this instance's location, or nil if
// the font is not an SFNT font.
@(private = "file")
font_sfnt_location :: proc(self: ^Font) -> ^Sfnt_Location {
	switch repr in self {
	case ^Shared_Font:
		if sfnt := shared_font_sfnt(repr); sfnt != nil {
			return &sfnt.default_location
		}
	case ^Varied_Instance:
		switch &kind in repr.kind {
		case Varied_Sfnt:
			return &kind.location
		case Varied_Type1:
			return nil
		}
	}
	return nil
}

// The state every instance of this font shares.
@(private)
font_shared :: proc(self: ^Font) -> ^Shared_Font {
	switch repr in self {
	case ^Shared_Font:
		return repr
	case ^Varied_Instance:
		return repr.font
	}
	return nil
}

// Returns the axes of a Type 1 multiple master font, or `ok = false` for any
// other font.
@(private)
font_type1_axes :: proc(self: ^Font) -> (axes: []Variation_Axis_Record, ok: bool) {
	shared := font_shared(self)
	if shared_font_multiple_master(shared) == nil {
		return nil, false
	}
	return shared_font_type1_axes(shared), true
}

// Returns a Type 1 font drawn at this instance's location, or `ok = false`
// for a font of another kind.
@(private)
font_type1_instance :: proc(self: ^Font) -> (instance: Type1_Instance, ok: bool) {
	kind := shared_font_kind(font_shared(self))
	font := kind.(^Type1_Font) or_return
	if varied, is_varied := self.(^Varied_Instance); is_varied {
		if type1, is_type1 := &varied.kind.(Varied_Type1); is_type1 {
			return type1_font_instance(font, type1.weights[:]), true
		}
	}
	return type1_font_default_instance(font), true
}

// Returns the horizontal glyph metrics, from `HMTX` or `hmtx`.
@(private)
font_h_metric_records :: proc(self: ^Font) -> ^Glyph_Metric_Records {
	return shared_font_h_metric_records(font_shared(self))
}

// Returns the vertical glyph metrics, from `VMTX` or `vmtx`.
@(private)
font_v_metric_records :: proc(self: ^Font) -> ^Glyph_Metric_Records {
	return shared_font_v_metric_records(font_shared(self))
}

// Returns the outline tables, or nil if the font has none.
@(private)
font_selected_glyf_loca :: proc(self: ^Font) -> ^Glyf_Loca {
	return shared_font_selected_glyf_loca(font_shared(self))
}

// Returns `HVAR`, or nil without it.
@(private)
font_hvar :: proc(self: ^Font) -> ^Hvar {
	return shared_font_hvar(font_shared(self))
}

// Returns `VVAR`, or nil without it.
@(private)
font_vvar :: proc(self: ^Font) -> ^Vvar {
	return shared_font_vvar(font_shared(self))
}

// Returns `GVAR`, or `gvar` without it, or nil without either.
@(private)
font_selected_gvar :: proc(self: ^Font) -> ^Selected_Gvar {
	return shared_font_selected_gvar(font_shared(self))
}

// Returns the `gvar` shared tuple scalars at this location, computed
// once.
@(private)
font_gvar_scalars :: proc(self: ^Font) -> []font_types.Fixed {
	return font_location_scalars(
		self,
		proc(sfnt: ^Varied_Sfnt) -> ^Once([]font_types.Fixed) {
			return &sfnt.gvar_scalars
		},
		proc(varied: ^Varied_Instance) -> []font_types.Fixed {
			gvar := shared_font_selected_gvar(varied.font)
			if gvar == nil {
				return nil
			}
			Env :: struct {
				gvar:   ^Selected_Gvar, // Borrowed: valid for the call.
				varied: ^Varied_Instance, // Borrowed: valid for the call.
			}
			env := Env{gvar, varied}
			return scalars_with(
				int(selected_gvar_shared_tuple_count(gvar)),
				proc(out: []font_types.Fixed, e: ^Env) -> int {
					return selected_gvar_compute_scalars(e.gvar, e.varied.coords[:], out)
				},
				&env,
				varied.contents_allocator,
			)
		},
	)
}

// Returns the `HVAR` region scalars at this location, computed once.
@(private)
font_hvar_scalars :: proc(self: ^Font) -> []font_types.Fixed {
	return font_location_scalars(self, proc(sfnt: ^Varied_Sfnt) -> ^Once([]font_types.Fixed) {
		return &sfnt.hvar_scalars
	}, proc(varied: ^Varied_Instance) -> []font_types.Fixed {
		if hvar := shared_font_hvar(varied.font); hvar != nil {
			if store, err := hvar_item_variation_store(hvar); err == nil {
				return store_scalars(&store, varied.coords[:], varied.contents_allocator)
			}
		}
		return store_scalars(nil, varied.coords[:], varied.contents_allocator)
	})
}

// Returns the `VVAR` region scalars at this location, computed once.
@(private)
font_vvar_scalars :: proc(self: ^Font) -> []font_types.Fixed {
	return font_location_scalars(self, proc(sfnt: ^Varied_Sfnt) -> ^Once([]font_types.Fixed) {
		return &sfnt.vvar_scalars
	}, proc(varied: ^Varied_Instance) -> []font_types.Fixed {
		if vvar := shared_font_vvar(varied.font); vvar != nil {
			if store, err := vvar_item_variation_store(vvar); err == nil {
				return store_scalars(&store, varied.coords[:], varied.contents_allocator)
			}
		}
		return store_scalars(nil, varied.coords[:], varied.contents_allocator)
	})
}

// Returns the `COLR` region scalars at this location, computed once.
@(private)
font_colr_scalars :: proc(self: ^Font) -> []font_types.Fixed {
	return font_location_scalars(self, proc(sfnt: ^Varied_Sfnt) -> ^Once([]font_types.Fixed) {
		return &sfnt.colr_scalars
	}, proc(varied: ^Varied_Instance) -> []font_types.Fixed {
		store: ^Item_Variation_Store
		if tables := shared_font_colr_tables(varied.font); tables != nil {
			if var_store, ok := &tables.var_store.?; ok {
				store = var_store
			}
		}
		return store_scalars(store, varied.coords[:], varied.contents_allocator)
	})
}

// Returns the scalars `cache` selects for this location, filling it
// with `compute` the first time. The default location needs none.
//
// `compute` returns memory from the instance's `contents_allocator`, which
// the cache then owns.
@(private = "file")
font_location_scalars :: proc(
	self: ^Font,
	cache: proc(sfnt: ^Varied_Sfnt) -> ^Once([]font_types.Fixed),
	compute: proc(varied: ^Varied_Instance) -> []font_types.Fixed,
) -> []font_types.Fixed {
	varied, is_varied := self.(^Varied_Instance)
	if !is_varied {
		return {}
	}
	sfnt, is_sfnt := &varied.kind.(Varied_Sfnt)
	if !is_sfnt {
		return {}
	}
	Env :: struct {
		varied:  ^Varied_Instance, // Borrowed: valid for the call.
		compute: proc(varied: ^Varied_Instance) -> []font_types.Fixed,
	}
	env := Env{varied, compute}
	return once_get_or_init(cache(sfnt), proc(e: ^Env) -> []font_types.Fixed {
				return e.compute(e.varied)
			}, &env)^
}

// Returns the `CFF` charstring outlines from SFNT tables, or nil without
// them.
@(private)
font_cff :: proc(self: ^Font) -> ^Cff_Font {
	return shared_font_cff(font_shared(self))
}

// Returns the charstrings for `source`, or nil if the font has none.
//
// For an SFNT font, these come from the `CFF2` or `CFF` table. A
// standalone CFF font provides its own charstrings as `CFF`.
@(private)
font_charstrings :: proc(self: ^Font, source: Outline_Source) -> ^Cff_Font {
	shared := font_shared(self)
	#partial switch source {
	case .Cff2:
		return shared_font_cff2(shared)
	case .Cff:
		if cff := shared_font_cff(shared); cff != nil {
			return cff
		}
		return shared_font_standalone_cff(shared)
	}
	return nil
}

// Returns subfont `index` of the charstrings for `source`, parsed at
// this instance's location; `ok = false` if it can't be read.
//
// The first `CACHED_SUBFONTS` subfonts are parsed once and kept,
// since nearly every glyph in a font shares one of them. A standalone
// CFF font parses them when the font is read. An SFNT font parses each
// once per location, when a glyph first needs it. A subfont past them
// is parsed each time it is asked for, so a font with thousands of
// subfonts costs no more memory than one with eight.
@(private)
font_cff_subfont :: proc(self: ^Font, source: Outline_Source, index: u16) -> (subfont: Subfont, ok: bool) {
	read :: proc(cff: ^Cff_Font, index: u16, coords: []Normalized_Coord) -> (subfont: Subfont, ok: bool) {
		err: Error
		subfont, err = cff_font_subfont(cff, index, coords)
		return subfont, err == .None
	}

	cff := font_charstrings(self, source)
	if cff == nil {
		return {}, false
	}
	if kept, is_standalone := shared_font_standalone_cff_subfonts(font_shared(self)); is_standalone {
		if int(index) < len(kept) {
			return kept[index].?
		}
		return read(cff, index, {})
	}
	location := font_sfnt_location(self)
	if location == nil {
		return {}, false
	}
	cache := &location.cff2_subfonts if source == .Cff2 else &location.cff_subfonts
	coords := font_normalized_coords(self)
	Cells_Env :: struct {
		cff:       ^Cff_Font, // Borrowed: valid for the call.
		allocator: runtime.Allocator,
	}
	cells_env := Cells_Env{cff, font_contents_allocator(self)}
	subfonts := once_get_or_init(cache, proc(e: ^Cells_Env) -> []Once(Maybe(Subfont)) {
			count := min(int(cff_font_num_subfonts(e.cff)), CACHED_SUBFONTS)
			return make([]Once(Maybe(Subfont)), count, e.allocator)
		}, &cells_env)^
	if int(index) >= len(subfonts) {
		return read(cff, index, coords)
	}
	Subfont_Env :: struct {
		cff:    ^Cff_Font, // Borrowed: valid for the call.
		index:  u16,
		coords: []Normalized_Coord, // Borrowed: valid for the call.
	}
	subfont_env := Subfont_Env{cff, index, coords}
	return once_get_or_init(&subfonts[index], proc(e: ^Subfont_Env) -> Maybe(Subfont) {
				if found, readable := read(e.cff, e.index, e.coords); readable {
					return found
				}
				return nil
			}, &subfont_env).?
}

// Returns `true` if the font has glyphs from `source`, one of the
// bitmap tables, `COLR` or `VARC`.
//
// Each source is probed the first time it is asked about and the answer
// kept, so asking loads no table that measuring with it would not.
@(private)
font_has_layered_source :: proc(self: ^Font, source: Glyph_Source) -> bool {
	sfnt := shared_font_sfnt(font_shared(self))
	if sfnt == nil {
		return false
	}
	shift := 2 * (u32(source) - 1)
	switch (sync.atomic_load_explicit(&sfnt.glyph_sources, .Relaxed) >> shift) & 3 {
	case SOURCE_ABSENT:
		return false
	case SOURCE_PRESENT:
		return true
	}
	present: bool
	#partial switch source {
	case .Sbix, .Cbdt, .Ebdt:
		strikes := font_bitmap_strikes_with(self, glyph_source_order_make({source}))
		present = !bitmap_strikes_is_empty(&strikes)
	case .Colr:
		present = !color_glyphs_is_empty(font_color_glyphs(self))
	case .Varc:
		present = font_varc_outlines(self) != nil
	case:
		return false
	}
	state := SOURCE_PRESENT if present else SOURCE_ABSENT
	sync.atomic_or_explicit(&sfnt.glyph_sources, state << shift, .Relaxed)
	return present
}

// Returns `true` if the font has glyphs from any bitmap table, `COLR`
// or `VARC` that `order` lists.
//
// Reads the cached results once and probes only the sources not yet
// checked.
@(private)
font_has_layered_source_in :: proc(self: ^Font, order: Glyph_Source_Order) -> bool {
	sfnt := shared_font_sfnt(font_shared(self))
	if sfnt == nil {
		return false
	}
	known := sync.atomic_load_explicit(&sfnt.glyph_sources, .Relaxed)
	it := glyph_source_order_iter(order)
	for source in glyph_source_order_iter_next(&it) {
		#partial switch source {
		case .Sbix, .Cbdt, .Ebdt, .Colr, .Varc:
		case:
			continue
		}
		switch (known >> (2 * (u32(source) - 1))) & 3 {
		case SOURCE_ABSENT:
			continue
		case SOURCE_PRESENT:
			return true
		}
		if font_has_layered_source(self, source) {
			return true
		}
	}
	return false
}

when ODIN_TEST {
	// Returns the probed state of the bitmap, color and composite sources.
	@(private)
	font_probed_glyph_sources :: proc(self: ^Font) -> u32 {
		sfnt := shared_font_sfnt(font_shared(self))
		if sfnt == nil {
			return 0
		}
		return sync.atomic_load_explicit(&sfnt.glyph_sources, .Relaxed)
	}
}

// Returns the variable composites, read once for the font, or nil without
// them.
@(private)
font_varc_outlines :: proc(self: ^Font) -> ^Outlines {
	return shared_font_varc_outlines(font_shared(self))
}

// Returns `COLR` with its variation tables, read once for the font, or nil
// without it.
@(private)
font_colr_tables :: proc(self: ^Font) -> ^Colr_Tables {
	return shared_font_colr_tables(font_shared(self))
}

// Returns `CPAL`, read once for the font, or nil without it.
@(private)
font_cpal :: proc(self: ^Font) -> ^Cpal {
	return shared_font_cpal(font_shared(self))
}

// Returns `sbix`, read once for the font, or nil without it.
@(private)
font_sbix :: proc(self: ^Font) -> ^Sbix {
	return shared_font_sbix(font_shared(self))
}

// Returns `CBLC` and `CBDT`, read once for the font, or nil without them.
@(private)
font_cbdt :: proc(self: ^Font) -> ^Cbdt_Tables {
	return shared_font_cbdt(font_shared(self))
}

// Returns `EBLC` and `EBDT`, read once for the font, or nil without them.
@(private)
font_ebdt :: proc(self: ^Font) -> ^Ebdt_Tables {
	return shared_font_ebdt(font_shared(self))
}

// Returns `VORG`, or nil without it.
@(private)
font_vorg :: proc(self: ^Font) -> ^Vorg {
	return shared_font_vorg(font_shared(self))
}

// A font as the data `outline_plan_load` reads. Load through
// `&context_.outline_context`.
Font_Outline_Context :: struct {
	// The interface this implements.
	outline_context: Outline_Context,
	font:            ^Font, // Borrowed: valid while the context is used.
}

// Returns `font` as an outline context, which borrows it.
font_outline_context :: proc(font: ^Font) -> Font_Outline_Context {
	return {outline_context = {vtable = &font_outline_context_vtable}, font = font}
}

@(private = "file", rodata)
font_outline_context_vtable := Outline_Context_VTable {
	glyph                = font_outline_context_glyph,
	glyph_variation_data = font_outline_context_glyph_variation_data,
	has_gvar             = font_outline_context_has_gvar,
	phantom_point_deltas = font_outline_context_phantom_point_deltas,
	coords               = font_outline_context_coords,
	gvar_scalars         = font_outline_context_gvar_scalars,
	units_per_em         = font_outline_context_units_per_em,
	h_metrics            = font_outline_context_h_metrics,
	v_metrics            = font_outline_context_v_metrics,
	h_line_metrics       = font_outline_context_h_line_metrics,
	has_hvar             = font_outline_context_has_hvar,
}

@(private = "file")
outline_context_font :: proc(ctx: ^Outline_Context) -> ^Font {
	return container_of(ctx, Font_Outline_Context, "outline_context").font
}

@(private = "file")
font_outline_context_glyph :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	found: Loca_Glyph,
	ok: bool,
) {
	tables := font_selected_glyf_loca(outline_context_font(ctx))
	if tables == nil {
		return {}, false
	}
	return loca_get(&tables.loca, glyph, &tables.glyf)
}

@(private = "file")
font_outline_context_glyph_variation_data :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	data: Glyph_Variation_Data,
	ok: bool,
) {
	gvar := font_selected_gvar(outline_context_font(ctx))
	if gvar == nil {
		return {}, false
	}
	err: Read_Error
	data, err, ok = selected_gvar_glyph_variation_data(gvar, glyph)
	return data, ok && err == nil
}

@(private = "file")
font_outline_context_has_gvar :: proc(ctx: ^Outline_Context) -> bool {
	return font_selected_gvar(outline_context_font(ctx)) != nil
}

@(private = "file")
font_outline_context_phantom_point_deltas :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	deltas: [PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	font := outline_context_font(ctx)
	tables := font_selected_glyf_loca(font)
	if tables == nil {
		return {}, false
	}
	gvar := font_selected_gvar(font)
	if gvar == nil {
		return {}, false
	}
	return selected_gvar_phantom_point_deltas_with_scalars(
		gvar,
		&tables.glyf,
		&tables.loca,
		font_normalized_coords(font),
		font_gvar_scalars(font),
		glyph,
	)
}

@(private = "file")
font_outline_context_gvar_scalars :: proc(ctx: ^Outline_Context) -> []font_types.Fixed {
	return font_gvar_scalars(outline_context_font(ctx))
}

@(private = "file")
font_outline_context_coords :: proc(ctx: ^Outline_Context) -> []font_types.F2_Dot14 {
	return font_normalized_coords(outline_context_font(ctx))
}

@(private = "file")
font_outline_context_units_per_em :: proc(ctx: ^Outline_Context) -> u16 {
	return font_units_per_em(outline_context_font(ctx))
}

@(private = "file")
font_outline_context_h_metrics :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	side_bearing, advance: i32,
) {
	font := outline_context_font(ctx)
	metrics := font_h_metric_records(font)
	stated := glyph_metric_records_stated_side_bearing(metrics, glyph) or_else font_types.F48_DOT16_ZERO
	side_bearing = font_types.f48_dot16_to_i32(stated)
	advance = font_types.f48_dot16_to_i32(glyph_metric_records_stated_advance(metrics, font_num_glyphs(font), glyph))
	return side_bearing, advance
}

@(private = "file")
font_outline_context_v_metrics :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	side_bearing, advance: i32,
	ok: bool,
) {
	font := outline_context_font(ctx)
	metrics := font_v_metric_records(font)
	if glyph_metric_records_is_empty(metrics) {
		return 0, 0, false
	}
	stated := glyph_metric_records_stated_side_bearing(metrics, glyph) or_else font_types.F48_DOT16_ZERO
	side_bearing = font_types.f48_dot16_to_i32(stated)
	advance = font_types.f48_dot16_to_i32(glyph_metric_records_stated_advance(metrics, font_num_glyphs(font), glyph))
	return side_bearing, advance, true
}

@(private = "file")
font_outline_context_h_line_metrics :: proc(ctx: ^Outline_Context) -> (ascender, descender: i32) {
	line, ok := metrics_h_line(shared_font_metrics(font_shared(outline_context_font(ctx))))
	if !ok {
		return 0, 0
	}
	return font_types.f48_dot16_to_i32(line.ascender), font_types.f48_dot16_to_i32(line.descender)
}

@(private = "file")
font_outline_context_has_hvar :: proc(ctx: ^Outline_Context) -> bool {
	return font_hvar(outline_context_font(ctx)) != nil
}

// The underlying type of a font. It borrows the font.
Kind :: union #no_nil {
	// An SFNT-based font represented by a set of tables and an index.
	Kind_Sfnt,
	// An Adobe Type 1 font.
	^Type1_Font, // Borrowed: valid until the font is destroyed.
	// A standalone CFF font with an associated index.
	Kind_Cff,
}

Kind_Sfnt :: struct {
	tables: ^Tables, // Borrowed: valid until the font is destroyed.
	index:  u32,
}

Kind_Cff :: struct {
	font:  Cff_Font, // Borrowed: valid until the font is destroyed.
	index: u32,
}

// Builder for configuring a font instance.
//
// The procs that take the builder by value take ownership of it and return it.
// `instance_builder_build` consumes it; a builder that builds nothing is
// destroyed with `instance_builder_destroy`.
Instance_Builder :: struct {
	font:        ^Shared_Font,
	coords:      Coord_Storage, // Owned.
	// The blend coordinates of a Type 1 multiple master location, which
	// `coords` holds rounded to 2.14. The weights are computed from these.
	type1_blend: [dynamic]font_types.Fixed, // Owned.
	// The allocator of the builder and of the instance it builds.
	allocator:   runtime.Allocator,
}

instance_builder_destroy :: proc(self: ^Instance_Builder) {
	support.arc_release(self.font)
	delete(self.coords)
	delete(self.type1_blend)
	self^ = {}
}

// Sets the variations for the font instance from an unordered sequence of
// variations in user space.
//
// Omitted axes will be set to their default values. Unsupported axes are
// ignored. If an axis is specified multiple times, the last value is used.
//
// This will overwrite any previous variation settings.
instance_builder_variations :: proc(self: Instance_Builder, variations: []Variation) -> Instance_Builder {
	builder := self
	instance_builder_set_variations(&builder, variations)
	return builder
}

// Sets the variations for the font instance from an ordered sequence
// of normalized coordinates.
//
// If the number of provided coordinates is less than the number of axes,
// the remaining axes will be set to their default values. If the number
// of provided coordinates is greater than the number of axes, the extra
// coordinates will be ignored.
//
// This will overwrite any previous variation settings.
instance_builder_normalized_coords :: proc(self: Instance_Builder, coords: []Normalized_Coord) -> Instance_Builder {
	builder := self
	instance_builder_set_coords(&builder, coords)
	return builder
}

// Sets the variations for the font instance from a named instance.
//
// If the given named instance index is invalid, then variation settings
// will be reset to default.
//
// This will overwrite any previous variation settings.
instance_builder_named_instance :: proc(self: Instance_Builder, index: u32) -> Instance_Builder {
	builder := self
	instance_builder_set_named_instance(&builder, index)
	return builder
}

// Sets the variations for the font instance from a named instance, with
// additional overrides.
//
// If the given named instance index is invalid, then it is ignored and
// only overrides are applied.
//
// This will overwrite any previous variation settings.
instance_builder_named_instance_with_overrides :: proc(
	self: Instance_Builder,
	index: u32,
	overrides: []Variation,
) -> Instance_Builder {
	builder := self
	instance_builder_set_named_instance_with_overrides(&builder, index, overrides)
	return builder
}

// Builds the font instance. Takes ownership of the builder; destroy the
// result with `font_destroy`.
instance_builder_build :: proc(self: Instance_Builder) -> Font {
	builder := self
	defer instance_builder_destroy(&builder) // what the font did not take
	// An all-default location is just the font, so nothing needs owning.
	// This is what keeps `Varied_Instance.coords` non-empty.
	if len(builder.coords) == 0 {
		return support.arc_clone(builder.font)
	}
	kind: Varied_Kind
	switch &repr in builder.font.kind {
	case Sfnt_Caches:
		kind = Varied_Sfnt {
			location = SFNT_LOCATION_DEFAULT,
		}
	case Type1_Data:
		mm := type1_font_multiple_master(&repr.font)
		if mm == nil {
			return support.arc_clone(builder.font)
		}
		weights := make([dynamic]font_types.Fixed, mm.num_masters, builder.allocator)
		multiple_master_blend_to_weights(mm, builder.type1_blend[:], weights[:])
		kind = Varied_Type1{weights}
	// A standalone CFF font has no axes, so no coordinates reach
	// here; it is at its default location.
	case Standalone_Cff_Data:
		return support.arc_clone(builder.font)
	}
	varied := support.arc_create(
		Varied_Instance {
			font = builder.font,
			coords = builder.coords,
			kind = kind,
			contents_allocator = builder.allocator,
		},
		varied_instance_destroy,
		builder.allocator,
	)
	builder.font, builder.coords = {}, {} // moved into `varied`
	return varied
}

@(private = "file")
instance_builder_set_variations :: proc(self: ^Instance_Builder, variations: []Variation) {
	if mm := shared_font_multiple_master(self.font); mm != nil {
		// Design coordinates, starting from each axis's default.
		axes := shared_font_type1_axes(self.font)
		design := make([]font_types.Fixed, len(axes), context.temp_allocator)
		for axis, i in axes {
			design[i] = variation_axis_record_default_value(axis)
		}
		named := make([]bool, len(design), context.temp_allocator)
		for variation in variations {
			for axis, i in axes {
				if variation_axis_record_axis_tag(axis) == variation.tag {
					design[i] = font_types.fixed_from_f64(f64(variation.value))
					named[i] = true
				}
			}
		}
		blend := make([dynamic]font_types.Fixed, len(design), self.allocator)
		multiple_master_design_to_blend(mm, design, blend[:])
		// An axis no variation names keeps the default blend. Its
		// default design coordinate doesn't always map back to it.
		default := make([]font_types.Fixed, len(design), context.temp_allocator)
		multiple_master_default_blend(mm, default)
		for &value, i in blend {
			if !named[i] {
				value = default[i]
			}
		}
		instance_builder_set_type1_blend(self, blend)
		return
	}
	tables := shared_font_tables(self.font)
	fvar_, fvar_err := table_provider_fvar(tables)
	if fvar_err != nil {
		clear(&self.coords)
		return
	}
	avar, avar_err := table_provider_avar(tables)
	set_variations(&fvar_, &avar if avar_err == nil else nil, &self.coords, variations)
}

@(private = "file")
instance_builder_set_coords :: proc(self: ^Instance_Builder, coords: []Normalized_Coord) {
	if mm := shared_font_multiple_master(self.font); mm != nil {
		// Blend coordinates, with the default blend for any not given.
		blend := make([dynamic]font_types.Fixed, len(mm.axes), self.allocator)
		multiple_master_default_blend(mm, blend[:])
		for &dst, i in blend[:min(len(blend), len(coords))] {
			dst = font_types.f2_dot14_to_fixed(coords[i])
		}
		instance_builder_set_type1_blend(self, blend)
		return
	}
	fvar_, fvar_err := table_provider_fvar(shared_font_tables(self.font))
	if fvar_err != nil {
		clear(&self.coords)
		return
	}
	resize(&self.coords, int(fvar_axis_count(&fvar_)))
	for &dst, i in self.coords {
		dst = coords[i] if i < len(coords) else font_types.F2_DOT14_ZERO
	}
	clear_if_all_zeroes(&self.coords)
}

// Sets the location of a Type 1 multiple master font.
//
// Every blend is kept, even all zeros, which is a master rather than
// the font's default.
//
// The weights are computed from `blend` itself. The coordinates are
// those the weights give back, which rounding in the weights can move
// from `blend` by the smallest step, as FreeType reports them.
//
// Takes ownership of `blend`, which comes from the builder's allocator.
@(private = "file")
instance_builder_set_type1_blend :: proc(self: ^Instance_Builder, blend: [dynamic]font_types.Fixed) {
	blend := blend
	mm := shared_font_multiple_master(self.font)
	if mm == nil {
		delete(blend)
		return
	}
	weights := make([]font_types.Fixed, mm.num_masters, context.temp_allocator)
	multiple_master_blend_to_weights(mm, blend[:], weights)
	reported := make([]font_types.Fixed, len(blend), context.temp_allocator)
	multiple_master_weights_to_blend(mm, weights, reported)
	resize(&self.coords, len(reported))
	for value, i in reported {
		self.coords[i] = font_types.fixed_to_f2dot14(value)
	}
	delete(self.type1_blend)
	self.type1_blend = blend
}

@(private = "file")
instance_builder_set_named_instance :: proc(self: ^Instance_Builder, index: u32) {
	tables := shared_font_tables(self.font)
	fvar_, fvar_err := table_provider_fvar(tables)
	if fvar_err != nil {
		clear(&self.coords)
		return
	}
	avar, avar_err := table_provider_avar(tables)
	variations := make([dynamic]Variation, context.temp_allocator)
	named_instance_variations_append(&variations, &fvar_, index)
	set_variations(&fvar_, &avar if avar_err == nil else nil, &self.coords, variations[:])
}

@(private = "file")
instance_builder_set_named_instance_with_overrides :: proc(
	self: ^Instance_Builder,
	index: u32,
	overrides: []Variation,
) {
	// A Type 1 multiple master font has no named instances, so only the
	// overrides apply.
	if shared_font_multiple_master(self.font) != nil {
		instance_builder_set_variations(self, overrides)
		return
	}
	tables := shared_font_tables(self.font)
	fvar_, fvar_err := table_provider_fvar(tables)
	if fvar_err != nil {
		clear(&self.coords)
		return
	}
	avar, avar_err := table_provider_avar(tables)
	variations := make([dynamic]Variation, context.temp_allocator)
	named_instance_variations_append(&variations, &fvar_, index)
	append(&variations, ..overrides)
	set_variations(&fvar_, &avar if avar_err == nil else nil, &self.coords, variations[:])
}

// Appends the variations of the named instance at `index` to `out`; none if
// there is no such instance.
@(private = "file")
named_instance_variations_append :: proc(out: ^[dynamic]Variation, fvar_: ^Fvar, index: u32) {
	arrays, arrays_err := fvar_axis_instance_arrays(fvar_)
	if arrays_err != nil {
		return
	}
	axes := axis_instance_arrays_axes(&arrays)
	instances := axis_instance_arrays_instances(&arrays)
	instance, instance_err := computed_array_get(&instances, int(index))
	if instance_err != nil {
		return
	}
	for axis, i in axes[:min(len(axes), len(instance.coordinates))] {
		coord := font_types.big_endian_get(instance.coordinates[i])
		append(out, Variation{tag = variation_axis_record_axis_tag(axis), value = font_types.fixed_to_f32(coord)})
	}
}

// Sets `coords` to the location that `variations` give, empty for the default
// location.
//
// `avar` is nil when the font has no readable `avar` table.
@(private = "file")
set_variations :: proc(fvar_: ^Fvar, avar: ^Avar, coords: ^Coord_Storage, variations: []Variation) {
	resize(coords, int(fvar_axis_count(fvar_)))
	user_coords := make([]Fvar_User_Coord, len(variations), context.temp_allocator)
	for variation, i in variations {
		user_coords[i] = {variation.tag, font_types.fixed_from_f64(f64(variation.value))}
	}
	fvar_user_to_normalized(fvar_, avar, user_coords, coords[:])
	clear_if_all_zeroes(coords)
}

// The state every instance of a font shares.
//
// Thread safe: its caches fill once.
@(private)
Shared_Font :: struct {
	using arc:          support.Arc,
	source:             Source,
	kind:               Kind_Repr,
	// Storage cell for lazily loaded HarfRust shaping data.
	shaping_data:       Once(support.Erased),
	// The caches of the default location, shared by every default instance.
	// A varied instance keeps its own.
	default_location:   Location_Caches,
	// The allocator of everything the font owns, its lazily filled caches
	// included.
	contents_allocator: runtime.Allocator,
}

// Creates a new font from the given source and font index.
//
// See `font_make` for how `index` is used. Takes ownership of `source`.
@(private = "file")
shared_font_create :: proc(
	source: Source,
	index: u32,
	allocator: runtime.Allocator,
) -> (
	font: ^Shared_Font,
	ok: bool,
) {
	source := source
	kind: Kind_Repr
	found := false
	if tables, tables_ok := tables_make(source_clone(source), index, allocator); tables_ok {
		shared_tables := support.arc_create(tables, tables_destroy, allocator)
		kind = Sfnt_Caches {
			tables           = shared_tables,
			index            = index,
			default_location = SFNT_LOCATION_DEFAULT,
		}
		found = true
	} else if blob, is_blob := source.(Blob); is_blob {
		if format, has_format := format_make(blob_bytes(blob)); has_format {
			#partial switch count in format {
			case Format_Type1:
				if type1, type1_err := type1_font_make(blob_bytes(blob), allocator); type1_err == .None {
					data := Type1_Data {
						font = type1,
					}
					if mm := type1_font_multiple_master(&data.font); mm != nil {
						data.axes = type1_axis_records(mm, allocator)
					}
					kind = data
					found = true
				}
			case Format_Cff:
				if index < u32(count) {
					kind, found = standalone_cff_data_make(blob, index, allocator)
				}
			}
		}
	}
	if !found {
		source_destroy(&source)
		return {}, false
	}
	font = support.arc_create(
		Shared_Font{source = source, kind = kind, contents_allocator = allocator},
		shared_font_destroy,
		allocator,
	)
	return font, true
}

// Returns the underlying kind of the font.
@(private)
shared_font_kind :: proc(self: ^Shared_Font) -> Kind {
	switch &kind in self.kind {
	case Sfnt_Caches:
		return Kind_Sfnt{kind.tables, kind.index}
	case Type1_Data:
		return &kind.font
	case Standalone_Cff_Data:
		return Kind_Cff{kind.font, kind.index}
	}
	return {}
}

// Returns the design space of a Type 1 multiple master font, or nil for any
// other font.
@(private = "file")
shared_font_multiple_master :: proc(self: ^Shared_Font) -> ^Multiple_Master {
	if type1, ok := &self.kind.(Type1_Data); ok {
		return type1_font_multiple_master(&type1.font)
	}
	return nil
}

// Returns the axes of a Type 1 multiple master font, which is empty
// for any other font.
@(private = "file")
shared_font_type1_axes :: proc(self: ^Shared_Font) -> []Variation_Axis_Record {
	if type1, ok := &self.kind.(Type1_Data); ok {
		return type1.axes
	}
	return {}
}

// Returns the metrics describing the font as a whole, at its default
// location.
@(private)
shared_font_metrics :: proc(self: ^Shared_Font) -> ^Metrics {
	return once_get_or_init(&self.default_location.metrics, proc(self: ^Shared_Font) -> Metrics {
			kind := shared_font_kind(self)
			switch &font in kind {
			case ^Type1_Font:
				return metrics_from_type1(font)
			case Kind_Cff:
				return metrics_from_cff(&font.font)
			case Kind_Sfnt:
				return metrics_from_sfnt(shared_font_tables(self), {})
			}
			return {}
		}, self)
}

// Returns the style measurements at the font's default location.
@(private = "file")
shared_font_style_metrics :: proc(self: ^Shared_Font) -> ^Style_Metrics {
	return once_get_or_init(&self.default_location.style_metrics, proc(self: ^Shared_Font) -> ^Style_Metrics {
				metrics: Style_Metrics
				kind := shared_font_kind(self)
				switch &font in kind {
				case ^Type1_Font:
					metrics = style_metrics_from_type1(font)
				case Kind_Cff:
					metrics = style_metrics_from_cff(&font.font)
				case Kind_Sfnt:
					metrics = style_metrics_from_sfnt(shared_font_tables(self), {})
				}
				return new_clone(metrics, self.contents_allocator)
			}, self)^
}

// Returns the number of glyphs in the font.
//
// Fixed for the font: no location varies it.
@(private)
shared_font_num_glyphs :: proc(self: ^Shared_Font) -> u32 {
	return shared_font_metrics(self).num_glyphs
}

// Returns the size of the em square, in font units.
//
// Fixed for the font: no location varies it.
@(private = "file")
shared_font_units_per_em :: proc(self: ^Shared_Font) -> u16 {
	return shared_font_metrics(self).units_per_em
}

// Returns the caches of an SFNT font, or nil for a font of another
// kind.
@(private)
shared_font_sfnt :: proc(self: ^Shared_Font) -> ^Sfnt_Caches {
	if sfnt, ok := &self.kind.(Sfnt_Caches); ok {
		return sfnt
	}
	return nil
}

// Returns the tables behind this font, for a cache that holds them, or nil
// for a font of another kind. The result is borrowed.
@(private)
shared_font_tables_arc :: proc(self: ^Shared_Font) -> ^Tables {
	if sfnt := shared_font_sfnt(self); sfnt != nil {
		return sfnt.tables
	}
	return nil
}

// Returns the selected character maps, parsed once for the font, or nil for
// a font without SFNT tables.
@(private)
shared_font_unicode_charmap :: proc(self: ^Shared_Font) -> ^Sfnt_Unicode_Charmap {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_get(&sfnt.charmap, sfnt.tables, sfnt_unicode_charmap_read)
}

// Returns all selectable cmap subtables, parsed on first use, or nil for a
// font without SFNT tables.
@(private)
shared_font_encodings :: proc(self: ^Shared_Font) -> ^Encoding_Tables {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return owned_table_cell_get(
		&sfnt.encodings,
		sfnt.tables,
		self.contents_allocator,
		encoding_tables_read,
		encoding_tables_destroy,
	)
}

// Returns the Unicode charmap of a standalone CFF font, or nil for any other
// font. It is empty, as it would come from glyph names (ps_charmap.odin).
@(private)
shared_font_standalone_cff_unicode_charmap :: proc(self: ^Shared_Font) -> ^Unicode_Charmap {
	cff, ok := &self.kind.(Standalone_Cff_Data)
	if !ok {
		return nil
	}
	return once_get_or_init(&cff.unicode_charmap, proc() -> Unicode_Charmap {return {}})
}

// Returns the horizontal glyph metrics, parsed once for the font.
@(private = "file")
shared_font_h_metric_records :: proc(self: ^Shared_Font) -> ^Glyph_Metric_Records {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return &empty_glyph_metrics
	}
	return table_cell_get(&sfnt.h_metrics, sfnt.tables, proc(tables: ^Tables) -> Glyph_Metric_Records {
		if records, err := table_provider_h_glyph_metric_records(tables); err == nil {
			return records
		}
		return {}
	})
}

// Returns the vertical glyph metrics, parsed once for the font.
//
// Read on demand, unlike the horizontal metrics: most text is
// horizontal and never asks.
@(private = "file")
shared_font_v_metric_records :: proc(self: ^Shared_Font) -> ^Glyph_Metric_Records {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return &empty_glyph_metrics
	}
	return table_cell_get(&sfnt.v_metrics, sfnt.tables, proc(tables: ^Tables) -> Glyph_Metric_Records {
		if records, err := table_provider_v_glyph_metric_records(tables); err == nil {
			return records
		}
		return {}
	})
}

// Returns the outline tables, parsed once for the font.
//
// Outlines and metrics in both directions read these, so they are
// shared rather than parsed by each.
@(private = "file")
shared_font_selected_glyf_loca :: proc(self: ^Shared_Font) -> ^Glyf_Loca {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_find(&sfnt.glyf_loca, sfnt.tables, glyf_loca_read)
}

// Returns `HVAR`, parsed once for the font.
@(private = "file")
shared_font_hvar :: proc(self: ^Shared_Font) -> ^Hvar {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_find(&sfnt.hvar, sfnt.tables, hvar_table_read)
}

// Returns `VVAR`, parsed once for the font.
@(private = "file")
shared_font_vvar :: proc(self: ^Shared_Font) -> ^Vvar {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_find(&sfnt.vvar, sfnt.tables, vvar_table_read)
}

// Returns `GVAR`, or `gvar` without it, parsed once for the font.
//
// Typically about half a variable font, so nothing should ask for this
// that another table can answer.
@(private = "file")
shared_font_selected_gvar :: proc(self: ^Shared_Font) -> ^Selected_Gvar {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_find(&sfnt.gvar, sfnt.tables, gvar_table_read)
}

// Returns `VORG`, parsed once for the font.
@(private = "file")
shared_font_vorg :: proc(self: ^Shared_Font) -> ^Vorg {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_find(&sfnt.vorg, sfnt.tables, vorg_table_read)
}

// Returns the `CFF2` charstring outlines, parsed once for the font.
//
// Reading one means running it, so nothing here is parsed per glyph
// beyond what a charstring itself needs.
@(private = "file")
shared_font_cff2 :: proc(self: ^Shared_Font) -> ^Cff_Font {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_find(&sfnt.cff2, sfnt.tables, cff2_font_read)
}

// Returns the `CFF` charstring outlines, parsed once for the font.
@(private = "file")
shared_font_cff :: proc(self: ^Shared_Font) -> ^Cff_Font {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return table_cell_find(&sfnt.cff, sfnt.tables, cff_font_read)
}

// Returns the charstrings of a standalone CFF font, or nil for any other
// font.
@(private)
shared_font_standalone_cff :: proc(self: ^Shared_Font) -> ^Cff_Font {
	if cff, ok := &self.kind.(Standalone_Cff_Data); ok {
		return &cff.font
	}
	return nil
}

// Returns the glyph for each CID of a standalone CID-keyed font, built
// once; `ok = false` for any other font.
//
// As in FreeType, the table ends at the largest CID and the first glyph
// with a CID is kept.
@(private = "file")
shared_font_cid_glyphs :: proc(self: ^Shared_Font) -> (glyphs: []u16, ok: bool) {
	data := (&self.kind.(Standalone_Cff_Data)) or_return
	if !cff_font_is_cid(&data.font) {
		return nil, false
	}
	Env :: struct {
		cff:       ^Cff_Font, // Borrowed: valid for the call.
		allocator: runtime.Allocator,
	}
	env := Env{&data.font, self.contents_allocator}
	glyphs = once_get_or_init(
		&data.cid_glyphs,
		proc(e: ^Env) -> []u16 {
			num_glyphs := cff_font_num_glyphs(e.cff)
			charset, has_charset := cff_font_charset(e.cff)
			if !has_charset {
				return make([]u16, 1, e.allocator)
			}
			cids := make([dynamic]Cid_Table_Cid, context.temp_allocator)
			it := charset_iter(&charset)
			for glyph, cid in charset_iter_next(&it) {
				gid := u32(glyph)
				if gid < num_glyphs {
					append(&cids, Cid_Table_Cid{u16(gid), int(u16(cid))}) // the low 16 bits
				}
			}
			return cid_table(cids[:], e.allocator)
		},
		&env,
	)^
	return glyphs, true
}

// Returns the kept subfonts of a standalone CFF font; `ok = false` for any
// other font.
@(private)
shared_font_standalone_cff_subfonts :: proc(self: ^Shared_Font) -> (subfonts: []Maybe(Subfont), ok: bool) {
	cff := (&self.kind.(Standalone_Cff_Data)) or_return
	return cff.subfonts, true
}

// Returns the variable composites, read once for the font.
@(private = "file")
shared_font_varc_outlines :: proc(self: ^Shared_Font) -> ^Outlines {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return owned_table_cell_find(&sfnt.varc, sfnt.tables, self.contents_allocator, outlines_read)
}

// Returns `COLR` with its variation tables, read once for the font.
@(private = "file")
shared_font_colr_tables :: proc(self: ^Shared_Font) -> ^Colr_Tables {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return owned_table_cell_find(&sfnt.colr, sfnt.tables, self.contents_allocator, colr_tables_read)
}

// Returns `CPAL`, read once for the font.
@(private = "file")
shared_font_cpal :: proc(self: ^Shared_Font) -> ^Cpal {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return owned_table_cell_find(&sfnt.cpal, sfnt.tables, self.contents_allocator, cpal_table_read)
}

// Returns `sbix`, read once for the font.
@(private = "file")
shared_font_sbix :: proc(self: ^Shared_Font) -> ^Sbix {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return owned_table_cell_find(&sfnt.sbix, sfnt.tables, self.contents_allocator, sbix_table_read)
}

// Returns `CBLC` and `CBDT`, read once for the font.
@(private = "file")
shared_font_cbdt :: proc(self: ^Shared_Font) -> ^Cbdt_Tables {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return owned_table_cell_find(&sfnt.cbdt, sfnt.tables, self.contents_allocator, cbdt_tables_read)
}

// Returns `EBLC` and `EBDT`, read once for the font.
@(private = "file")
shared_font_ebdt :: proc(self: ^Shared_Font) -> ^Ebdt_Tables {
	sfnt := shared_font_sfnt(self)
	if sfnt == nil {
		return nil
	}
	return owned_table_cell_find(&sfnt.ebdt, sfnt.tables, self.contents_allocator, ebdt_tables_read)
}

// Returns an object that provides access to individual font tables.
//
// For non-SFNT fonts, this will return an empty set of tables.
@(private = "file")
shared_font_tables :: proc(self: ^Shared_Font) -> ^Tables {
	if sfnt := shared_font_sfnt(self); sfnt != nil {
		return sfnt.tables
	}
	return &empty_font_tables
}

// The table in `cell`, which `read` parses out of `tables` the first time.
@(private = "file")
table_cell_get :: proc(cell: ^Once(Table_Cache($Y)), tables: ^Tables, $read: proc(tables: ^Tables) -> Y) -> ^Y {
	return table_cache_get(once_get_or_init(cell, proc(tables: ^Tables) -> Table_Cache(Y) {
				return {yokeable = read(tables), cart = support.arc_clone(tables)}
			}, tables))
}

// `table_cell_get` for a table that a font can lack: nil without it.
@(private = "file")
table_cell_find :: proc(
	cell: ^Once(Table_Cache(Maybe($T))),
	tables: ^Tables,
	$read: proc(tables: ^Tables) -> (table: T, ok: bool),
) -> ^T {
	return maybe_pointer(table_cell_get(cell, tables, proc(tables: ^Tables) -> Maybe(T) {
			if table, ok := read(tables); ok {
				return table
			}
			return nil
		}))
}

// `table_cell_get` for a boxed cell. The box comes from `allocator`, which
// `read` gets too. `destroy_yokeable` frees the table; it is nil when `Y` owns
// nothing.
@(private = "file")
owned_table_cell_get :: proc(
	cell: ^Once(^Table_Cache($Y)),
	tables: ^Tables,
	allocator: runtime.Allocator,
	$read: proc(tables: ^Tables, allocator: runtime.Allocator) -> Y,
	destroy_yokeable: proc(value: ^Y),
) -> ^Y {
	Env :: struct {
		tables:           ^Tables, // Borrowed: valid for the call.
		allocator:        runtime.Allocator,
		destroy_yokeable: proc(value: ^Y),
	}
	env := Env{tables, allocator, destroy_yokeable}
	return table_cache_get(once_get_or_init(cell, proc(env: ^Env) -> ^Table_Cache(Y) {
				return new_clone(
					Table_Cache(Y) {
						yokeable = read(env.tables, env.allocator),
						cart = support.arc_clone(env.tables),
						destroy_yokeable = env.destroy_yokeable,
					},
					env.allocator,
				)
			}, &env)^)
}

// `owned_table_cell_get` for a table that a font can lack and that owns
// nothing: nil without it.
@(private = "file")
owned_table_cell_find :: proc(
	cell: ^Once(^Table_Cache(Maybe($T))),
	tables: ^Tables,
	allocator: runtime.Allocator,
	$read: proc(tables: ^Tables) -> (table: T, ok: bool),
) -> ^T {
	return maybe_pointer(
		owned_table_cell_get(cell, tables, allocator, proc(tables: ^Tables, _: runtime.Allocator) -> Maybe(T) {
				if table, ok := read(tables); ok {
					return table
				}
				return nil
			}, nil),
	)
}

// Leaves the cell empty.
@(private = "file")
table_cell_destroy :: proc(cell: ^Once(Table_Cache($Y))) {
	once_destroy(cell, proc(cache: ^Table_Cache(Y)) {table_cache_destroy(cache)})
}

// Frees the box, which comes from `allocator`, and leaves the cell empty.
@(private = "file")
owned_table_cell_destroy :: proc(cell: ^Once(^Table_Cache($Y)), allocator: runtime.Allocator) {
	if cell.value != nil {
		table_cache_destroy(cell.value)
		free(cell.value, allocator)
	}
	once_destroy(cell, nil)
}

// The value in `option`, or nil.
@(private = "file")
maybe_pointer :: proc(option: ^Maybe($T)) -> ^T {
	if value, ok := &option.?; ok {
		return value
	}
	return nil
}

// Builds the table from each CID to its glyph, keeping the first glyph for
// a CID.
//
// `cids` holds each glyph and its CID, glyph zero first with CID zero.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
cid_table :: proc(cids: []Cid_Table_Cid, allocator: runtime.Allocator) -> []u16 {
	max_cid := 0
	for entry in cids {
		max_cid = max(max_cid, entry.cid)
	}
	glyphs := make([]u16, max_cid + 1, allocator)
	// Zero marks an empty slot. Glyph zero has CID zero, so that slot is
	// already right and no later glyph takes it.
	for entry in cids {
		glyph, cid := entry.glyph, entry.cid
		if cid != 0 && glyphs[cid] == 0 {
			glyphs[cid] = glyph
		}
	}
	return glyphs
}

// A glyph and its CID.
@(private)
Cid_Table_Cid :: struct {
	glyph: u16,
	cid:   int,
}

// Run by the last release.
@(private = "file")
shared_font_destroy :: proc(self: ^Shared_Font) {
	source_destroy(&self.source)
	kind_repr_destroy(&self.kind, self.contents_allocator)
	once_destroy(&self.shaping_data, support.erased_destroy)
	location_caches_destroy(&self.default_location, self.contents_allocator)
}

// The underlying type of a font.
//
// Every variant is stored inline. The SFNT caches are the largest variant,
// so the other variants add no size. Inlining also avoids a pointer
// indirection in the metric lookups for every advance.
@(private)
Kind_Repr :: union #no_nil {
	Sfnt_Caches,
	Type1_Data,
	Standalone_Cff_Data,
}

@(private = "file")
kind_repr_destroy :: proc(self: ^Kind_Repr, allocator: runtime.Allocator) {
	switch &kind in self {
	case Sfnt_Caches:
		sfnt_caches_destroy(&kind, allocator)
	case Type1_Data:
		type1_font_destroy(&kind.font)
		delete(kind.axes, allocator)
		kind = {}
	case Standalone_Cff_Data:
		standalone_cff_data_destroy(&kind, allocator)
	}
}

// A Type 1 font and the axes of its design space, if it has one.
@(private)
Type1_Data :: struct {
	font: Type1_Font, // Owned.
	axes: []Variation_Axis_Record, // Owned.
}

// Caches for an SFNT font, with each table parsed once per font.
//
// A boxed cell holds memory the font owns, from its `contents_allocator`.
@(private)
Sfnt_Caches :: struct {
	tables:           ^Tables, // Strong.
	index:            u32,
	// Whether the font needs its instructions for correct contours: zero
	// until asked, then one more than the answer.
	hint_reliant:     u8, // atomic
	// Which of the bitmap, color and composite sources the font has: two
	// bits per source, zero until asked, then absent or present. They are
	// probed one at a time, as something asks for each.
	glyph_sources:    u32, // atomic
	// The default location's own SFNT caches. A varied instance keeps its
	// own.
	default_location: Sfnt_Location,
	// The horizontal glyph metrics, parsed once for the font. Held beside
	// the tables they borrow, which is what lets them live here at all.
	h_metrics:        Once(Table_Cache(Glyph_Metric_Records)),
	// The vertical glyph metrics, read only when something measures
	// vertically.
	v_metrics:        Once(Table_Cache(Glyph_Metric_Records)),
	// The outlines, and the tables that vary metrics: `HVAR` and `VVAR` hold
	// metric deltas, and `gvar` holds outline deltas, with metric deltas in
	// its phantom points. None depends on a location to parse, so every
	// instance shares them. Each is read when something first needs it.
	glyf_loca:        Once(Table_Cache(Maybe(Glyf_Loca))),
	hvar:             Once(Table_Cache(Maybe(Hvar))),
	vvar:             Once(Table_Cache(Maybe(Vvar))),
	gvar:             Once(Table_Cache(Maybe(Selected_Gvar))),
	// The charstrings of a `CFF2` or `CFF` font, which neither metrics nor
	// outlines read unless the font states them this way. Each table has a
	// cell of its own, so an order can prefer either of a font with both.
	cff2:             Once(Table_Cache(Maybe(Cff_Font))),
	cff:              Once(Table_Cache(Maybe(Cff_Font))),
	// Tables that draw glyphs in other ways, read only when something asks
	// for that way. Boxed, so a font without them pays a pointer each.
	varc:             Once(^Table_Cache(Maybe(Outlines))), // Owned.
	colr:             Once(^Table_Cache(Maybe(Colr_Tables))), // Owned.
	cpal:             Once(^Table_Cache(Maybe(Cpal))), // Owned.
	sbix:             Once(^Table_Cache(Maybe(Sbix))), // Owned.
	cbdt:             Once(^Table_Cache(Maybe(Cbdt_Tables))), // Owned.
	ebdt:             Once(^Table_Cache(Maybe(Ebdt_Tables))), // Owned.
	// Where a glyph's vertical origin sits, read only by vertical text.
	vorg:             Once(Table_Cache(Maybe(Vorg))),
	// Selected Unicode cmap subtables and their encoding metadata.
	charmap:          Once(Table_Cache(Sfnt_Unicode_Charmap)),
	// Only clients selecting a charmap pay for the dense record array.
	encodings:        Once(^Table_Cache(Encoding_Tables)), // Owned.
}

// `allocator` is the boxed cells'.
@(private = "file")
sfnt_caches_destroy :: proc(self: ^Sfnt_Caches, allocator: runtime.Allocator) {
	support.arc_release(self.tables)
	sfnt_location_destroy(&self.default_location, allocator)
	table_cell_destroy(&self.h_metrics)
	table_cell_destroy(&self.v_metrics)
	table_cell_destroy(&self.glyf_loca)
	table_cell_destroy(&self.hvar)
	table_cell_destroy(&self.vvar)
	table_cell_destroy(&self.gvar)
	table_cell_destroy(&self.cff2)
	table_cell_destroy(&self.cff)
	owned_table_cell_destroy(&self.varc, allocator)
	owned_table_cell_destroy(&self.colr, allocator)
	owned_table_cell_destroy(&self.cpal, allocator)
	owned_table_cell_destroy(&self.sbix, allocator)
	owned_table_cell_destroy(&self.cbdt, allocator)
	owned_table_cell_destroy(&self.ebdt, allocator)
	table_cell_destroy(&self.vorg)
	table_cell_destroy(&self.charmap)
	owned_table_cell_destroy(&self.encodings, allocator)
	self^ = {}
}

@(private)
Standalone_Cff_Data :: struct {
	// The font and the blob it borrows.
	font:            Cff_Font, // Borrowed: valid while `font_cart` is held.
	font_cart:       Blob, // Owned.
	// The first `CACHED_SUBFONTS` subfonts, parsed when the font is
	// read; nil where a private dict could not be.
	subfonts:        []Maybe(Subfont), // Owned.
	index:           u32,
	unicode_charmap: Once(Unicode_Charmap), // Owned.
	// The glyph for each CID of a CID-keyed font, zero where none has it.
	cid_glyphs:      Once([]u16), // Owned.
}

// Reads font `index` of the CFF font set in `blob`, which it borrows and
// clones. `ok = false` if the font can't be read.
@(private = "file")
standalone_cff_data_make :: proc(
	blob: Blob,
	index: u32,
	allocator: runtime.Allocator,
) -> (
	data: Standalone_Cff_Data,
	ok: bool,
) {
	font, err := cff_font_make_cff(blob_bytes(blob), index, nil)
	if err != .None {
		return {}, false
	}
	// A subfont that cannot be read fails only its own
	// glyphs, not the font.
	count := min(cff_font_num_subfonts(&font), CACHED_SUBFONTS)
	subfonts := make([]Maybe(Subfont), count, allocator)
	for &kept, i in subfonts {
		if subfont, subfont_err := cff_font_subfont(&font, u16(i), {}); subfont_err == .None {
			kept = subfont
		}
	}
	return {font = font, font_cart = blob_clone(blob), subfonts = subfonts, index = index}, true
}

@(private = "file")
standalone_cff_data_destroy :: proc(self: ^Standalone_Cff_Data, allocator: runtime.Allocator) {
	blob_destroy(&self.font_cart)
	delete(self.subfonts, allocator)
	once_destroy(&self.unicode_charmap, unicode_charmap_destroy)
	delete(self.cid_glyphs.value, allocator) // nil while the cell is empty
	once_destroy(&self.cid_glyphs, nil)
	self^ = {}
}

// Caches for one location of a font of any kind. The zero value has empty
// cells.
@(private)
Location_Caches :: struct {
	// Data that Skrifa derives from the font at this location.
	scaling_data:  Once(support.Erased), // Owned.
	// Metrics that describe the font as a whole, read once rather than per
	// query. Kept apart from the shaping and scaling slots, which each hold
	// one thing for one owner.
	metrics:       Once(Metrics),
	style_metrics: Once(^Style_Metrics), // Owned.
}

// `allocator` is that of the box in `style_metrics`.
@(private = "file")
location_caches_destroy :: proc(self: ^Location_Caches, allocator: runtime.Allocator) {
	once_destroy(&self.scaling_data, support.erased_destroy)
	once_destroy(&self.metrics, nil)
	free(self.style_metrics.value, allocator) // nil while the cell is empty
	once_destroy(&self.style_metrics, nil)
}

// Caches for one location of an SFNT font.
@(private)
Sfnt_Location :: struct {
	// Feature variation selection. Zero coordinates can still satisfy
	// conditions, so the default location keeps one too.
	feature_vars:  Feature_Vars_Storage,
	// CFF private dicts blend at a location, so each location parses its
	// own, as glyphs ask.
	cff2_subfonts: Subfont_Cache,
	cff_subfonts:  Subfont_Cache,
}

@(private)
SFNT_LOCATION_DEFAULT :: Sfnt_Location {
	feature_vars = {gsub = FEATURE_VARS_STORAGE_UNCHECKED, gpos = FEATURE_VARS_STORAGE_UNCHECKED},
}

// `allocator` is the subfont caches'.
@(private = "file")
sfnt_location_destroy :: proc(self: ^Sfnt_Location, allocator: runtime.Allocator) {
	for cache in ([2]^Subfont_Cache{&self.cff2_subfonts, &self.cff_subfonts}) {
		delete(cache.value, allocator) // nil while the cell is empty
		once_destroy(cache, nil)
	}
}

// What a location away from the default carries.
@(private)
Varied_Instance :: struct {
	using arc:          support.Arc,
	font:               ^Shared_Font, // Strong.
	// Never empty: a font at an all-default location is a `^Shared_Font`.
	coords:             Coord_Storage, // Owned.
	location:           Location_Caches,
	kind:               Varied_Kind,
	// The allocator of everything the instance owns, its lazily filled caches
	// included.
	contents_allocator: runtime.Allocator,
}

// Run by the last release.
@(private = "file")
varied_instance_destroy :: proc(self: ^Varied_Instance) {
	support.arc_release(self.font)
	delete(self.coords)
	location_caches_destroy(&self.location, self.contents_allocator)
	varied_kind_destroy(&self.kind, self.contents_allocator)
}

// Caches for a varied instance, by font kind.
//
// SFNT fonts and Type 1 multiple master fonts have variation axes.
@(private)
Varied_Kind :: union #no_nil {
	Varied_Sfnt,
	Varied_Type1,
}

@(private = "file")
varied_kind_destroy :: proc(self: ^Varied_Kind, allocator: runtime.Allocator) {
	switch &kind in self {
	case Varied_Sfnt:
		sfnt_location_destroy(&kind.location, allocator)
		for cell in ([4]^Once([]font_types.Fixed){&kind.gvar_scalars, &kind.hvar_scalars, &kind.vvar_scalars, &kind.colr_scalars}) {
			delete(cell.value, allocator) // nil while the cell is empty
			once_destroy(cell, nil)
		}
	case Varied_Type1:
		delete(kind.weights)
		kind.weights = {}
	}
}

// A Type 1 multiple master font at a location.
@(private)
Varied_Type1 :: struct {
	// The weight of each master.
	weights: [dynamic]font_types.Fixed, // Owned.
}

// Caches for a varied SFNT instance.
@(private)
Varied_Sfnt :: struct {
	location:     Sfnt_Location,
	// The region scalars at the location, for the variation tables that
	// state deltas by region. The default location needs none.
	gvar_scalars: Once([]font_types.Fixed), // Owned.
	hvar_scalars: Once([]font_types.Fixed), // Owned.
	vvar_scalars: Once([]font_types.Fixed), // Owned.
	colr_scalars: Once([]font_types.Fixed), // Owned.
}

@(private)
MAX_PRECOMPUTED_SCALARS :: 128

// The kept answer for a glyph source the font does not have.
@(private = "file")
SOURCE_ABSENT :: u32(1)
// The kept answer for a glyph source the font has.
@(private = "file")
SOURCE_PRESENT :: u32(2)

// Returns up to `MAX_PRECOMPUTED_SCALARS` scalars from `count`, filled by
// `compute`, which returns how many it wrote.
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
scalars_with :: proc(
	count: int,
	compute: proc(out: []font_types.Fixed, data: $D) -> int,
	data: D,
	allocator: runtime.Allocator,
) -> []font_types.Fixed {
	scalars := make([dynamic]font_types.Fixed, min(count, MAX_PRECOMPUTED_SCALARS), allocator)
	written := compute(scalars[:], data)
	resize(&scalars, min(written, len(scalars)))
	shrink(&scalars)
	return scalars[:]
}

// Returns the region scalars of `store` at `coords`, or none without a
// store (nil).
//
// Returns memory from `allocator`; free with `delete`.
@(private = "file")
store_scalars :: proc(
	store: ^Item_Variation_Store,
	coords: []Normalized_Coord,
	allocator: runtime.Allocator,
) -> []font_types.Fixed {
	if store == nil {
		return nil
	}
	count := 0
	if regions, err := item_variation_store_variation_region_list(store); err == nil {
		variation_regions := variation_region_list_variation_regions(&regions)
		count = variation_regions.len
	}
	Env :: struct {
		store:  ^Item_Variation_Store, // Borrowed: valid for the call.
		coords: []Normalized_Coord, // Borrowed: valid for the call.
	}
	env := Env{store, coords}
	return scalars_with(count, proc(out: []font_types.Fixed, e: ^Env) -> int {
			return item_variation_store_compute_scalars(e.store, e.coords, out)
		}, &env, allocator)
}

// Lazy atomic storage for feature variation selections.
//
// We don't want to load the GSUB and GPOS tables unless explicitly requested.
@(private)
Feature_Vars_Storage :: struct {
	gsub:                  u32, // atomic
	gpos:                  u32, // atomic
	// Written before the indices, so it is current once they are.
	has_lookup_variations: bool, // atomic
}

// Both sentinels sit where no record index reaches: a feature variation
// record is eight bytes, so indexing this high would take a font of tens
// of gigabytes.

// Nothing has read the tables yet.
@(private)
FEATURE_VARS_STORAGE_UNCHECKED :: max(u32)
// The tables were read and selected nothing.
@(private)
FEATURE_VARS_STORAGE_ABSENT :: max(u32) - 1

@(private = "file")
feature_vars_storage_load :: proc(
	self: ^Feature_Vars_Storage,
	font: ^Shared_Font,
	coords: []Normalized_Coord,
) -> Selected_Feature_Variations {
	gsub := sync.atomic_load_explicit(&self.gsub, .Acquire)
	gpos := sync.atomic_load_explicit(&self.gpos, .Acquire)
	if gsub != FEATURE_VARS_STORAGE_UNCHECKED && gpos != FEATURE_VARS_STORAGE_UNCHECKED {
		return {
			gsub = feature_vars_storage_decode(gsub),
			gpos = feature_vars_storage_decode(gpos),
			has_lookup_variations = sync.atomic_load_explicit(&self.has_lookup_variations, .Relaxed),
		}
	}
	// Two threads that race here select the same indices, so the second
	// store writes what the first did.
	selected := selected_feature_variations_make(shared_font_tables(font), coords)
	sync.atomic_store_explicit(&self.has_lookup_variations, selected.has_lookup_variations, .Relaxed)
	sync.atomic_store_explicit(&self.gsub, feature_vars_storage_encode(selected.gsub), .Release)
	sync.atomic_store_explicit(&self.gpos, feature_vars_storage_encode(selected.gpos), .Release)
	return selected
}

// Returns the index a stored word holds, if it holds one.
@(private = "file")
feature_vars_storage_decode :: proc(value: u32) -> Maybe(u32) {
	if value < FEATURE_VARS_STORAGE_ABSENT {
		return value
	}
	return nil
}

// Returns the word that stores a selection.
@(private = "file")
feature_vars_storage_encode :: proc(index: Maybe(u32)) -> u32 {
	return index.? or_else FEATURE_VARS_STORAGE_ABSENT
}

// A cache of CFF subfonts at one location, each parsed when a glyph first
// needs it.
//
// A nil cell means the subfont could not be read.
@(private)
Subfont_Cache :: Once([]Once(Maybe(Subfont))) // Owned.

// The number of CFF subfonts a font keeps once parsed. A subfont past them
// is parsed again whenever a glyph needs it.
@(private = "file")
CACHED_SUBFONTS :: 8

@(private)
Coord_Storage :: [dynamic]Normalized_Coord

// Empties `coords` if every coordinate is zero. This lets the default
// instance skip variation processing behind a plain `is_empty` check.
@(private = "file")
clear_if_all_zeroes :: proc(coords: ^Coord_Storage) {
	for coord in coords {
		if coord != font_types.F2_DOT14_ZERO {
			return
		}
	}
	clear(coords)
}
