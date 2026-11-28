#!/bin/sh
# Fail if any symbol name we intend to export (Swift @_silgen_name, C SWIFT_NAME,
# or an alias target in src/aliases.txt) is missing from the built dylib.
# Catches e.g. @_silgen_name on initializers, which Swift silently ignores.
dylib=$1
exports=$(mktemp)
llvm-nm -gU "$dylib" | awk '{print $3}' | sort -u > "$exports"
expected=$( {
    grep -ho '@_silgen_name("[^"]*")' src/*.swift | sed 's/@_silgen_name("\(.*\)")/_\1/'
    grep -ho 'SWIFT_NAME("[^"]*")' src/*.c | sed 's/SWIFT_NAME("\(.*\)")/_\1/'
    awk 'NF == 2 { print $2 }' src/aliases.txt
} | sort -u )
missing=$(printf '%s\n' "$expected" | comm -23 - "$exports")
rm -f "$exports"
if [ -n "$missing" ]; then
    echo "error: intended exports missing from $dylib:" >&2
    printf '  %s\n' $missing >&2
    exit 1
fi
echo "check_exports: all $(printf '%s\n' "$expected" | wc -l) intended exports present"
