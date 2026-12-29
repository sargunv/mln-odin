// Package mln_sys_icu has bindings to the C API of the system's ICU, which
// `load` finds as the program runs, on Linux and Windows; on other systems the package is
// empty. Procedures keep their C names, as fields of `Api`, and constants theirs
// without their prefixes. Only what the locale services of `style` and the font
// matcher of `engine` reach is bound, and none newer than ICU 62, which first
// formatted numbers by skeletons (`unumf_openForSkeletonAndLocale`).
package mln_sys_icu
