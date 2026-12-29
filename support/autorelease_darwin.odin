package mln_support

import NS "core:sys/darwin/Foundation"

// An Objective-C autorelease pool for the rest of the calling scope: what is
// autoreleased meanwhile is released when the scope ends. Every thread entry,
// every Gpu call that encodes or compiles, and every block body opens one.
// Pools nest, and each belongs to the thread that opened it.
autorelease_scope :: NS.scoped_autoreleasepool
