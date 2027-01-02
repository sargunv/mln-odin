#+test
package mln_engine

// Sample complex scripts checked by the system-font tests.

// Only where the fonts come with the system: fontconfig's are whichever the
// user installed, and the best of them for a script may not shape it.
@(private)
SYSTEM_BRINGS_FONTS ::
	FEATURE_SYSTEM_FONTS && (ODIN_OS == .Windows || ODIN_OS == .Darwin || ODIN_PLATFORM_SUBTARGET == .Android)

when SYSTEM_BRINGS_FONTS {
	@(private)
	Script :: struct {
		language: string,
		probe:    rune,
	}

	@(private, rodata)
	scripts := [15]Script {
		{language = "hi", probe = '\u0915'},
		{language = "bn", probe = '\u0995'},
		{language = "pa", probe = '\u0A15'},
		{language = "gu", probe = '\u0A95'},
		{language = "or", probe = '\u0B15'},
		{language = "ta", probe = '\u0B95'},
		{language = "te", probe = '\u0C15'},
		{language = "kn", probe = '\u0C95'},
		{language = "ml", probe = '\u0D15'},
		{language = "si", probe = '\u0D9A'},
		{language = "th", probe = '\u0E01'},
		{language = "lo", probe = '\u0E81'},
		{language = "bo", probe = '\u0F40'},
		{language = "my", probe = '\u1000'},
		{language = "km", probe = '\u1780'},
	}
}
