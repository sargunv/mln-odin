package mln_sys_dwrite

import "core:strings"
import "core:sync"
import win32 "core:sys/windows"

import "mln:support"
import "mln:sys/platform"

HRESULT :: win32.HRESULT
IUnknown :: win32.IUnknown

// `DWRITE_FACTORY_TYPE`.
Factory_Type :: enum i32 {
	SHARED = 0,
}

// `DWRITE_FONT_STYLE`.
Font_Style :: enum i32 {
	NORMAL = 0,
	ITALIC = 2,
}

// `DWRITE_FONT_STRETCH`.
Font_Stretch :: enum i32 {
	NORMAL = 5,
}

// `DWRITE_FONT_WEIGHT`: an OpenType weight.
Font_Weight :: distinct i32

// `DWRITE_READING_DIRECTION`.
Reading_Direction :: enum i32 {
	LEFT_TO_RIGHT = 0,
}

@(rodata)
factory2_iid := win32.GUID{0x0439fc60, 0xca44, 0x4994, {0x8d, 0xee, 0x3a, 0x9a, 0xf7, 0xb7, 0x32, 0xec}}

// `IDWriteFactory2`, with the methods of `IDWriteFactory` and `IDWriteFactory1`.
Factory2 :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Factory2_VTable,
}
Factory2_VTable :: struct {
	using iunknown_vtable:   win32.IUnknown_VTable,
	GetSystemFontCollection: proc "system" (
		this: ^Factory2,
		collection: ^^Font_Collection,
		check_for_updates: win32.BOOL,
	) -> HRESULT,
	_:                       [22]rawptr,
	GetSystemFontFallback:   proc "system" (this: ^Factory2, fallback: ^^Font_Fallback) -> HRESULT,
}

// `IDWriteFontCollection`.
Font_Collection :: struct {
	#subtype iunknown: IUnknown,
}

// `IDWriteFontFallback`.
Font_Fallback :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Font_Fallback_VTable,
}
Font_Fallback_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	// `font` is nil where no font has the character.
	MapCharacters:         proc "system" (
		this: ^Font_Fallback,
		source: ^Text_Analysis_Source,
		text_position: u32,
		text_length: u32,
		base_collection: ^Font_Collection,
		base_family_name: cstring16,
		base_weight: Font_Weight,
		base_style: Font_Style,
		base_stretch: Font_Stretch,
		mapped_length: ^u32,
		mapped_font: ^^Font,
		scale: ^f32,
	) -> HRESULT,
}

// `IDWriteFont`.
Font :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Font_VTable,
}
Font_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	GetFontFamily:         proc "system" (this: ^Font, family: ^^Font_Family) -> HRESULT,
	_:                     [9]rawptr,
	CreateFontFace:        proc "system" (this: ^Font, face: ^^Font_Face) -> HRESULT,
}

// `IDWriteFontFamily`, with the methods of `IDWriteFontList`.
Font_Family :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Font_Family_VTable,
}
Font_Family_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	_:                     [3]rawptr,
	GetFamilyNames:        proc "system" (this: ^Font_Family, names: ^^Localized_Strings) -> HRESULT,
}

// `IDWriteLocalizedStrings`.
Localized_Strings :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Localized_Strings_VTable,
}
Localized_Strings_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	_:                     [4]rawptr,
	// Without the zero at its end, for which `GetString` needs room too.
	GetStringLength:       proc "system" (this: ^Localized_Strings, index: u32, length: ^u32) -> HRESULT,
	GetString:             proc "system" (this: ^Localized_Strings, index: u32, text: [^]u16, size: u32) -> HRESULT,
}

// `IDWriteFontFace`.
Font_Face :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Font_Face_VTable,
}
Font_Face_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	_:                     rawptr,
	GetFiles:              proc "system" (this: ^Font_Face, count: ^u32, files: [^]^Font_File) -> HRESULT,
	GetIndex:              proc "system" (this: ^Font_Face) -> u32,
}

// `IDWriteFontFile`.
Font_File :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Font_File_VTable,
}
Font_File_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	// The key belongs to the file.
	GetReferenceKey:       proc "system" (this: ^Font_File, key: ^rawptr, size: ^u32) -> HRESULT,
	// An `IDWriteFontFileLoader`.
	GetLoader:             proc "system" (this: ^Font_File, loader: ^^IUnknown) -> HRESULT,
}

@(rodata)
local_font_file_loader_iid := win32.GUID{0xb2d9f3ec, 0xc9fe, 0x4a11, {0xa2, 0xec, 0xd8, 0x62, 0x08, 0xf7, 0xc0, 0xa2}}

// `IDWriteLocalFontFileLoader`, with the method of `IDWriteFontFileLoader`: that
// of the fonts in files of this machine.
Local_Font_File_Loader :: struct #raw_union {
	#subtype iunknown: IUnknown,
	using vtable:      ^Local_Font_File_Loader_VTable,
}
Local_Font_File_Loader_VTable :: struct {
	using iunknown_vtable:    win32.IUnknown_VTable,
	_:                        rawptr,
	// Without the zero at its end, for which `GetFilePathFromKey` needs room too.
	GetFilePathLengthFromKey: proc "system" (
		this: ^Local_Font_File_Loader,
		key: rawptr,
		key_size: u32,
		length: ^u32,
	) -> HRESULT,
	GetFilePathFromKey:       proc "system" (
		this: ^Local_Font_File_Loader,
		key: rawptr,
		key_size: u32,
		path: [^]u16,
		size: u32,
	) -> HRESULT,
}

@(rodata)
text_analysis_source_iid := win32.GUID{0x688e1a58, 0x5094, 0x47c8, {0xad, 0xc8, 0xfb, 0xce, 0xa6, 0x0a, 0xe9, 0x2b}}

// `IDWriteTextAnalysisSource`, which the caller of DirectWrite implements.
Text_Analysis_Source :: struct {
	vtable: ^Text_Analysis_Source_VTable,
}
Text_Analysis_Source_VTable :: struct {
	QueryInterface:               proc "system" (
		this: ^Text_Analysis_Source,
		iid: ^win32.GUID,
		object: ^rawptr,
	) -> HRESULT,
	AddRef:                       proc "system" (this: ^Text_Analysis_Source) -> u32,
	Release:                      proc "system" (this: ^Text_Analysis_Source) -> u32,
	GetTextAtPosition:            proc "system" (
		this: ^Text_Analysis_Source,
		position: u32,
		text: ^[^]u16,
		length: ^u32,
	) -> HRESULT,
	GetTextBeforePosition:        proc "system" (
		this: ^Text_Analysis_Source,
		position: u32,
		text: ^[^]u16,
		length: ^u32,
	) -> HRESULT,
	GetParagraphReadingDirection: proc "system" (this: ^Text_Analysis_Source) -> Reading_Direction,
	GetLocaleName:                proc "system" (
		this: ^Text_Analysis_Source,
		position: u32,
		length: ^u32,
		locale: ^cstring16,
	) -> HRESULT,
	// An `IDWriteNumberSubstitution`.
	GetNumberSubstitution:        proc "system" (
		this: ^Text_Analysis_Source,
		position: u32,
		length: ^u32,
		substitution: ^^IUnknown,
	) -> HRESULT,
}

// DirectWrite's function, by its name there after `DWrite`.
Api :: struct {
	CreateFactory: proc "system" (kind: Factory_Type, iid: ^win32.GUID, factory: ^^IUnknown) -> HRESULT,
}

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
		library, why := platform.library_open_system("dwrite.dll")
		if library != nil {
			why = platform.library_table(library, &loaded.api, "DWrite")
			if why == "" {
				return
			}
			platform.library_close(library)
		}
		loaded.problem = strings.clone(why, support.process_allocator())
	})
	if loaded.problem != "" {
		return nil, loaded.problem
	}
	return &loaded.api, ""
}
