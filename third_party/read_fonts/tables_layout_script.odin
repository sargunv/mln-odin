package mln_third_party_read_fonts

// Additional support for working with OpenType scripts and language systems.

import "core:slice"
import "core:strings"
import "mln:support"
import font_types "mln:third_party/font_types"

// A script chosen from a set of candidate tags.
//
// Returned by the `script_list_select` proc.
Selected_Script :: struct {
	// The actual OpenType tag of the chosen script.
	tag:         font_types.Tag,
	// Index of the script in the `Script_List`.
	index:       u16,
	// True if a script was chosen that wasn't in the requested list.
	is_fallback: bool,
}

// Returns the index of the script with the given tag.
script_list_index_for_tag :: proc(self: ^Script_List, tag: font_types.Tag) -> (index: u16, ok: bool) {
	i := support.binary_search_by(
		script_list_script_records(self),
		tag,
		proc(rec: Script_Record, tag: font_types.Tag) -> slice.Ordering {
			return font_types.tag_cmp(script_record_script_tag(rec), tag)
		},
	) or_return
	return u16(i), true
}

// Returns the tag and script at the given index.
script_list_get :: proc(self: ^Script_List, index: u16) -> (value: Tagged_Element(Script), err: Read_Error) {
	records := script_list_script_records(self)
	if int(index) >= len(records) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	rec := records[index]
	script := script_record_script(rec, script_list_offset_data(self)) or_return
	return {tag = script_record_script_tag(rec), element = script}, nil
}

// Finds the first available script that matches one of the given tags.
//
// When none of the requested scripts are available, then `DFLT`, `dflt`
// and `latn` tags are tried in that order.
//
// If you're starting from a Unicode script code, use the
// `script_tags_from_unicode` proc to generate the appropriate set
// of tags to pass to this proc.
//
// See [`hb_ot_layout_table_select_script`](https://github.com/harfbuzz/harfbuzz/blob/2edc371e97d6d2c5ad0e085b26e9af0123501647/src/hb-ot-layout.cc#L547)
// for the corresponding HarfBuzz function.
script_list_select :: proc(self: ^Script_List, tags: []font_types.Tag) -> (selected: Selected_Script, ok: bool) {
	for tag in tags {
		if index, found := script_list_index_for_tag(self, tag); found {
			return {tag = tag, index = index}, true
		}
	}
	fallbacks := [?]font_types.Tag {
		// Try finding 'DFLT'
		font_types.Tag{'D', 'F', 'L', 'T'},
		// Try with 'dflt'; MS site has had typos and many fonts use it now :(
		font_types.Tag{'d', 'f', 'l', 't'},
		// try with 'latn'; some old fonts put their features there even though
		// they're really trying to support Thai, for example :(
		font_types.Tag{'l', 'a', 't', 'n'},
	}
	for tag in fallbacks {
		if index, found := script_list_index_for_tag(self, tag); found {
			return {tag = tag, index = index, is_fallback = true}, true
		}
	}
	return
}

// If the script contains a language system with the given tag, returns
// the index.
script_lang_sys_index_for_tag :: proc(self: ^Script, tag: font_types.Tag) -> (index: u16, ok: bool) {
	i := support.binary_search_by(
		script_lang_sys_records(self),
		tag,
		proc(rec: Lang_Sys_Record, tag: font_types.Tag) -> slice.Ordering {
			return font_types.tag_cmp(lang_sys_record_lang_sys_tag(rec), tag)
		},
	) or_return
	return u16(i), true
}

// Returns the language system with the given index.
script_lang_sys :: proc(self: ^Script, index: u16) -> (value: Tagged_Element(Lang_Sys), err: Read_Error) {
	records := script_lang_sys_records(self)
	if int(index) >= len(records) {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	rec := records[index]
	lang_sys := lang_sys_record_lang_sys(rec, script_offset_data(self)) or_return
	return {tag = lang_sys_record_lang_sys_tag(rec), element = lang_sys}, nil
}

// If the language system references a feature with the given tag,
// returns the index of that feature in the specified feature list.
//
// The feature list can be obtained from the feature list of the parent GSUB
// or GPOS table.
lang_sys_feature_index_for_tag :: proc(
	self: ^Lang_Sys,
	list: ^Feature_List,
	tag: font_types.Tag,
) -> (
	index: u16,
	ok: bool,
) {
	records := feature_list_feature_records(list)
	for ix in lang_sys_feature_indices(self) {
		feature_ix := font_types.big_endian_get(ix)
		if int(feature_ix) < len(records) && feature_record_feature_tag(records[feature_ix]) == tag {
			return feature_ix, true
		}
	}
	return
}

// A prioritized list of OpenType script tags mapped from a Unicode script tag.
//
// This is useful as input to `script_list_select` when you have a Unicode
// script and would like to find the appropriate OpenType script for shaping.
//
// Its default is `SCRIPT_TAGS_DEFAULT`, not the zero value: an unused tag is
// four spaces.
Script_Tags :: struct {
	tags: [3]font_types.Tag,
	len:  int,
}

SCRIPT_TAGS_DEFAULT :: Script_Tags {
	tags = {font_types.TAG_DEFAULT, font_types.TAG_DEFAULT, font_types.TAG_DEFAULT},
}

// Given a [Unicode script code](https://unicode.org/iso15924/iso15924-codes.html),
// returns a prioritized list of matching
// [OpenType script tags](https://learn.microsoft.com/en-us/typography/opentype/spec/scripttags).
//
// See [hb_ot_all_tags_from_script](https://github.com/harfbuzz/harfbuzz/blob/63d09dbefcf7ad9f794ca96445d37b6d8c3c9124/src/hb-ot-tag.cc#L155C1-L155C27)
// for the equivalent HarfBuzz function.
script_tags_from_unicode :: proc(unicode_script: font_types.Tag) -> Script_Tags {
	mapped := SCRIPT_TAGS_DEFAULT
	if new_tag, ok := new_tag_from_unicode(unicode_script); ok {
		// Myanmar maps to mym2 but there is no mym3
		if new_tag != (font_types.Tag{'m', 'y', 'm', '2'}) {
			mapped.tags[mapped.len] = {new_tag[0], new_tag[1], new_tag[2], '3'}
			mapped.len += 1
		}
		mapped.tags[mapped.len] = new_tag
		mapped.len += 1
	}
	mapped.tags[mapped.len] = old_tag_from_unicode(unicode_script)
	mapped.len += 1
	return mapped
}

// Returns a slice containing the mapped script tags.
script_tags_as_slice :: proc(self: ^Script_Tags) -> []font_types.Tag {
	return self.tags[:self.len]
}

// Writes the tags as a list, `[Tag(bng3), Tag(bng2), Tag(beng)]`.
script_tags_debug_format :: proc(b: ^strings.Builder, self: Script_Tags) {
	self := self
	strings.write_byte(b, '[')
	for tag, i in script_tags_as_slice(&self) {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		font_types.tag_debug_format(b, tag)
	}
	strings.write_byte(b, ']')
}

// See <https://github.com/harfbuzz/harfbuzz/blob/63d09dbefcf7ad9f794ca96445d37b6d8c3c9124/src/hb-ot-tag.cc#L37>
@(private = "file")
old_tag_from_unicode :: proc(unicode_script: font_types.Tag) -> font_types.Tag {
	switch unicode_script {
	case {'Z', 'm', 't', 'h'}:
		return {'m', 'a', 't', 'h'}
	// Katakana and Hiragana both map to 'kana'
	case {'H', 'i', 'r', 'a'}:
		return {'k', 'a', 'n', 'a'}
	// Spaces at the end are preserved, unlike ISO 15924
	case {'L', 'a', 'o', 'o'}:
		return {'l', 'a', 'o', ' '}
	case {'Y', 'i', 'i', 'i'}:
		return {'y', 'i', ' ', ' '}
	// Unicode 5.0 additions
	case {'N', 'k', 'o', 'o'}:
		return {'n', 'k', 'o', ' '}
	// Unicode 5.1 additions
	case {'V', 'a', 'i', 'i'}:
		return {'v', 'a', 'i', ' '}
	}
	// Else, just change the first char to lowercase
	tag := unicode_script
	if 'A' <= tag[0] && tag[0] <= 'Z' {
		tag[0] += 'a' - 'A'
	}
	return tag
}

// One entry of `unicode_to_new_opentype_script_tags`.
@(private)
Unicode_To_New_Opentype_Script_Tags_Entry :: struct {
	script: [4]u8,
	tag:    font_types.Tag,
}

// Maps Unicode script codes to "new" OpenType script tags, ordered by code.
@(rodata)
unicode_to_new_opentype_script_tags := [?]Unicode_To_New_Opentype_Script_Tags_Entry {
	{{'B', 'e', 'n', 'g'}, font_types.Tag{'b', 'n', 'g', '2'}},
	{{'D', 'e', 'v', 'a'}, font_types.Tag{'d', 'e', 'v', '2'}},
	{{'G', 'u', 'j', 'r'}, font_types.Tag{'g', 'j', 'r', '2'}},
	{{'G', 'u', 'r', 'u'}, font_types.Tag{'g', 'u', 'r', '2'}},
	{{'K', 'n', 'd', 'a'}, font_types.Tag{'k', 'n', 'd', '2'}},
	{{'M', 'l', 'y', 'm'}, font_types.Tag{'m', 'l', 'm', '2'}},
	{{'M', 'y', 'm', 'r'}, font_types.Tag{'m', 'y', 'm', '2'}},
	{{'O', 'r', 'y', 'a'}, font_types.Tag{'o', 'r', 'y', '2'}},
	{{'T', 'a', 'm', 'l'}, font_types.Tag{'t', 'm', 'l', '2'}},
	{{'T', 'e', 'l', 'u'}, font_types.Tag{'t', 'e', 'l', '2'}},
}

// See <https://github.com/harfbuzz/harfbuzz/blob/63d09dbefcf7ad9f794ca96445d37b6d8c3c9124/src/hb-ot-tag.cc#L84>
@(private = "file")
new_tag_from_unicode :: proc(unicode_script: font_types.Tag) -> (tag: font_types.Tag, ok: bool) {
	ix := support.binary_search_by(
		unicode_to_new_opentype_script_tags[:],
		([4]u8)(unicode_script),
		proc(entry: Unicode_To_New_Opentype_Script_Tags_Entry, key: [4]u8) -> slice.Ordering {
			return font_types.tag_cmp(font_types.Tag(entry.script), font_types.Tag(key))
		},
	) or_return
	return unicode_to_new_opentype_script_tags[ix].tag, true
}
