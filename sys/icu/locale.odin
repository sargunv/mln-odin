#+build linux, windows
package mln_sys_icu

import "core:strings"

// Room for every locale id and language tag that names a real locale: ICU's own
// `ULOC_FULLNAME_CAPACITY` is 157.
@(private)
LOCALE_CAPACITY :: 512

// ICU's id of the locale that a BCP 47 language tag names, whose subtags `-` or
// `_` separates, with its extensions as keywords: `de_DE@collation=phonebook`
// of `de-DE-u-co-phonebk`. Not ok for a malformed tag, and for "". Returns
// memory from `allocator`.
@(require_results)
locale_from_tag :: proc(api: ^Api, tag: string, allocator := context.allocator) -> (id: cstring, ok: bool) {
	dashed, _ := strings.replace_all(tag, "_", "-", context.temp_allocator)
	buf: [LOCALE_CAPACITY]u8
	parsed: i32
	err: Error_Code
	length := api.uloc_forLanguageTag(
		strings.clone_to_cstring(dashed, context.temp_allocator),
		&buf[0],
		len(buf),
		&parsed,
		&err,
	)
	if failed(err) || int(length) >= len(buf) || tag == "" || int(parsed) != len(tag) {
		return
	}
	return strings.clone_to_cstring(string(buf[:length]), allocator), true
}

// The canonical BCP 47 tag of the locale `id`, with its keywords as extensions:
// `und` for a locale without a language. Not ok for an id that ICU can't
// write. Returns memory from `allocator`.
@(require_results)
locale_to_tag :: proc(api: ^Api, id: cstring, allocator := context.allocator) -> (tag: string, ok: bool) {
	buf: [LOCALE_CAPACITY]u8
	err: Error_Code
	length := api.uloc_toLanguageTag(id, &buf[0], len(buf), false, &err)
	if failed(err) || int(length) >= len(buf) {
		return
	}
	return strings.clone(string(buf[:length]), allocator), true
}

// What `part`, a function of the API, writes of the locale `id`, such as
// `api.uloc_getLanguage`: "" when it fails. Returns memory from `allocator`.
@(require_results)
locale_part :: proc(part: Locale_Part, id: cstring, allocator := context.allocator) -> cstring {
	buf: [LOCALE_CAPACITY]u8
	err: Error_Code
	length := part(id, &buf[0], len(buf), &err)
	if failed(err) || int(length) >= len(buf) {
		length = 0
	}
	return strings.clone_to_cstring(string(buf[:length]), allocator)
}

// The locale `id` with a language that isn't an alias of another: `zh_TW` of
// `cmn_TW`. Not ok when CLDR has no likely script for the language, so doesn't
// know it. Returns memory from `allocator`.
@(require_results)
locale_canonical :: proc(api: ^Api, id: cstring, allocator := context.allocator) -> (canonical: cstring, ok: bool) {
	language := locale_part(api.uloc_getLanguage, id, context.temp_allocator)
	likely := locale_part(api.uloc_addLikelySubtags, language, context.temp_allocator)
	if locale_part(api.uloc_getScript, likely, context.temp_allocator) == "" {
		return
	}
	likely_language := locale_part(api.uloc_getLanguage, likely, context.temp_allocator)
	if language == "" || likely_language == language {
		return strings.clone_to_cstring(string(id), allocator), true
	}
	rest := string(id)[len(language):]
	return strings.clone_to_cstring(
			strings.concatenate({string(likely_language), rest}, context.temp_allocator),
			allocator,
		),
		true
}
