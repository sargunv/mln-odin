package mln_third_party_read_fonts

// Table validation, caching and access.
//
// `tables_<table>` reads a table and validates it the first time. The
// `table_provider_<table>` procs (table_provider.odin) call it when their
// provider is a `Tables`. `Tables` has no lookup of raw data:
// `tables_data_for_tag` finds nothing.

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:sync"
import "mln:support"
import font_types "mln:third_party/font_types"

// A single table in a font blob.
@(private)
Blob_Table_Entry :: struct {
	// Holds validation state.
	flag:  u8, // atomic
	start: u32,
	end:   u32,
}

// Blob and associated metadata for all tables.
@(private)
Blob_Tables :: struct {
	blob:      Blob,
	tables:    ^Per_Table_Data(Blob_Table_Entry), // Owned.
	allocator: runtime.Allocator, // `tables`' allocator
}

// impl(TableDataProvider)
@(private)
blob_tables_tables :: proc(self: ^Blob_Tables) -> ^Per_Table_Data(Blob_Table_Entry) {
	return self.tables
}

// impl(TableDataProvider)
@(private)
blob_tables_table_state :: proc(
	self: ^Blob_Tables,
	_: font_types.Tag,
	entry: ^Blob_Table_Entry,
) -> Maybe(Table_State) {
	bytes_ := blob_bytes(self.blob)
	start, end := int(entry.start), int(entry.end)
	if start > end || end > len(bytes_) {
		return nil
	}
	return Table_State{flag = &entry.flag, data = bytes_[start:end]}
}

// Entry for a single table provided by a callback.
@(private)
Table_Function_Entry :: Once(Maybe(Provided_Table))

// A table a callback provided: its validation flag and its data.
@(private)
Provided_Table :: struct {
	validation: u8, // atomic
	blob:       Blob,
}

// The callback of a `Table_Function` (behind `support.Arc_Closure`): the data
// of the table `tag`, which the caller then owns, or `ok = false` when the font
// has no such table. Crosses threads: it may run on any thread that reads a
// table.
Table_Fn :: proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool)

// Lazy, per table font data provided by a function. Clones share the callback
// and the tables it provided. Destroy with `table_function_destroy`. Crosses
// threads.
Table_Function :: struct {
	table_fn: ^support.Arc_Closure(Table_Fn), // Strong.
	tables:   ^Per_Table_Data(Table_Function_Entry), // Strong.
}

// Creates a new font table function with the given callback that should
// return a blob containing the table data for the requested tag.
//
// Takes ownership of `table_fn`. The table cache comes from `allocator`.
table_function_make :: proc(
	table_fn: ^support.Arc_Closure(Table_Fn),
	allocator := context.allocator,
) -> Table_Function {
	return {
		table_fn = table_fn,
		tables = support.arc_create(Per_Table_Data(Table_Function_Entry){}, table_function_tables_destroy, allocator),
	}
}

// Another reference to the same callback and tables. Destroy the result with
// `table_function_destroy`.
table_function_clone :: proc(self: Table_Function) -> Table_Function {
	return {table_fn = support.arc_clone(self.table_fn), tables = support.arc_clone(self.tables)}
}

table_function_destroy :: proc(self: ^Table_Function) {
	support.arc_release(self.table_fn)
	support.arc_release(self.tables)
	self^ = {}
}

@(private = "file")
table_function_tables_destroy :: proc(self: ^Per_Table_Data(Table_Function_Entry)) {
	per_table_data_destroy(self, proc(entry: ^Table_Function_Entry) {
		once_destroy(entry, proc(value: ^Maybe(Provided_Table)) {
			if item, ok := &value.?; ok {
				blob_destroy(&item.blob)
			}
		})
	})
}

// impl(TableDataProvider)
@(private)
table_function_tables :: proc(self: ^Table_Function) -> ^Per_Table_Data(Table_Function_Entry) {
	return self.tables
}

// impl(TableDataProvider)
@(private)
table_function_table_state :: proc(
	self: ^Table_Function,
	tag: font_types.Tag,
	entry: ^Table_Function_Entry,
) -> Maybe(Table_State) {
	Env :: struct {
		self: ^Table_Function, // Borrowed: valid until the call returns.
		tag:  font_types.Tag,
	}
	env := Env{self, tag}
	loaded := once_get_or_init(entry, proc(e: ^Env) -> Maybe(Provided_Table) {
			table_fn := &e.self.table_fn.closure
			blob, ok := table_fn.call(table_fn.env, e.tag)
			if !ok {
				return nil
			}
			return Provided_Table{0, blob}
		}, &env)
	if item, ok := &loaded.?; ok {
		return Table_State{flag = &item.validation, data = blob_bytes(item.blob)}
	}
	return nil
}

// Source for a set of font tables.
@(private)
Table_Source :: union #no_nil {
	Table_Source_None,
	Blob_Tables,
	Table_Function,
}

@(private)
Table_Source_None :: struct {}

// Reference to the validation flag and data for a table.
@(private)
Table_State :: struct {
	flag: ^u8, // atomic; Borrowed: valid while the tables are.
	data: []u8, // Borrowed: valid while the tables are.
}

@(private)
TABLE_STATE_UNCHECKED :: u8(0)
@(private)
TABLE_STATE_VALID :: u8(1)
@(private)
TABLE_STATE_INVALID :: u8(2)

// The table, read with `sanitize_fn` the first time and with `load_fn` once
// that has succeeded; a table that failed validation once is a
// `Read_Error_Validation_Error` from then on. Both procs get `args`.
@(private)
table_state_try_load :: proc(
	self: Table_State,
	$T: typeid,
	sanitize_fn: proc(data: []u8, args: $A) -> (T, Read_Error),
	load_fn: proc(data: []u8, args: A) -> (T, Read_Error),
	args: A,
) -> (
	value: T,
	err: Read_Error,
) {
	switch sync.atomic_load_explicit(self.flag, .Acquire) {
	case TABLE_STATE_UNCHECKED:
		table, sanitize_err := sanitize_fn(self.data, args)
		if sanitize_err != nil {
			sync.atomic_store_explicit(self.flag, TABLE_STATE_INVALID, .Release)
			return {}, Read_Error_Validation_Error{}
		}
		sync.atomic_store_explicit(self.flag, TABLE_STATE_VALID, .Release)
		return table, nil
	case TABLE_STATE_VALID:
		return load_fn(self.data, args)
	// Assume any other bit pattern is invalid
	case:
		return {}, Read_Error_Validation_Error{}
	}
}

// Individual font table access.
//
// `arc` counts the references when a font shares its tables with the caches
// that borrow from them (`support.arc_create(tables, tables_destroy,
// allocator)`), and is zero in tables held by value: destroy those with
// `tables_destroy`. Crosses threads: tables read on any thread validate each
// table once.
Tables :: struct {
	using arc: support.Arc,
	source:    Table_Source,
}

// Creates a new set of font tables for the given source.
//
// The index selects a font in a collection. Returns `ok = false` if a blob
// holds no SFNT font at that index.
//
// Takes ownership of `source`. The table index of a blob source comes from
// `allocator`.
tables_make :: proc(source: Source, index: u32, allocator := context.allocator) -> (tables: Tables, ok: bool) {
	source := source
	switch &s in source {
	case Blob:
		blob := s
		font_ref, font_err := font_ref_from_index(blob_bytes(blob), index)
		if font_err != nil {
			blob_destroy(&blob)
			return {}, false
		}
		per_table := new(Per_Table_Data(Blob_Table_Entry), allocator)
		directory := &font_ref.table_directory
		data := blob_bytes(blob)
		table_records := table_directory_table_records(directory)
		// Some fonts leave the directory unsorted, which rules out a binary search.
		sorted := table_directory_is_sorted(directory)
		for slot in Table_Slot {
			tag, entry := table_slot_tags[slot], &per_table.entries[slot]
			// Ensure missing entries report as a missing table rather
			// than returning an empty slice
			entry.start = max(u32)
			index: int
			found: bool
			if sorted {
				index, found = support.binary_search_by(
					table_records,
					tag,
					proc(rec: Table_Record, tag: font_types.Tag) -> slice.Ordering {
						return font_types.tag_cmp(table_record_tag(rec), tag)
					},
				)
			} else {
				for rec, i in table_records {
					if table_record_tag(rec) == tag {
						index, found = i, true
						break
					}
				}
			}
			if !found {
				continue
			}
			record := table_records[index]
			start := table_record_offset(record)
			end, overflow := intrinsics.overflow_add(start, table_record_length(record))
			if overflow {
				continue
			}
			if int(end) > len(data) {
				continue
			}
			entry^ = {
				start = start,
				end   = end,
			}
		}
		return {source = Blob_Tables{blob = blob, tables = per_table, allocator = allocator}}, true
	case Table_Function:
		return {source = s}, true
	}
	return {}, false
}

// Leaves the zero value but for `arc`.
tables_destroy :: proc(self: ^Tables) {
	switch &source in self.source {
	case Table_Source_None:
	case Blob_Tables:
		blob_destroy(&source.blob)
		free(source.tables, source.allocator)
	case Table_Function:
		table_function_destroy(&source)
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(private = "file")
tables_load_table :: proc(self: ^Tables, $T: typeid, state: Maybe(Table_State)) -> (value: T, err: Read_Error) {
	return tables_load_table_with_tag(self, T, state, top_level_table_tag(T))
}

@(private = "file")
tables_load_table_with_tag :: proc(
	self: ^Tables,
	$T: typeid,
	state: Maybe(Table_State),
	tag: font_types.Tag,
) -> (
	value: T,
	err: Read_Error,
) {
	state, ok := state.?
	if !ok {
		return {}, Read_Error_Table_Is_Missing(tag)
	}
	no_args: struct{}
	return tables_load_table_from(T, state, no_args)
}

@(private = "file")
tables_load_table_with_args :: proc(
	self: ^Tables,
	$T: typeid,
	state: Maybe(Table_State),
	args: $A,
) -> (
	value: T,
	err: Read_Error,
) {
	state, ok := state.?
	if !ok {
		return {}, Read_Error_Table_Is_Missing(top_level_table_tag(T))
	}
	return tables_load_table_from(T, state, args)
}

@(private = "file")
tables_load_table_from :: proc($T: typeid, state: Table_State, args: $A) -> (value: T, err: Read_Error) {
	read :: proc(data: []u8, args: A) -> (T, Read_Error) {
		return font_read_read_with_args(T, Font_Data{data}, args)
	}
	return table_state_try_load(state, T, read, read, args)
}

// The tables of a font that is not an SFNT font, which hold none. Not written
// after start.
@(private)
empty_font_tables: Tables

// impl(TableProvider)
tables_data_for_tag :: proc(self: ^Tables, _: font_types.Tag) -> (data: Font_Data, ok: bool) {
	return {}, false
}

tables_head :: proc(self: ^Tables) -> (value: Head, err: Read_Error) {
	return tables_load_table(self, Head, tables_state(self, .Head))
}

tables_name :: proc(self: ^Tables) -> (value: Name, err: Read_Error) {
	return tables_load_table(self, Name, tables_state(self, .Name))
}

tables_hhea :: proc(self: ^Tables) -> (value: Hhea, err: Read_Error) {
	return tables_load_table(self, Hhea, tables_state(self, .Hhea))
}

tables_vhea :: proc(self: ^Tables) -> (value: Vhea, err: Read_Error) {
	return tables_load_table(self, Vhea, tables_state(self, .Vhea))
}

tables_hhea_extended :: proc(self: ^Tables) -> (value: Hhea_Extended, err: Read_Error) {
	return tables_load_table(self, Hhea_Extended, tables_state(self, .Hhea_Extended))
}

tables_vhea_extended :: proc(self: ^Tables) -> (value: Vhea_Extended, err: Read_Error) {
	return tables_load_table(self, Vhea_Extended, tables_state(self, .Vhea_Extended))
}

tables_hmtx :: proc(self: ^Tables) -> (value: Hmtx, err: Read_Error) {
	//FIXME: should we make the user pass these in?
	hhea := tables_hhea(self) or_return
	number_of_h_metrics := hhea_number_of_h_metrics(&hhea)
	return tables_load_table_with_args(self, Hmtx, tables_state(self, .Hmtx), number_of_h_metrics)
}

tables_hmtx_extended :: proc(self: ^Tables) -> (value: Hmtx_Extended, err: Read_Error) {
	state, ok := tables_state(self, .Hmtx_Extended).?
	if !ok {
		return {}, Read_Error_Table_Is_Missing(HMTX_EXTENDED_TAG)
	}
	hhea := tables_hhea_extended(self) or_return
	count := hhea_extended_number_of_h_metrics(&hhea)
	return tables_load_table_with_args(self, Hmtx_Extended, state, count)
}

tables_hdmx :: proc(self: ^Tables) -> (value: Hdmx, err: Read_Error) {
	maxp := table_provider_selected_maxp(self) or_return
	num_glyphs := selected_maxp_num_glyphs(&maxp)
	return tables_load_table_with_args(self, Hdmx, tables_state(self, .Hdmx), num_glyphs)
}

tables_vmtx :: proc(self: ^Tables) -> (value: Vmtx, err: Read_Error) {
	//FIXME: should we make the user pass these in?
	vhea := tables_vhea(self) or_return
	number_of_v_metrics := vhea_number_of_long_ver_metrics(&vhea)
	return tables_load_table_with_args(self, Vmtx, tables_state(self, .Vmtx), number_of_v_metrics)
}

tables_vmtx_extended :: proc(self: ^Tables) -> (value: Vmtx_Extended, err: Read_Error) {
	state, ok := tables_state(self, .Vmtx_Extended).?
	if !ok {
		return {}, Read_Error_Table_Is_Missing(VMTX_EXTENDED_TAG)
	}
	vhea := tables_vhea_extended(self) or_return
	count := vhea_extended_number_of_long_ver_metrics(&vhea)
	return tables_load_table_with_args(self, Vmtx_Extended, state, count)
}

tables_vorg :: proc(self: ^Tables) -> (value: Vorg, err: Read_Error) {
	return tables_load_table(self, Vorg, tables_state(self, .Vorg))
}

tables_fvar :: proc(self: ^Tables) -> (value: Fvar, err: Read_Error) {
	return tables_load_table(self, Fvar, tables_state(self, .Fvar))
}

tables_avar :: proc(self: ^Tables) -> (value: Avar, err: Read_Error) {
	return tables_load_table(self, Avar, tables_state(self, .Avar))
}

tables_hvar :: proc(self: ^Tables) -> (value: Hvar, err: Read_Error) {
	return tables_load_table(self, Hvar, tables_state(self, .Hvar))
}

tables_vvar :: proc(self: ^Tables) -> (value: Vvar, err: Read_Error) {
	return tables_load_table(self, Vvar, tables_state(self, .Vvar))
}

tables_mvar :: proc(self: ^Tables) -> (value: Mvar, err: Read_Error) {
	return tables_load_table(self, Mvar, tables_state(self, .Mvar))
}

tables_maxp :: proc(self: ^Tables) -> (value: Maxp, err: Read_Error) {
	return tables_load_table(self, Maxp, tables_state(self, .Maxp))
}

tables_maxp_extended :: proc(self: ^Tables) -> (value: Maxp_Extended, err: Read_Error) {
	return tables_load_table(self, Maxp_Extended, tables_state(self, .Maxp_Extended))
}

tables_os2 :: proc(self: ^Tables) -> (value: Os2, err: Read_Error) {
	return tables_load_table(self, Os2, tables_state(self, .Os2))
}

tables_post :: proc(self: ^Tables) -> (value: Post, err: Read_Error) {
	return tables_load_table(self, Post, tables_state(self, .Post))
}

tables_gasp :: proc(self: ^Tables) -> (value: Gasp, err: Read_Error) {
	return tables_load_table(self, Gasp, tables_state(self, .Gasp))
}

// is_long can be optionally provided, if known, otherwise we look it up in head.
tables_loca :: proc(self: ^Tables, is_long: Maybe(bool)) -> (value: Loca, err: Read_Error) {
	long, known := is_long.?
	if !known {
		head := tables_head(self) or_return
		long = head_index_to_loc_format(&head) == 1
	}
	return tables_load_table_with_args(self, Loca, tables_state(self, .Loca), long)
}

tables_glyf :: proc(self: ^Tables) -> (value: Glyf, err: Read_Error) {
	return tables_load_table(self, Glyf, tables_state(self, .Glyf))
}

tables_glyf_extended :: proc(self: ^Tables) -> (value: Glyf, err: Read_Error) {
	return tables_load_table_with_tag(
		self,
		Glyf,
		tables_state(self, .Glyf_Extended),
		font_types.Tag{'G', 'L', 'Y', 'F'},
	)
}

tables_loca_extended :: proc(self: ^Tables, is_long: Maybe(bool)) -> (value: Loca, err: Read_Error) {
	state, ok := tables_state(self, .Loca_Extended).?
	if !ok {
		return {}, Read_Error_Table_Is_Missing(font_types.Tag{'L', 'O', 'C', 'A'})
	}
	long, known := is_long.?
	if !known {
		head := tables_head(self) or_return
		long = head_index_to_loc_format(&head) == 1
	}
	return tables_load_table_with_args(self, Loca, state, long)
}

tables_gvar :: proc(self: ^Tables) -> (value: Gvar, err: Read_Error) {
	return tables_load_table(self, Gvar, tables_state(self, .Gvar))
}

tables_gvar_extended :: proc(self: ^Tables) -> (value: Gvar_Extended, err: Read_Error) {
	return tables_load_table(self, Gvar_Extended, tables_state(self, .Gvar_Extended))
}

// Returns the array of entries for the control value table which is used
// for TrueType hinting.
tables_cvt :: proc(self: ^Tables) -> (value: []font_types.Big_Endian(i16), err: Read_Error) {
	cvt_data, ok := tables_cvt_data(self)
	if !ok {
		return nil, Read_Error_Table_Is_Missing(font_types.Tag{'c', 'v', 't', ' '})
	}
	return font_data_read_array(Font_Data{cvt_data}, font_types.Big_Endian(i16), {0, len(cvt_data)})
}

tables_fpgm :: proc(self: ^Tables) -> (value: []u8, err: Read_Error) {
	data, ok := tables_fpgm_data(self)
	if !ok {
		return nil, Read_Error_Table_Is_Missing(font_types.Tag{'f', 'p', 'g', 'm'})
	}
	return data, nil
}

tables_prep :: proc(self: ^Tables) -> (value: []u8, err: Read_Error) {
	data, ok := tables_prep_data(self)
	if !ok {
		return nil, Read_Error_Table_Is_Missing(font_types.Tag{'p', 'r', 'e', 'p'})
	}
	return data, nil
}

tables_cvar :: proc(self: ^Tables) -> (value: Cvar, err: Read_Error) {
	return tables_load_table(self, Cvar, tables_state(self, .Cvar))
}

tables_cff :: proc(self: ^Tables) -> (value: Cff, err: Read_Error) {
	return tables_load_table(self, Cff, tables_state(self, .Cff))
}

tables_cff2 :: proc(self: ^Tables) -> (value: Cff2, err: Read_Error) {
	return tables_load_table(self, Cff2, tables_state(self, .Cff2))
}

tables_cmap :: proc(self: ^Tables) -> (value: Cmap, err: Read_Error) {
	return tables_load_table(self, Cmap, tables_state(self, .Cmap))
}

tables_dmap :: proc(self: ^Tables) -> (value: Dmap, err: Read_Error) {
	return tables_load_table(self, Dmap, tables_state(self, .Dmap))
}

tables_gdef :: proc(self: ^Tables) -> (value: Gdef, err: Read_Error) {
	return tables_load_table(self, Gdef, tables_state(self, .Gdef))
}

tables_gpos :: proc(self: ^Tables) -> (value: Gpos, err: Read_Error) {
	return tables_load_table(self, Gpos, tables_state(self, .Gpos))
}

tables_gsub :: proc(self: ^Tables) -> (value: Gsub, err: Read_Error) {
	return tables_load_table(self, Gsub, tables_state(self, .Gsub))
}

tables_feat :: proc(self: ^Tables) -> (value: Feat, err: Read_Error) {
	return tables_load_table(self, Feat, tables_state(self, .Feat))
}

tables_ltag :: proc(self: ^Tables) -> (value: Ltag, err: Read_Error) {
	return tables_load_table(self, Ltag, tables_state(self, .Ltag))
}

tables_ankr :: proc(self: ^Tables) -> (value: Ankr, err: Read_Error) {
	return tables_load_table(self, Ankr, tables_state(self, .Ankr))
}

tables_trak :: proc(self: ^Tables) -> (value: Trak, err: Read_Error) {
	return tables_load_table(self, Trak, tables_state(self, .Trak))
}

tables_morx :: proc(self: ^Tables) -> (value: Morx, err: Read_Error) {
	return tables_load_table(self, Morx, tables_state(self, .Morx))
}

tables_mort :: proc(self: ^Tables) -> (value: Mort, err: Read_Error) {
	return tables_load_table(self, Mort, tables_state(self, .Mort))
}

tables_kerx :: proc(self: ^Tables) -> (value: Kerx, err: Read_Error) {
	return tables_load_table(self, Kerx, tables_state(self, .Kerx))
}

tables_kern :: proc(self: ^Tables) -> (value: Kern, err: Read_Error) {
	return tables_load_table(self, Kern, tables_state(self, .Kern))
}

tables_colr :: proc(self: ^Tables) -> (value: Colr, err: Read_Error) {
	return tables_load_table(self, Colr, tables_state(self, .Colr))
}

tables_cpal :: proc(self: ^Tables) -> (value: Cpal, err: Read_Error) {
	return tables_load_table(self, Cpal, tables_state(self, .Cpal))
}

tables_cblc :: proc(self: ^Tables) -> (value: Cblc, err: Read_Error) {
	return tables_load_table(self, Cblc, tables_state(self, .Cblc))
}

tables_cbdt :: proc(self: ^Tables) -> (value: Cbdt, err: Read_Error) {
	return tables_load_table(self, Cbdt, tables_state(self, .Cbdt))
}

tables_eblc :: proc(self: ^Tables) -> (value: Eblc, err: Read_Error) {
	return tables_load_table(self, Eblc, tables_state(self, .Eblc))
}

tables_ebdt :: proc(self: ^Tables) -> (value: Ebdt, err: Read_Error) {
	return tables_load_table(self, Ebdt, tables_state(self, .Ebdt))
}

tables_sbix :: proc(self: ^Tables) -> (value: Sbix, err: Read_Error) {
	// should we make the user pass this in?
	maxp := table_provider_selected_maxp(self) or_return
	num_glyphs := selected_maxp_num_glyphs(&maxp)
	return tables_load_table_with_args(self, Sbix, tables_state(self, .Sbix), num_glyphs)
}

tables_varc :: proc(self: ^Tables) -> (value: Varc, err: Read_Error) {
	return tables_load_table(self, Varc, tables_state(self, .Varc))
}
