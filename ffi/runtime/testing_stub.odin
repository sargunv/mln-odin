#+build !darwin
package mln_ffi_runtime

// feature: testing
@(require) import "core:time"
// feature: testing
@(require) import mln_style "mln:style"

when FEATURE_TESTING {
	// No display's refreshes: the package has no frame pacer for the platform's
	// display.
	Display_Refreshes :: struct {}

	@(require_results)
	display_refreshes_make :: proc() -> Display_Refreshes { 	// lint: static-getter (macOS's opens the display)
		return {}
	}

	// Fails with `mln_style.Error_Kind.Unsupported`.
	display_refreshes_refresh_when_scheduled :: proc(
		self: ^Display_Refreshes,
		time_: time.Duration,
	) -> (
		err: mln_style.Error,
	) {
		return mln_style.error_unsupported("the platform's display has no frame pacer")
	}
}
