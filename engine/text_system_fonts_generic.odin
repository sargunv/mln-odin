package mln_engine

// feature: system-fonts
@(require) import "core:slice"

// CSS's generic font family names, which a `text-font` name may use as a
// browser's `font-family` does: `serif`, `sans-serif`, `monospace`,
// `cursive`, `fantasy` and `system-ui`.
//
// Each name draws in the font that the platform's main browser draws it in.
// fontconfig knows the names itself. CoreText and DirectWrite don't, so they map
// to the families that Safari and Edge use by default.

when FEATURE_SYSTEM_FONTS {
	// The generic names.
	@(private = "file", rodata)
	generic_names := [6]string{"serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui"}

	// Whether `family` is a generic name.
	@(private, require_results)
	is_generic :: proc(family: string) -> bool {
		return slice.contains(generic_names[:], family)
	}

	// `query`, with a generic name that the platform's font matcher doesn't
	// know swapped for its browser's family, which it looks up by family alone.
	// It borrows what `query` borrows.
	@(private, require_results)
	resolved :: proc(query: ^Query) -> Query {
		drawn, ok := family(query.family.? or_else "")
		if !ok {
			return query^
		}
		resolved_query := query^
		resolved_query.name = nil
		resolved_query.family = drawn
		return resolved_query
	}

	// The family that the platform's browser draws the generic name `family`
	// in, where the platform's font matcher doesn't know the name; `ok` is false for
	// any other name, and where the matcher knows the names. On Apple's
	// platforms, `system-ui` stays as it is for CoreText, which draws it in the
	// system UI font.
	@(private, require_results)
	family :: proc(family: string) -> (drawn: string, ok: bool) {
		when ODIN_OS == .Darwin {
			// Safari's defaults (WebKit's `UnifiedWebPreferences.yaml`). iOS has no
			// Times, and WebKit draws its alternate, Times New Roman.
			MACOS :: ODIN_PLATFORM_SUBTARGET == .Default
			switch family {
			case "serif":
				return "Times" when MACOS else "Times New Roman", true
			case "sans-serif":
				return "Helvetica", true
			case "monospace":
				return "Courier", true
			case "cursive":
				return "Apple Chancery" when MACOS else "Snell Roundhand", true
			case "fantasy":
				return "Papyrus", true
			}
		} else when ODIN_OS == .Windows {
			// Edge's defaults, which Chrome and Firefox share.
			switch family {
			case "serif":
				return "Times New Roman", true
			case "sans-serif":
				return "Arial", true
			case "monospace":
				return "Consolas", true
			case "cursive":
				return "Comic Sans MS", true
			case "fantasy":
				return "Impact", true
			case "system-ui":
				return "Segoe UI", true
			}
		}
		return
	}
}
