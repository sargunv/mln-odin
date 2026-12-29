#!/bin/sh
# Downloads the UCD files that tools/unicode_tables reads into <ucd dir>, one
# directory per Unicode version. `build.sh gen` runs it when its own directory
# lacks one of them.
#
#	fetch_ucd.sh <ucd dir>
set -eu
[ $# -eq 1 ] || {
	echo "usage: fetch_ucd.sh <ucd dir>" >&2
	exit 2
}
# fetch <ucd dir> <version> <subdirectory of ucd/, or ""> <names>
fetch() {
	curl -fsSL --fail-early --remove-on-error --create-dirs --output-dir "$1/$2${3:+/$3}" \
		--remote-name-all "https://www.unicode.org/Public/$2/ucd/${3:+$3/}{$4}.txt"
}
# unicode-bidi 0.3.18's and the engine's tables.
fetch "$1" 16.0.0 "" ArabicShaping,UnicodeData,BidiMirroring,BidiBrackets,ReadMe
# regex-syntax 0.8.12's (ucd-generate 0.3.1 at Unicode 16.0.0).
fetch "$1" 16.0.0 "" DerivedAge,CaseFolding,PropList,DerivedCoreProperties,PropertyAliases,PropertyValueAliases,Scripts,ScriptExtensions
fetch "$1" 16.0.0 emoji emoji-data
fetch "$1" 16.0.0 auxiliary GraphemeBreakProperty,WordBreakProperty,SentenceBreakProperty
# unicode-linebreak 0.1.5's.
fetch "$1" 15.0.0 "" LineBreak,ReadMe
# support's.
fetch "$1" 17.0.0 "" UnicodeData,DerivedCoreProperties,PropList,SpecialCasing,ReadMe
# unicode-properties 0.1.5's.
fetch "$1" 18.0.0 "" UnicodeData,ReadMe
# unicode-segmentation 1.14.0's.
fetch "$1" 18.0.0 "" DerivedCoreProperties
fetch "$1" 18.0.0 auxiliary GraphemeBreakProperty
fetch "$1" 18.0.0 emoji emoji-data
