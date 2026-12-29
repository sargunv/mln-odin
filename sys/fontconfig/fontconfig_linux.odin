package mln_sys_fontconfig

import "core:c"
import "core:strings"
import "core:sync"

import "mln:support"
import "mln:sys/platform"

Config :: struct {} // opaque `FcConfig`
Pattern :: struct {} // opaque `FcPattern`
Char_Set :: struct {} // opaque `FcCharSet`

// `FcFontSet`.
Font_Set :: struct {
	nfont: c.int,
	sfont: c.int,
	fonts: [^]^Pattern,
}

// `FcResult`. Only what the callers tell apart is named.
Result :: enum c.int {
	Match = 0,
}

// `FcMatchKind`.
Match_Kind :: enum c.int {
	Pattern = 0,
}

// fontconfig's functions, by their names there after `Fc`.
Api :: struct {
	InitLoadConfigAndFonts: proc "c" () -> ^Config,
	ConfigDestroy:          proc "c" (config: ^Config),
	NameParse:              proc "c" (name: cstring) -> ^Pattern,
	PatternDestroy:         proc "c" (pattern: ^Pattern),
	PatternAddCharSet:      proc "c" (pattern: ^Pattern, object: cstring, set: ^Char_Set) -> b32,
	PatternGetString:       proc "c" (pattern: ^Pattern, object: cstring, n: c.int, value: ^cstring) -> Result,
	PatternGetInteger:      proc "c" (pattern: ^Pattern, object: cstring, n: c.int, value: ^c.int) -> Result,
	PatternGetCharSet:      proc "c" (pattern: ^Pattern, object: cstring, n: c.int, value: ^^Char_Set) -> Result,
	CharSetCreate:          proc "c" () -> ^Char_Set,
	CharSetDestroy:         proc "c" (set: ^Char_Set),
	CharSetAddChar:         proc "c" (set: ^Char_Set, character: rune) -> b32,
	CharSetHasChar:         proc "c" (set: ^Char_Set, character: rune) -> b32,
	ConfigSubstitute:       proc "c" (config: ^Config, pattern: ^Pattern, kind: Match_Kind) -> b32,
	DefaultSubstitute:      proc "c" (pattern: ^Pattern),
	FontSort:               proc "c" (
		config: ^Config,
		pattern: ^Pattern,
		trim: b32,
		set: ^^Char_Set,
		result: ^Result,
	) -> ^Font_Set,
	FontSetDestroy:         proc "c" (set: ^Font_Set),
}

// The second is of the package for developers.
@(private = "file", rodata)
library_names := [?]string{"libfontconfig.so.1", "libfontconfig.so"}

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

@(private = "file")
find :: proc() -> (api: Api, problem: string) {
	for name in library_names {
		library, why := platform.library_open(name)
		if library != nil {
			why = platform.library_table(library, &api, "Fc")
			if why == "" {
				return api, ""
			}
			platform.library_close(library)
		}
		problem = problem if problem != "" else why
	}
	return {}, strings.clone(problem, support.process_allocator())
}
