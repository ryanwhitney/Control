#!/bin/bash
#
# Regenerates Control/Resources/Licenses.txt, the text behind Support > Licenses,
# from the Swift packages pinned in Package.resolved. Run it after adding,
# removing, or updating a package.
#
# Usage: Scripts/update-licenses.sh [path to SourcePackages/checkouts]
#
# Output format, which LicensesView parses: paragraphs separated by blank lines;
# a paragraph starting with "# " is a heading.

set -euo pipefail
cd "$(dirname "$0")/.."

resolved="Control.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
output="Control/Resources/Licenses.txt"

checkouts="${1:-}"
if [ -z "$checkouts" ]; then
    build_dir=$(xcodebuild -project Control.xcodeproj -scheme Control -showBuildSettings 2>/dev/null \
        | sed -n 's/^ *BUILD_DIR = //p' | head -1)
    checkouts="$build_dir/../../SourcePackages/checkouts"
fi
if [ ! -d "$checkouts" ]; then
    echo "error: no package checkouts at $checkouts (open the project in Xcode to resolve packages, or pass the path)" >&2
    exit 1
fi

# License files are hard-wrapped at 80 columns, which reads badly on a phone.
# Rejoin prose paragraphs into single lines; leave lists and one-liners as lines.
reflow() {
    sed 's/[[:space:]]*$//' | awk '
        BEGIN { RS = ""; FS = "\n" }
        {
            keep = (NF == 1); count = 0; indent = 1000
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^[ \t]*[-=]+$/) continue      # rules and title underlines
                if ($i ~ /^[ \t]*\*/) keep = 1
                match($i, /^[ \t]*/)
                if (RLENGTH < indent) indent = RLENGTH
                lines[++count] = $i
            }
            if (count == 0) next
            for (i = 1; i <= count; i++) {
                if (keep) {
                    print substr(lines[i], indent + 1)
                } else {
                    sub(/^[ \t]+/, "", lines[i])
                    printf "%s%s", (i > 1 ? " " : ""), lines[i]
                }
            }
            if (!keep) print ""
            print ""
        }'
}

apache_terms() { sed -n '1,/END OF TERMS AND CONDITIONS/p' "$1"; }
normalized() { tr -s '[:space:]' ' '; }
is_apache() { grep -q 'Apache License' "$1" && grep -q 'Version 2.0, January 2004' "$1"; }

tmp=$(mktemp)
trap '/bin/rm -f "$tmp"' EXIT

apache_source=""

{
    echo "# Control"
    echo
    echo "Copyright 2025 Ryan Whitney"
    echo "https://github.com/ryanwhitney/Control"
    if is_apache LICENSE; then
        echo "Apache License 2.0"
        echo
        apache_source="LICENSE"
    else
        echo
        reflow < LICENSE
    fi
    echo "Control includes the open source software listed below."
    echo

    i=0
    while identity=$(plutil -extract "pins.$i.identity" raw -o - "$resolved" 2>/dev/null); do
        location=$(plutil -extract "pins.$i.location" raw -o - "$resolved")
        revision=$(plutil -extract "pins.$i.state.revision" raw -o - "$resolved")
        version=$(plutil -extract "pins.$i.state.version" raw -o - "$resolved" 2>/dev/null || echo "")
        i=$((i + 1))

        # Ryan's own packages need no notice in his own app.
        case "$location" in https://github.com/ryanwhitney/*) continue ;; esac

        name=$(basename "${location%.git}")
        dir="$checkouts/$name"
        if [ ! -d "$dir" ]; then
            echo "error: $identity is not checked out at $dir" >&2; exit 1
        fi
        if [ "$(git -C "$dir" rev-parse HEAD)" != "$revision" ]; then
            echo "error: $dir is not at the revision pinned in Package.resolved" >&2; exit 1
        fi
        license=$(find "$dir" -maxdepth 1 -type f \( -iname 'LICENSE*' -o -iname 'COPYING*' \) | head -1)
        if [ -z "$license" ]; then
            echo "error: no license file found for $identity" >&2; exit 1
        fi
        # This exception waives attribution for code compiled into a binary.
        if grep -q 'Runtime Library Exception' "$license"; then continue; fi

        echo "# $name${version:+ $version}"
        echo
        echo "${location%.git}"
        if is_apache "$license"; then
            if [ -z "$apache_source" ]; then
                apache_source="$license"
            elif [ "$(apache_terms "$license" | normalized)" != "$(apache_terms "$apache_source" | normalized)" ]; then
                echo "error: $license differs from the Apache 2.0 text in $apache_source" >&2; exit 1
            fi
            echo "Apache License 2.0"
            echo
        else
            echo
            reflow < "$license"
        fi

        notice=$(find "$dir" -maxdepth 1 -type f -iname 'NOTICE*' | head -1)
        if [ -n "$notice" ]; then
            reflow < "$notice"
        fi
    done

    if [ -n "$apache_source" ]; then
        echo "# Apache License 2.0"
        echo
        apache_terms "$apache_source" | reflow
    fi
} > "$tmp"

# Drop the trailing blank line so the file ends with a single newline.
printf '%s\n' "$(cat "$tmp")" > "$output"
echo "Wrote $output ($(grep -c '^# ' "$output") sections)"
