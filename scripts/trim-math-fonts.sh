#!/bin/sh
set -eu

test -f "$REDE_MATH_FONTS_DIR/latinmodern-math.otf"
test -f "$REDE_MATH_FONTS_DIR/latinmodern-math.plist"

while IFS= read -r file; do
    /bin/rm -f "$file"
done < "$SCRIPT_OUTPUT_FILE_LIST_0"
