#!/usr/bin/env bash
#
# Finds a README.md with four or more sections and no table of contents. A reader who opens a
# long README sees the first screen and nothing of what follows. A small table of contents at
# the top shows what is in it and where the part starts that the reader needs.
#
# A section is a line which starts with '## '. A line inside a fenced code block (``` or ~~~)
# is not a heading, because a README often shows Markdown or a shell comment there. The
# headings below '##' do not count and do not go into the table of contents.
#
# A table of contents is a numbered list of links to the sections of the same file, before the
# first '##' heading. Its first entry starts the line with '1. [' and links to an anchor of the
# file, like this, with one short sentence under each heading:
#
#   1. [Configure the adapters](#configure-the-adapters)<br>
#      Each BPMS you use gets a section below `vanillabp.adapters`.
#
# The check does not compare the entries with the headings. It only finds the README which has
# none at all.
#
# Give it files or directories to look at. Without an argument it reads the whole
# repository. It skips node_modules, target and .git. It prints one line per find and ends
# with 1 when it found something.
#
# Every VanillaBP repository uses this one script, from main. To run it on your machine, stand
# in the repository you want to check:
#
#   script=$(curl -fsSL https://raw.githubusercontent.com/vanillabp/maven-release-parent/main/.github/scripts/check-readme-toc.sh) && bash -c "$script"

set -uo pipefail

# the number of sections from which a README needs a table of contents
limit=4
skill='https://github.com/vanillabp/development-workspace/blob/main/.claude/skills/vanillabp-docs-and-wikis/SKILL.md#1-how-a-wiki-page-is-built'

if [ "$#" -eq 0 ]; then
    cd "$(git rev-parse --show-toplevel)" || exit 1
    set -- .
fi

mapfile -t files < <(find "$@" \( -name node_modules -o -name target -o -name .git \) -prune \
    -o -name README.md -type f -print | sort)

if [ "${#files[@]}" -eq 0 ]; then
    echo "No README.md below: $*"
    exit 0
fi

awk -v limit="$limit" -v skill="$skill" '
    function report() {
        if (sections >= limit && !toc) {
            printf "%s: %d sections (\"## \" headings) and no table of contents before the first one.\n", file, sections
            found = 1
        }
    }

    FNR == 1 {
        if (NR > 1) report()
        file = FILENAME
        sub(/^\.\//, "", file)
        sections = 0; toc = 0; fence = ""
    }

    # A fence closes with the kind of fence it opened with, so a ~~~ block may show ```.
    # " ? ? ?" and not " {0,3}": mawk, the awk of Ubuntu, knows no counted repeat.
    fence == "" && /^ ? ? ?```/ { fence = "backticks"; next }
    fence == "" && /^ ? ? ?~~~/ { fence = "tildes"; next }
    fence == "backticks" { if (/^ ? ? ?```/) fence = ""; next }
    fence == "tildes" { if (/^ ? ? ?~~~/) fence = ""; next }

    /^## / { sections++; next }

    sections == 0 && /^1\. \[[^]]+\]\(#[^)]+\)/ { toc = 1 }

    END {
        if (NR > 0) report()
        if (found) {
            print ""
            print "A README with " limit " or more sections starts with a table of contents: a numbered list"
            print "before the first \"## \" heading, one entry per section, each with a link to the section"
            print "and one short sentence:"
            print ""
            print "  1. [Configure the adapters](#configure-the-adapters)<br>"
            print "     Each BPMS you use gets a section below `vanillabp.adapters`."
            print ""
            print "The anchor is the heading as GitHub makes it: lower case, spaces as \"-\", most other"
            print "signs left out. See " skill
        }
        exit (found ? 1 : 0)
    }
' "${files[@]}"
status=$?

if [ "$status" -eq 0 ]; then
    echo "Every README.md with $limit or more sections has a table of contents (${#files[@]} read)."
fi

exit $status
