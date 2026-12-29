#+build !windows
package mln_engine

// A library thread needs nothing before and after its work here.

@(private)
library_thread_begin :: proc "contextless" () {
}

@(private)
library_thread_end :: proc "contextless" () {
}
