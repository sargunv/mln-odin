#+build linux, windows
package mln_sys_icu

import "core:c"
import "core:sync"

// `UErrorCode`: negative values are warnings and positive ones errors. ICU's
// functions do nothing when they are passed an error, and only write this for
// one of their own, so it starts at zero.
Error_Code :: enum c.int {
	ZERO_ERROR            = 0,
	BUFFER_OVERFLOW_ERROR = 15,
}

// `U_FAILURE`.
@(require_results)
failed :: proc "contextless" (code: Error_Code) -> bool {
	return c.int(code) > 0
}

Collator :: struct {} // opaque `UCollator`
Enumeration :: struct {} // opaque `UEnumeration`
Number_Formatter :: struct {} // opaque `UNumberFormatter`
Formatted_Number :: struct {} // opaque `UFormattedNumber`

// `UColAttribute`.
Collation_Attribute :: enum c.int {
	CASE_LEVEL = 3,
	STRENGTH   = 5,
}

// `UColAttributeValue`.
Collation_Attribute_Value :: enum c.int {
	PRIMARY   = 0,
	SECONDARY = 1,
	TERTIARY  = 2,
	OFF       = 16,
	ON        = 17,
}

// ICU's functions, by their names there. A length of -1 is that of a text that
// ends in a zero.
Api :: struct {
	u_errorName:                    proc "c" (code: Error_Code) -> cstring,
	uloc_forLanguageTag:            proc "c" (
		tag: cstring,
		id: [^]u8,
		capacity: i32,
		parsed: ^i32,
		err: ^Error_Code,
	) -> i32,
	uloc_toLanguageTag:             proc "c" (
		id: cstring,
		tag: [^]u8,
		capacity: i32,
		strict: b8,
		err: ^Error_Code,
	) -> i32,
	uloc_addLikelySubtags:          Locale_Part,
	uloc_getBaseName:               Locale_Part,
	uloc_getLanguage:               Locale_Part,
	uloc_getScript:                 Locale_Part,
	uloc_getKeywordValue:           proc "c" (
		id: cstring,
		keyword: cstring,
		value: [^]u8,
		capacity: i32,
		err: ^Error_Code,
	) -> i32,
	uenum_next:                     proc "c" (values: ^Enumeration, length: ^i32, err: ^Error_Code) -> cstring,
	uenum_close:                    proc "c" (values: ^Enumeration),
	ucol_open:                      proc "c" (id: cstring, err: ^Error_Code) -> ^Collator,
	ucol_close:                     proc "c" (collator: ^Collator),
	ucol_setAttribute:              proc "c" (
		collator: ^Collator,
		attribute: Collation_Attribute,
		value: Collation_Attribute_Value,
		err: ^Error_Code,
	),
	ucol_strcollUTF8:               proc "c" (
		collator: ^Collator,
		left: [^]u8,
		left_length: i32,
		right: [^]u8,
		right_length: i32,
		err: ^Error_Code,
	) -> c.int,
	ucol_getKeywordValuesForLocale: proc "c" (
		keyword: cstring,
		id: cstring,
		commonly_used: b8,
		err: ^Error_Code,
	) -> ^Enumeration,
	ucurr_getDefaultFractionDigits: proc "c" (currency: [^]u16, err: ^Error_Code) -> i32,
	unumf_openForSkeletonAndLocale: proc "c" (
		skeleton: [^]u16,
		length: i32,
		id: cstring,
		err: ^Error_Code,
	) -> ^Number_Formatter,
	unumf_close:                    proc "c" (formatter: ^Number_Formatter),
	unumf_openResult:               proc "c" (err: ^Error_Code) -> ^Formatted_Number,
	unumf_closeResult:              proc "c" (result: ^Formatted_Number),
	unumf_formatDouble:             proc "c" (
		formatter: ^Number_Formatter,
		value: f64,
		result: ^Formatted_Number,
		err: ^Error_Code,
	),
	unumf_resultToString:           proc "c" (
		result: ^Formatted_Number,
		text: [^]u16,
		capacity: i32,
		err: ^Error_Code,
	) -> i32,
}

// A function that writes a part of the locale `id`, or a change of it, into
// `text`, and returns its length.
Locale_Part :: #type proc "c" (id: cstring, text: [^]u8, capacity: i32, err: ^Error_Code) -> i32

@(private = "file")
loaded: struct {
	once:    sync.Once,
	// These are written under `once`: every function, or none and `problem` says
	// why, in memory of the process.
	api:     Api,
	problem: string,
}

// The library, or why the system has none. The first call looks for it, and it
// then stays loaded.
@(require_results)
load :: proc() -> (api: ^Api, problem: string) {
	sync.once_do(&loaded.once, proc() {
		loaded.api, loaded.problem = find()
	})
	if loaded.problem != "" {
		return nil, loaded.problem
	}
	return &loaded.api, ""
}
