#!/bin/sh
# Copies the files of mln-rs that this tree reads, those that upstream/ has now,
# from a checkout of mln-rs, as they are at a commit.
#
#	sync_upstream.sh <mln-rs checkout> <commit> [<path in mln-rs>...]
#
# The paths, files or directories, are copied too. It also writes
# upstream/files.txt, the paths of all of mln-rs's files, which the linter checks
# rust_files.tsv against, and the commit in upstream/README.md. It names the
# files that the commit doesn't have, and leaves them for you to delete. Then run
# `mise run gen` and `mise run gate`.
set -eu
[ $# -ge 2 ] || {
	sed -n '2,/^set -eu/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//' >&2
	exit 2
}
checkout=$1
commit=$(git -C "$checkout" rev-parse --verify "$2^{commit}")
shift 2
root=$(cd "$(dirname "$0")/.." && pwd)
upstream=$root/upstream
STYLE_SPEC=.config/mise/tasks/deps/style-spec

T=$(mktemp -d "${TMPDIR:-/tmp}/mln-odin-sync.XXXXXX")
trap 'rm -rf "$T"' EXIT
trap 'exit 130' INT TERM
mkdir "$T/tree"
git -C "$checkout" archive "$commit" | tar -x -C "$T/tree"

{
	# Those of git, which ignores the style spec's tests, that mln-rs doesn't have either.
	git -C "$root" -c core.quotePath=false ls-files --cached --others --exclude-standard upstream | sed 's#^upstream/##' |
		grep -vx -e README.md -e files.txt
	for path in "$@"; do
		[ -e "$T/tree/$path" ] || echo "$path"
		(cd "$T/tree" && find "$path" -type f 2>/dev/null) || true
	done
} | LC_ALL=C sort -u >"$T/paths"
copied=0 missing=0
while IFS= read -r path; do
	if [ ! -f "$T/tree/$path" ]; then
		echo "not in mln-rs at $commit: $path" >&2
		missing=$((missing + 1))
		continue
	fi
	cmp -s "$T/tree/$path" "$upstream/$path" && continue
	mkdir -p "$(dirname "$upstream/$path")"
	cp "$T/tree/$path" "$upstream/$path"
	echo "copied: $path"
	copied=$((copied + 1))
done <"$T/paths"

git -C "$checkout" ls-tree -r --name-only -z "$commit" | tr '\0' '\n' >"$upstream/files.txt"
sed -E "s/[0-9a-f]{40}/$commit/g" "$upstream/README.md" >"$T/README.md"
cat "$T/README.md" >"$upstream/README.md"
echo "$(wc -l <"$T/paths" | tr -d ' ') files, $copied of them changed, $missing gone"

pin() { sed -n 's/^commit=//p' "$1"; }
if [ "$(pin "$T/tree/$STYLE_SPEC")" != "$(pin "$root/$STYLE_SPEC")" ]; then
	echo "mln-rs pins the style spec's commit $(pin "$T/tree/$STYLE_SPEC"): set it in $STYLE_SPEC" >&2
fi
[ "$missing" = 0 ]
