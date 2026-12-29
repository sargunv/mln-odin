package mln_engine

// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:fmt"
// feature: system-fonts
@(require) import win32 "core:sys/windows"
// feature: system-fonts
@(require) import "core:unicode/utf16"

// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import "mln:sys/dwrite"

// The font for a character from DirectWrite's system font fallback
// (`IDWriteFontFallback::MapCharacters`): the font asked for when it has the
// character, else the font Windows draws it in for the text's language, at the
// weight and style asked for.

when FEATURE_SYSTEM_FONTS {
	// DirectWrite's system font fallback. Its objects may be used from any thread.
	// Crosses threads.
	@(private)
	Direct_Write :: struct {
		fallback: ^dwrite.Font_Fallback, // Strong.
		// The installed fonts, in which the fallback looks up the family asked for.
		fonts:    ^dwrite.Font_Collection, // Strong.
	}

	// Loads DirectWrite; `ok` is false, after logging it, where its fallback is
	// missing.
	@(private, require_results)
	direct_write_make :: proc() -> (finder: Direct_Write, ok: bool) {
		problem: string
		finder, problem = direct_write_open()
		if problem != "" {
			direct_write_destroy(&finder)
			support.log_event(
				.Warn,
				LOG_TARGET_GLYPH,
				"Without DirectWrite, no text draws in the system's fonts",
				{"error", problem},
			)
			return
		}
		return finder, true
	}

	// What it gets as far as `problem`, which is "" for none.
	@(private = "file", require_results)
	direct_write_open :: proc() -> (finder: Direct_Write, problem: string) {
		failure :: proc(what: string, code: dwrite.HRESULT) -> string {
			return fmt.tprintf("%s: 0x%08X", what, u32(code)) if win32.FAILED(code) else ""
		}
		api: ^dwrite.Api
		api, problem = dwrite.load()
		if api == nil {
			return
		}
		factory: ^dwrite.Factory2
		problem = failure(
			"DWriteCreateFactory",
			api.CreateFactory(.SHARED, &dwrite.factory2_iid, (^^dwrite.IUnknown)(&factory)),
		)
		if problem != "" {
			return
		}
		defer factory->Release()
		problem = failure("GetSystemFontFallback", factory->GetSystemFontFallback(&finder.fallback))
		if problem == "" {
			problem = failure("GetSystemFontCollection", factory->GetSystemFontCollection(&finder.fonts, false))
		}
		return
	}

	@(private)
	direct_write_destroy :: proc(self: ^Direct_Write) {
		com_release(self.fallback)
		com_release(self.fonts)
		self^ = {}
	}

	// Releases a COM object. Nil is allowed.
	@(private = "file")
	com_release :: proc(object: ^dwrite.IUnknown) {
		if object != nil {
			object->Release()
		}
	}

	// The font that Windows draws `query`'s character in for the one of its
	// languages that a lookup takes (`for_lookup`), or for the user's language when
	// it has none. Returns memory from `allocator`; free it with
	// `font_candidates_destroy`.
	@(private, require_results)
	direct_write_candidates :: proc(
		self: ^Direct_Write,
		query: ^Query,
		allocator := context.allocator,
	) -> [dynamic]Font_Candidate {
		candidates := make([dynamic]Font_Candidate, allocator)
		if candidate, ok := direct_write_font_for(self, query, allocator); ok {
			append(&candidates, candidate)
		}
		return candidates
	}

	@(private = "file", require_results)
	direct_write_font_for :: proc(
		self: ^Direct_Write,
		query: ^Query,
		allocator: runtime.Allocator,
	) -> (
		candidate: Font_Candidate,
		ok: bool,
	) {
		language := for_lookup(query.languages)
		if language == "" {
			if languages := preferred(context.temp_allocator); len(languages) > 0 {
				language = languages[0]
			}
		}
		text: [2]u16
		probe := Probe {
			text_analysis_source = {vtable = &probe_vtable},
			locale = win32.utf8_to_wstring(language, context.temp_allocator),
		}
		probe.text = text[:utf16.encode(text[:], {query.probe})]

		// Without a family the fallback takes none for asked for.
		family: cstring16
		if name, has_family := query.family.?; has_family {
			family = win32.utf8_to_wstring(name, context.temp_allocator)
		}
		font: ^dwrite.Font
		mapped: u32
		scale: f32
		code := self.fallback->MapCharacters(
			&probe.text_analysis_source,
			0,
			u32(len(probe.text)),
			self.fonts,
			family,
			dwrite.Font_Weight(query.weight),
			.ITALIC if query.italic else .NORMAL,
			.NORMAL,
			&mapped,
			&font,
			&scale,
		)
		defer com_release(font)
		if win32.FAILED(code) || font == nil {
			return
		}
		candidate.source = font_source(font, allocator) or_return
		candidate.family = font_family_name(font, allocator)
		return candidate, true
	}

	// The font's family name, in the first language it has it in; "" for none.
	// Returns memory from `allocator`.
	@(private = "file", require_results)
	font_family_name :: proc(font: ^dwrite.Font, allocator := context.allocator) -> string {
		family: ^dwrite.Font_Family
		defer com_release(family)
		if win32.FAILED(font->GetFontFamily(&family)) {
			return ""
		}
		names: ^dwrite.Localized_Strings
		defer com_release(names)
		if win32.FAILED(family->GetFamilyNames(&names)) {
			return ""
		}
		length: u32
		if win32.FAILED(names->GetStringLength(0, &length)) {
			return ""
		}
		name := make([]u16, length + 1, context.temp_allocator)
		if win32.FAILED(names->GetString(0, raw_data(name), length + 1)) {
			return ""
		}
		text, _ := win32.utf16_to_utf8(name[:length], allocator)
		return text
	}

	// The font's file and its face in it; not ok when it isn't a local file. Returns
	// memory from `allocator`.
	@(private = "file", require_results)
	font_source :: proc(
		font: ^dwrite.Font,
		allocator := context.allocator,
	) -> (
		source: System_Fonts_Source,
		ok: bool,
	) {
		face: ^dwrite.Font_Face
		defer com_release(face)
		if win32.FAILED(font->CreateFontFace(&face)) {
			return
		}
		// Only a Type 1 font has more files than one, and then this fails.
		file: ^dwrite.Font_File
		defer com_release(file)
		count := u32(1)
		if win32.FAILED(face->GetFiles(&count, &file)) || file == nil {
			return
		}
		key: rawptr
		key_size: u32
		if win32.FAILED(file->GetReferenceKey(&key, &key_size)) {
			return
		}
		any_loader: ^dwrite.IUnknown
		defer com_release(any_loader)
		if win32.FAILED(file->GetLoader(&any_loader)) {
			return
		}
		loader: ^dwrite.Local_Font_File_Loader
		defer com_release(loader)
		if win32.FAILED(any_loader->QueryInterface(&dwrite.local_font_file_loader_iid, (^rawptr)(&loader))) {
			return
		}
		length: u32
		if win32.FAILED(loader->GetFilePathLengthFromKey(key, key_size, &length)) {
			return
		}
		wide := make([]u16, length + 1, context.temp_allocator)
		if win32.FAILED(loader->GetFilePathFromKey(key, key_size, raw_data(wide), length + 1)) {
			return
		}
		path, _ := win32.utf16_to_utf8(wide[:length], context.temp_allocator)
		return system_fonts_source_file(path, face->GetIndex(), allocator), path != ""
	}

	// One letter in one language, as text that DirectWrite analyzes. It lives on the
	// stack of the lookup, which no reference outlives: DirectWrite keeps none.
	@(private = "file")
	Probe :: struct {
		text_analysis_source: dwrite.Text_Analysis_Source,
		text:                 []u16, // Borrowed: valid for the lookup.
		// The language's BCP 47 tag. Borrowed: valid for the lookup.
		locale:               cstring16,
	}

	@(private = "file")
	probe_of :: proc "contextless" (this: ^dwrite.Text_Analysis_Source) -> ^Probe {
		return container_of(this, Probe, "text_analysis_source")
	}

	@(private = "file", rodata)
	probe_vtable := dwrite.Text_Analysis_Source_VTable {
		QueryInterface = proc "system" (
			this: ^dwrite.Text_Analysis_Source,
			iid: ^win32.GUID,
			object: ^rawptr,
		) -> dwrite.HRESULT {
			if iid^ != dwrite.text_analysis_source_iid && iid^ != win32.IUnknown_UUID^ {
				object^ = nil
				return transmute(dwrite.HRESULT)u32(win32.E_NOINTERFACE)
			}
			object^ = this
			return win32.S_OK
		},
		AddRef = proc "system" (this: ^dwrite.Text_Analysis_Source) -> u32 {
			return 1
		},
		Release = proc "system" (this: ^dwrite.Text_Analysis_Source) -> u32 {
			return 1
		},
		GetTextAtPosition = proc "system" (
			this: ^dwrite.Text_Analysis_Source,
			position: u32,
			text: ^[^]u16,
			length: ^u32,
		) -> dwrite.HRESULT {
			self := probe_of(this)
			rest := self.text[min(int(position), len(self.text)):]
			text^ = raw_data(rest) if len(rest) > 0 else nil
			length^ = u32(len(rest))
			return win32.S_OK
		},
		GetTextBeforePosition = proc "system" (
			this: ^dwrite.Text_Analysis_Source,
			position: u32,
			text: ^[^]u16,
			length: ^u32,
		) -> dwrite.HRESULT {
			self := probe_of(this)
			before := self.text[:position] if int(position) <= len(self.text) else nil
			text^ = raw_data(before) if len(before) > 0 else nil
			length^ = u32(len(before))
			return win32.S_OK
		},
		GetParagraphReadingDirection = proc "system" (this: ^dwrite.Text_Analysis_Source) -> dwrite.Reading_Direction {
			return .LEFT_TO_RIGHT
		},
		GetLocaleName = proc "system" (
			this: ^dwrite.Text_Analysis_Source,
			position: u32,
			length: ^u32,
			locale: ^cstring16,
		) -> dwrite.HRESULT {
			self := probe_of(this)
			length^ = u32(max(len(self.text) - int(position), 0))
			locale^ = self.locale
			return win32.S_OK
		},
		GetNumberSubstitution = proc "system" (
			this: ^dwrite.Text_Analysis_Source,
			position: u32,
			length: ^u32,
			substitution: ^^dwrite.IUnknown,
		) -> dwrite.HRESULT {
			length^ = u32(max(len(probe_of(this).text) - int(position), 0))
			substitution^ = nil
			return win32.S_OK
		},
	}
}
