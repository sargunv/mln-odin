package mln_third_party_read_fonts

// The tables of a font: a slot for each one, and the state and data that a
// `Tables` has for it.
//
// `BASE`, `IFT `, `IFTX`, `JSTF`, `MATH`, `meta` and `SVG ` have no
// slot, so `Tables` never looks them up.

import "mln:support"
import font_types "mln:third_party/font_types"

// The slots of `Per_Table_Data`.
@(private)
Table_Slot :: enum u8 {
	// Anchor point table.
	Ankr,
	// Axis variation table.
	Avar,
	// Compact font format table.
	Cff,
	// Compact font format 2.0 table.
	Cff2,
	// Color bitmap data table.
	Cbdt,
	// Color bitmap location table.
	Cblc,
	// Color table.
	Colr,
	// Color palette table.
	Cpal,
	// Character to glyph mapping table.
	Cmap,
	// CVT variations table.
	Cvar,
	// Control value table.
	Cvt,
	// Delta character mapping table.
	Dmap,
	// Digital signature table.
	Dsig,
	// Embedded bitmap data table.
	Ebdt,
	// Embedded bitmap location data table.
	Eblc,
	// Font feature table.
	Feat,
	// Font program table.
	Fpgm,
	// Font variations table.
	Fvar,
	// Grid-fitting and scan-conversion procedure table.
	Gasp,
	// Glyph definition table.
	Gdef,
	// TrueType glyph data table.
	Glyf,
	// Extended glyph data table.
	Glyf_Extended,
	// Glyph positioning table.
	Gpos,
	// Glyph substitution table.
	Gsub,
	// Glyph variation table.
	Gvar,
	// Extended glyph variation table.
	Gvar_Extended,
	// Horizontal device metrics.
	Hdmx,
	// Font header table.
	Head,
	// Horizontal header table.
	Hhea,
	// Extended horizontal header table.
	Hhea_Extended,
	// Horizontal metrics table.
	Hmtx,
	// Extended horizontal metrics table.
	Hmtx_Extended,
	// Horizontal metrics variation table.
	Hvar,
	// Kerning table.
	Kern,
	// Extended kerning table.
	Kerx,
	// Index to location table.
	Loca,
	// Extended index to location table.
	Loca_Extended,
	// Language tag table.
	Ltag,
	// Maximum profile table.
	Maxp,
	// Extended maximum profile table.
	Maxp_Extended,
	// Metamorphosis table (deprecated).
	Mort,
	// Extended metamorphosis table.
	Morx,
	// Metrics variation table.
	Mvar,
	// Naming table.
	Name,
	// OS/2 and Windows-specific metrics table.
	Os2,
	// PostScript information table.
	Post,
	// Control value program table.
	Prep,
	// Standard bitmap graphics table.
	Sbix,
	// Style attributes table.
	Stat,
	// Tracking table.
	Trak,
	// Variable composite/component table.
	Varc,
	// Vertical header table.
	Vhea,
	// Extended vertical header table.
	Vhea_Extended,
	// Vertical metrics table.
	Vmtx,
	// Extended vertical metrics table.
	Vmtx_Extended,
	// Vertical origin table.
	Vorg,
	// Vertical metrics variation table.
	Vvar,
}

// The tag of each slot's table.
@(private, rodata)
table_slot_tags := [Table_Slot]font_types.Tag {
	.Ankr          = {'a', 'n', 'k', 'r'},
	.Avar          = {'a', 'v', 'a', 'r'},
	.Cff           = {'C', 'F', 'F', ' '},
	.Cff2          = {'C', 'F', 'F', '2'},
	.Cbdt          = {'C', 'B', 'D', 'T'},
	.Cblc          = {'C', 'B', 'L', 'C'},
	.Colr          = {'C', 'O', 'L', 'R'},
	.Cpal          = {'C', 'P', 'A', 'L'},
	.Cmap          = {'c', 'm', 'a', 'p'},
	.Cvar          = {'c', 'v', 'a', 'r'},
	.Cvt           = {'c', 'v', 't', ' '},
	.Dmap          = {'D', 'M', 'A', 'P'},
	.Dsig          = {'D', 'S', 'I', 'G'},
	.Ebdt          = {'E', 'B', 'D', 'T'},
	.Eblc          = {'E', 'B', 'L', 'C'},
	.Feat          = {'f', 'e', 'a', 't'},
	.Fpgm          = {'f', 'p', 'g', 'm'},
	.Fvar          = {'f', 'v', 'a', 'r'},
	.Gasp          = {'g', 'a', 's', 'p'},
	.Gdef          = {'G', 'D', 'E', 'F'},
	.Glyf          = {'g', 'l', 'y', 'f'},
	.Glyf_Extended = {'G', 'L', 'Y', 'F'},
	.Gpos          = {'G', 'P', 'O', 'S'},
	.Gsub          = {'G', 'S', 'U', 'B'},
	.Gvar          = {'g', 'v', 'a', 'r'},
	.Gvar_Extended = {'G', 'V', 'A', 'R'},
	.Hdmx          = {'h', 'd', 'm', 'x'},
	.Head          = {'h', 'e', 'a', 'd'},
	.Hhea          = {'h', 'h', 'e', 'a'},
	.Hhea_Extended = {'H', 'H', 'E', 'A'},
	.Hmtx          = {'h', 'm', 't', 'x'},
	.Hmtx_Extended = {'H', 'M', 'T', 'X'},
	.Hvar          = {'H', 'V', 'A', 'R'},
	.Kern          = {'k', 'e', 'r', 'n'},
	.Kerx          = {'k', 'e', 'r', 'x'},
	.Loca          = {'l', 'o', 'c', 'a'},
	.Loca_Extended = {'L', 'O', 'C', 'A'},
	.Ltag          = {'l', 't', 'a', 'g'},
	.Maxp          = {'m', 'a', 'x', 'p'},
	.Maxp_Extended = {'M', 'A', 'X', 'P'},
	.Mort          = {'m', 'o', 'r', 't'},
	.Morx          = {'m', 'o', 'r', 'x'},
	.Mvar          = {'M', 'V', 'A', 'R'},
	.Name          = {'n', 'a', 'm', 'e'},
	.Os2           = {'O', 'S', '/', '2'},
	.Post          = {'p', 'o', 's', 't'},
	.Prep          = {'p', 'r', 'e', 'p'},
	.Sbix          = {'s', 'b', 'i', 'x'},
	.Stat          = {'S', 'T', 'A', 'T'},
	.Trak          = {'t', 'r', 'a', 'k'},
	.Varc          = {'V', 'A', 'R', 'C'},
	.Vhea          = {'v', 'h', 'e', 'a'},
	.Vhea_Extended = {'V', 'H', 'E', 'A'},
	.Vmtx          = {'v', 'm', 't', 'x'},
	.Vmtx_Extended = {'V', 'M', 'T', 'X'},
	.Vorg          = {'V', 'O', 'R', 'G'},
	.Vvar          = {'V', 'V', 'A', 'R'},
}

// Holds some data for each possible table in a font.
//
// `arc` counts the references of a `Table_Function`; it is zero in the one of
// `Blob_Tables`.
//
// Destroy one that owns memory with `per_table_data_destroy`.
@(private)
Per_Table_Data :: struct($T: typeid) {
	using arc: support.Arc,
	entries:   [Table_Slot]T,
}

// Destroys each entry with `destroy_entry` (nil when `T` owns nothing). Leaves
// the zero value but for `arc`.
@(private)
per_table_data_destroy :: proc(self: ^Per_Table_Data($T), destroy_entry: proc(entry: ^T)) {
	if destroy_entry != nil {
		for slot in Table_Slot {
			destroy_entry(&self.entries[slot])
		}
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// The state of `slot`'s table. `P` is `Blob_Tables` or `Table_Function`, the
// members of the groups `table_data_provider_tables` and
// `table_data_provider_table_state`.
@(private)
table_data_provider_state :: proc(self: ^$P, slot: Table_Slot) -> Maybe(Table_State) {
	return table_data_provider_table_state(
		self,
		table_slot_tags[slot],
		&table_data_provider_tables(self).entries[slot],
	)
}

// Anchor point table data.
//
// See the [ankr](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6ankr.html) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_ankr_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Ankr)
}

// Axis variation table data.
//
// See the [avar](https://learn.microsoft.com/en-us/typography/opentype/spec/avar) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_avar_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Avar)
}

// Compact font format table data.
//
// See the [CFF](https://learn.microsoft.com/en-us/typography/opentype/spec/cff) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cff_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cff)
}

// Compact font format 2.0 table data.
//
// See the [CFF2](https://learn.microsoft.com/en-us/typography/opentype/spec/cff2) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cff2_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cff2)
}

// Color bitmap data table data.
//
// See the [CBDT](https://learn.microsoft.com/en-us/typography/opentype/spec/cbdt) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cbdt_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cbdt)
}

// Color bitmap location table data.
//
// See the [CBLC](https://learn.microsoft.com/en-us/typography/opentype/spec/cblc) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cblc_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cblc)
}

// Color table data.
//
// See the [COLR](https://learn.microsoft.com/en-us/typography/opentype/spec/colr) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_colr_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Colr)
}

// Color palette table data.
//
// See the [CPAL](https://learn.microsoft.com/en-us/typography/opentype/spec/cpal) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cpal_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cpal)
}

// Character to glyph mapping table data.
//
// See the [cmap](https://learn.microsoft.com/en-us/typography/opentype/spec/cmap) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cmap_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cmap)
}

// CVT variations table data.
//
// See the [cvar](https://learn.microsoft.com/en-us/typography/opentype/spec/cvar) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cvar_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cvar)
}

// Control value table data.
//
// See the [cvt](https://learn.microsoft.com/en-us/typography/opentype/spec/cvt) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_cvt_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Cvt)
}

// Delta character mapping table data.
//
// See the [DMAP](https://www.iso.org/obp/ui/#iso:std:iso-iec:14496:-22:ed-5:v1:en) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_dmap_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Dmap)
}

// Digital signature table data.
//
// See the [DSIG](https://learn.microsoft.com/en-us/typography/opentype/spec/dsig) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_dsig_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Dsig)
}

// Embedded bitmap data table data.
//
// See the [EBDT](https://learn.microsoft.com/en-us/typography/opentype/spec/ebdt) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_ebdt_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Ebdt)
}

// Embedded bitmap location data table data.
//
// See the [EBLC](https://learn.microsoft.com/en-us/typography/opentype/spec/eblc) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_eblc_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Eblc)
}

// Font feature table data.
//
// See the [feat](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6feat.html) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_feat_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Feat)
}

// Font program table data.
//
// See the [fpgm](https://learn.microsoft.com/en-us/typography/opentype/spec/fpgm) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_fpgm_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Fpgm)
}

// Font variations table data.
//
// See the [fvar](https://learn.microsoft.com/en-us/typography/opentype/spec/fvar) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_fvar_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Fvar)
}

// Grid-fitting and scan-conversion procedure table data.
//
// See the [gasp](https://learn.microsoft.com/en-us/typography/opentype/spec/gasp) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_gasp_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Gasp)
}

// Glyph definition table data.
//
// See the [GDEF](https://learn.microsoft.com/en-us/typography/opentype/spec/gdef) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_gdef_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Gdef)
}

// TrueType glyph data table data.
//
// See the [glyf](https://learn.microsoft.com/en-us/typography/opentype/spec/glyf) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_glyf_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Glyf)
}

// Extended glyph data table data.
//
// See ISO/IEC 14496-22:2026, 5.2.8.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_glyf_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Glyf_Extended)
}

// Glyph positioning table data.
//
// See the [GPOS](https://learn.microsoft.com/en-us/typography/opentype/spec/gpos) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_gpos_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Gpos)
}

// Glyph substitution table data.
//
// See the [GSUB](https://learn.microsoft.com/en-us/typography/opentype/spec/gsub) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_gsub_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Gsub)
}

// Glyph variation table data.
//
// See the [gvar](https://learn.microsoft.com/en-us/typography/opentype/spec/gvar) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_gvar_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Gvar)
}

// Extended glyph variation table data.
//
// See ISO/IEC 14496-22:2026, 7.3.9.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_gvar_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Gvar_Extended)
}

// Horizontal device metrics data.
//
// See the [hdmx](https://learn.microsoft.com/en-us/typography/opentype/spec/hdmx) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_hdmx_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Hdmx)
}

// Font header table data.
//
// See the [head](https://learn.microsoft.com/en-us/typography/opentype/spec/head) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_head_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Head)
}

// Horizontal header table data.
//
// See the [hhea](https://learn.microsoft.com/en-us/typography/opentype/spec/hhea) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_hhea_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Hhea)
}

// Extended horizontal header table data.
//
// See ISO/IEC 14496-22:2026, 5.1.10.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_hhea_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Hhea_Extended)
}

// Horizontal metrics table data.
//
// See the [hmtx](https://learn.microsoft.com/en-us/typography/opentype/spec/hmtx) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_hmtx_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Hmtx)
}

// Extended horizontal metrics table data.
//
// See ISO/IEC 14496-22:2026, 5.1.11.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_hmtx_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Hmtx_Extended)
}

// Horizontal metrics variation table data.
//
// See the [HVAR](https://learn.microsoft.com/en-us/typography/opentype/spec/hvar) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_hvar_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Hvar)
}

// Kerning table data.
//
// See the [kern](https://learn.microsoft.com/en-us/typography/opentype/spec/kern) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_kern_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Kern)
}

// Extended kerning table data.
//
// See the [kerx](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6kerx.html) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_kerx_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Kerx)
}

// Index to location table data.
//
// See the [loca](https://learn.microsoft.com/en-us/typography/opentype/spec/loca) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_loca_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Loca)
}

// Extended index to location table data.
//
// See ISO/IEC 14496-22:2026, 5.2.9.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_loca_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Loca_Extended)
}

// Language tag table data.
//
// See the [ltag](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6ltag.html) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_ltag_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Ltag)
}

// Maximum profile table data.
//
// See the [maxp](https://learn.microsoft.com/en-us/typography/opentype/spec/maxp) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_maxp_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Maxp)
}

// Extended maximum profile table data.
//
// See ISO/IEC 14496-22:2026, 5.1.12.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_maxp_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Maxp_Extended)
}

// Metamorphosis table (deprecated) data.
//
// See the [mort](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6mort.html) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_mort_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Mort)
}

// Extended metamorphosis table data.
//
// See the [morx](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6morx.html) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_morx_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Morx)
}

// Metrics variation table data.
//
// See the [MVAR](https://learn.microsoft.com/en-us/typography/opentype/spec/mvar) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_mvar_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Mvar)
}

// Naming table data.
//
// See the [name](https://learn.microsoft.com/en-us/typography/opentype/spec/name) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_name_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Name)
}

// OS/2 and Windows-specific metrics table data.
//
// See the [OS/2](https://learn.microsoft.com/en-us/typography/opentype/spec/os2) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_os2_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Os2)
}

// PostScript information table data.
//
// See the [post](https://learn.microsoft.com/en-us/typography/opentype/spec/post) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_post_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Post)
}

// Control value program table data.
//
// See the [prep](https://learn.microsoft.com/en-us/typography/opentype/spec/prep) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_prep_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Prep)
}

// Standard bitmap graphics table data.
//
// See the [sbix](https://learn.microsoft.com/en-us/typography/opentype/spec/sbix) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_sbix_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Sbix)
}

// Style attributes table data.
//
// See the [STAT](https://learn.microsoft.com/en-us/typography/opentype/spec/stat) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_stat_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Stat)
}

// Tracking table data.
//
// See the [trak](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6trak.html) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_trak_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Trak)
}

// Variable composite/component table data.
//
// See the [VARC](https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_varc_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Varc)
}

// Vertical header table data.
//
// See the [vhea](https://learn.microsoft.com/en-us/typography/opentype/spec/vhea) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_vhea_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Vhea)
}

// Extended vertical header table data.
//
// See ISO/IEC 14496-22:2026, 5.6.13.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_vhea_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Vhea_Extended)
}

// Vertical metrics table data.
//
// See the [vmtx](https://learn.microsoft.com/en-us/typography/opentype/spec/vmtx) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_vmtx_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Vmtx)
}

// Extended vertical metrics table data.
//
// See ISO/IEC 14496-22:2026, 5.6.14.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_vmtx_extended_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Vmtx_Extended)
}

// Vertical origin table data.
//
// See the [VORG](https://learn.microsoft.com/en-us/typography/opentype/spec/vorg) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_vorg_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Vorg)
}

// Vertical metrics variation table data.
//
// See the [VVAR](https://learn.microsoft.com/en-us/typography/opentype/spec/vvar) specification.
//
// `ok` is false when the font has no such table; an empty table is `ok`.
tables_vvar_data :: proc(self: ^Tables) -> (data: []u8, ok: bool) {
	return tables_data(self, .Vvar)
}

@(private = "file")
tables_data :: proc(self: ^Tables, slot: Table_Slot) -> (data: []u8, ok: bool) {
	state := tables_state(self, slot).? or_return
	return state.data, true
}

// The table's validation flag and data, whichever source the tables have.
@(private)
tables_state :: proc(self: ^Tables, slot: Table_Slot) -> Maybe(Table_State) {
	switch &source in self.source {
	case Table_Source_None:
		return nil
	case Blob_Tables:
		return table_data_provider_state(&source, slot)
	case Table_Function:
		return table_data_provider_state(&source, slot)
	}
	return nil
}
