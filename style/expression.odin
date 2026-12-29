package mln_style

// Style expressions: their types and values, parsing, and evaluation.
//
// A parsed expression is an `Expr`, a closed tree whose nodes the parser
// has type-checked, so that it evaluates typed. The expression forms (`let`,
// `match`, `interpolate` and the others that parse their own arguments) are
// a closed set of nodes, one file each, `expression_forms_*.odin`; every
// other operator is a function, which parsing resolves by name against a
// `Functions` value (see `expression_functions.odin`). The files of the forms
// `type`, `match`, `let` and `in` are named `type_`, `match_`, `let_` and `in_`.
