// Package mln_sys_dwrite has bindings to DirectWrite, the font system of Windows,
// which `load` finds as the program runs; on other systems the package is empty.
// Interfaces have their C++ names without `IDWrite`, and methods keep theirs.
// Only what the font matcher of `engine` reaches is bound: the slots of an
// interface's other methods are left nameless.
package mln_sys_dwrite
