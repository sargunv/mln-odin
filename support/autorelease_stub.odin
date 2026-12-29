#+build !darwin
package mln_support

// Nothing here autoreleases, so the scope does nothing.
@(deferred_out = autorelease_scope_end)
autorelease_scope :: proc "c" () -> rawptr {
	return nil
}

@(private = "file")
autorelease_scope_end :: proc "c" (pool: rawptr) {}
