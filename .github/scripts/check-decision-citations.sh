#!/usr/bin/env bash
#
# Reads every citation of a decision of this repository and says whether it still points at
# something. Three things go wrong, and all three are silent:
#
#   1. A decision which has no number yet is cited by its number instead of by its file.
#      Then a search for the one spelling misses the citation, and it survives the
#      numbering. Two of them did.
#   2. A pending decision got its number, so its file under DECISIONS.pending is gone, and a
#      citation of that file points at nothing.
#   3. A citation names a number which no entry of DECISIONS.md carries.
#   4. A decision names a Java type of this repository as its proof, and the type is gone.
#      A name in a text does not break the build, so a decision once named a test class
#      which was not on main, and nobody saw it.
#
# The one spelling of a decision which is still waiting for its number is its file, and in
# javadoc that path stands in a {@code} tag. A number in angle brackets is not it: javadoc
# needs the brackets escaped, the escaped form is long, the formatter wraps it over two
# lines, and that is how both of those citations walked past a search.
#
# So this reads the text and not the lines. A comment is wrapped wherever the formatter
# wants, so every line is joined with the ones after it, and a continued line loses its
# leading '*', '//' or '#', before anything is looked for.
#
# It reads the phrase the repository writes, "decision <n> in the repository's DECISIONS.md",
# and nothing else. A citation worded another way is not read at all, which is one more
# reason to keep the phrase. So it ends by saying how many citations it read: a regular
# expression which matches nothing looks exactly like a repository with nothing wrong in it.
#
# The fourth case reads DECISIONS.md and the files in DECISIONS.pending, and nothing else. A
# type is named there in one of three ways: in a {@code} tag, in backticks, or with a member
# after a '#', like Camunda8Drain#awaitEveryModuleQuiet. The type is found when the
# repository holds a file <type>.java, or a .java file which declares it (a nested type has
# no file of its own). What follows the type, a member after '#' or after a '.', cannot be
# proven without a parser. It is not checked, and every such citation says so in a line of
# its own.
#
# A decision also names types of the JDK and of libraries, like Duration or ActivatedJob.
# They are not in the repository and are still cited correctly. So only a name which starts
# with a prefix of the repository's own types is checked, and the next letter after the
# prefix is a capital or a digit: with the prefix Pea, PeaTaskHandler is checked and Peak is
# not, and neither is the prefix alone, which is mostly the name of a product. The repository
# lists its prefixes in the file .github/decision-type-prefixes, one per line, and a '#' starts
# a comment. A line which starts with '!' names one type which has a prefix of this repository
# but lives in another one, and that type is not checked:
#
#   # the prefixes of the types of this repository
#   Camunda8
#   VanillaBp
#   # of the Camunda 8 adapter, which the decisions of this extension name
#   !Camunda8Scoping
#
# A decision which tells the history of a type which is gone on purpose writes its name as
# plain text, without backticks and without a '#', so it is not read as a citation.
#
# Without that file the fourth case is off, and the script says so. A repository switches it
# on with a pull request of its own, so a stale name turns that pull request red and not
# every main at once.
#
# Give it files or directories to look at. Without an argument it reads the whole
# repository. It prints one line per find and ends with 1 when it found something.
#
# Every VanillaBP repository uses this one script, from main. To run it on your machine, stand
# in the repository you want to check:
#
#   script=$(curl -fsSL https://raw.githubusercontent.com/vanillabp/maven-release-parent/main/.github/scripts/check-decision-citations.sh) && bash -c "$script"
#
# --self-test builds a small repository of its own, puts one citation of each kind in it and
# checks that all four are found. Two of them are wrapped over two lines, which is the
# promise worth holding: a search which reads lines finds neither. For the fourth case it
# also checks that a type which exists passes, that a library type is left alone, and that a
# member after '#' is reported as not checked. The self test needs this script as a file, so
# it runs in a checkout of maven-release-parent.

set -uo pipefail

# CDPATH is cleared because cd prints the directory it found through CDPATH, and that
# second line would end up inside the path.
self=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)/$(basename "$0")

# Three citations, each wrapped the way the formatter wraps one, and one which is fine. Then
# the names of types in a decision: one which is gone, one with a file, one which is nested,
# one of a library and one with a member.
self_test() {
    if [ ! -f "$self" ]; then
        echo "The self test needs this script as a file." >&2
        exit 1
    fi
    playground=$(mktemp -d) || exit 1
    trap 'rm -rf "$playground"' EXIT
    cd "$playground" || exit 1
    git init --quiet . || exit 1

    cat > DECISIONS.md <<'MARKDOWN'
### 7. A decision which exists

The proof is `DemoProof`, and {@code DemoInner} inside it.
It once was {@code DemoGone}.
It uses `Duration`, and Demolition is a word.
DemoProof#holds says why.
`Demo` is the product, and `DemoElsewhere` lives in another repository.
MARKDOWN
    mkdir DECISIONS.pending .github
    printf 'A decision which is still waiting.\n' > DECISIONS.pending/42.md
    printf '# the prefix of the types of this repository\nDemo\n!DemoElsewhere\n' \
        > .github/decision-type-prefixes

    cat > DemoProof.java <<'JAVA'
class DemoProof {
    static class DemoInner {}
}
JAVA

    cat > Wrapped.java <<'JAVA'
/**
 * A number instead of the file, and the escaped brackets pushed over the
 * line: see decision &lt;pending:
 * 42&gt; in the repository's DECISIONS.md.
 */
class Wrapped {}
JAVA

    cat > Gone.java <<'JAVA'
/**
 * The right spelling of a decision which has its number by now, so the file is
 * gone: see {@code DECISIONS.pending/99.md} in the repository.
 */
class Gone {}
JAVA

    cat > Unknown.java <<'JAVA'
/**
 * A number no entry carries, and the phrase wrapped: see decision 8 in the
 * repository's DECISIONS.md.
 */
class Unknown {}
JAVA

    cat > Fine.java <<'JAVA'
/**
 * Both citations of this one are right: decision 7 in the repository's
 * DECISIONS.md, and {@code DECISIONS.pending/42.md} for the one still
 * waiting.
 */
class Fine {}
JAVA

    output=$(bash "$self" . 2>&1)
    failures=0
    expect() {
        if grep -q "$1" <<< "$output"; then
            echo "ok: $2"
        else
            echo "FAILED: $2"
            failures=$((failures + 1))
        fi
    }
    expect '^Wrapped\.java:3:' 'the wrong spelling is found although it is wrapped'
    expect '^Gone\.java:3:' 'a citation whose pending file is gone is found'
    expect '^Unknown\.java:2:' 'a number no entry carries is found although the phrase is wrapped'
    expect '^DECISIONS\.md:4: "DemoGone" names a type' 'a type of the repository which is gone is found'
    expect '^DECISIONS\.md:6: "DemoProof#holds".* not checked' 'a member after # is reported as not checked'
    for name in DemoProof DemoInner Duration Demolition Demo DemoElsewhere; do
        if grep -q "^DECISIONS\.md:[0-9]*: \"$name\" names a type" <<< "$output"; then
            echo "FAILED: $name is reported"
            failures=$((failures + 1))
        else
            echo "ok: $name is not reported"
        fi
    done
    if grep -q '^Fine\.java:' <<< "$output"; then
        echo "FAILED: a file whose citations are right is reported"
        failures=$((failures + 1))
    else
        echo "ok: a file whose citations are right is not reported"
    fi

    rm Wrapped.java Gone.java Unknown.java
    sed -i.bak '/DemoGone/d' DECISIONS.md && rm DECISIONS.md.bak
    if bash "$self" . > /dev/null 2>&1; then
        echo "ok: a repository whose citations are all right passes"
    else
        echo "FAILED: a repository whose citations are all right does not pass"
        failures=$((failures + 1))
    fi

    if [ "$failures" -gt 0 ]; then
        echo
        echo "The self test found $failures thing(s) this script no longer does."
        exit 1
    fi
    echo
    echo "Self test passed."
    exit 0
}

if [ "${1:-}" = "--self-test" ]; then
    self_test
fi

cd "$(git rev-parse --show-toplevel)" || exit 1

if [ "$#" -eq 0 ]; then
    set -- .
fi

log="DECISIONS.md"

if [ ! -f "$log" ]; then
    echo "No $log in this repository, nothing to check."
    exit 0
fi

# The numbers DECISIONS.md carries. A heading is "## 7. ..." or "### 7. ...", depending on
# the repository.
numbers=$(grep -E '^#{2,3} [0-9]+\. ' "$log" | sed -E 's/^#+ ([0-9]+)\..*/\1/' | sort -n -u)

# The stories whose decision is still waiting for a number.
waiting=""
if [ -d DECISIONS.pending ]; then
    waiting=$(find DECISIONS.pending -maxdepth 1 -name '*.md' -type f \
        | sed -E 's|.*/([^/]+)\.md$|\1|' | sort -u)
fi

# A citation lives in a source, in a README, in a decision entry or in a workflow, and all
# of those are text. A picture holds none, and neither does anything below target.
#
# A file with the name of this script is left out. The script carries the shapes it looks for,
# as the fixtures of its self test and in the text of its messages, so a copy of it would be
# reported. Older branches still hold such copies.
files=()
while IFS= read -r candidate; do
    [ "${candidate##*/}" = check-decision-citations.sh ] && continue
    grep -qI '' "$candidate" 2>/dev/null && files+=("$candidate")
done < <(find "$@" -type f \
    -not -path '*/.git/*' -not -path '*/target/*' -not -path '*/node_modules/*' \
    | sort)

if [ "${#files[@]}" -eq 0 ]; then
    echo "No text file below: $*"
    exit 0
fi

awk -v numbers="$numbers" -v waiting="$waiting" '
    BEGIN {
        split(numbers, entries, "\n")
        for (i in entries) if (entries[i] != "") known[entries[i]] = 1
        split(waiting, stories, "\n")
        for (i in stories) if (stories[i] != "") pending[stories[i]] = 1

        # A decision which has no number yet, cited by its number. The one spelling names
        # the file, so every appearance of the word next to a number is a find.
        by_number_while_pending = "pending:? ?[0-9]+"
        # The one spelling.
        by_file = "DECISIONS[.]pending/[0-9]+[.]md"
        # A citation of a numbered entry of THIS repository. Another repository keeps a
        # DECISIONS.md of its own, and its numbers are none of our business, so a citation
        # which names that repository is left alone.
        by_number = "decisions? [0-9]+( and [0-9]+)* in (the|this) repository.?s DECISIONS[.]md"
    }

    function strip(line) {
        sub(/^[ \t]*/, "", line)
        sub(/^([*]|\/\/|#|--)+[ \t]*/, "", line)
        sub(/[ \t]*$/, "", line)
        return line
    }

    function line_of(position,   k) {
        for (k = count; k >= 1; k--) if (start[k] <= position) return k
        return 1
    }

    function first_number(hit,   digits) {
        gsub(/[^0-9]+/, " ", hit)
        sub(/^ +/, "", hit)
        sub(/ .*/, "", hit)
        return hit
    }

    # Walks every match of one pattern through the joined text of the file.
    function each(pattern, kind,   rest, base, position, hit, number) {
        rest = joined
        base = 0
        while (match(rest, pattern)) {
            hit = substr(rest, RSTART, RLENGTH)
            position = base + RSTART
            base = base + RSTART + RLENGTH - 1
            rest = substr(rest, RSTART + RLENGTH)
            number = first_number(hit)

            seen_kind[kind]++
            if (kind == "spelling") {
                printf "%s:%d: a decision waiting for its number is cited as \"%s\";" \
                    " the one spelling is the file, DECISIONS.pending/%s.md\n", \
                    name, line_of(position), hit, number
                found = 1
            } else if (kind == "file" && !(number in pending)) {
                printf "%s:%d: \"%s\" points at no file, so this decision has a number by" \
                    " now and the citation has to name it\n", \
                    name, line_of(position), hit
                found = 1
            } else if (kind == "number" && !(number in known)) {
                printf "%s:%d: \"%s\", and DECISIONS.md carries no entry %s\n", \
                    name, line_of(position), hit, number
                found = 1
            }
        }
    }

    function scan() {
        if (count == 0) return
        joined = ""
        for (k = 1; k <= count; k++) {
            start[k] = length(joined) + 1
            joined = joined text[k] " "
        }
        each(by_number_while_pending, "spelling")
        each(by_file, "file")
        each(by_number, "number")
        count = 0
        delete text
        delete start
    }

    FNR == 1 { scan(); name = FILENAME; sub(/^[.]\//, "", name); read_files++ }

    { count = FNR; text[FNR] = strip($0) }

    END {
        scan()
        # on stderr, so that whatever reads the finds reads finds only
        printf "Read %d citation(s) of a numbered entry and %d of one waiting" \
            " for its number, in %d file(s).\n", \
            seen_kind["number"], seen_kind["file"], read_files > "/dev/stderr"
        exit (found ? 1 : 0)
    }
' "${files[@]}"
status=$?

# The fourth case: a type a decision names. It reads only the decisions among the files.
decisions=()
for candidate in "${files[@]}"; do
    case "${candidate#./}" in
        DECISIONS.md | DECISIONS.pending/*.md) decisions+=("$candidate") ;;
    esac
done

prefix_file=.github/decision-type-prefixes
prefixes=""
elsewhere=""
type_status=0
if [ -f "$prefix_file" ]; then
    words=$(sed -e 's/#.*//' "$prefix_file" | tr -s '[:space:]' '\n' | sed -e '/^$/d')
    prefixes=$(sed -e '/^!/d' <<< "$words")
    elsewhere=$(sed -n -e 's/^!//p' <<< "$words")
    # A prefix in lower case matches no type, and the check would pass without reading a thing.
    wrong=$(grep -vE '^!?[A-Z][A-Za-z0-9_]*$' <<< "$words" | tr '\n' ' ')
    if [ -n "$wrong" ]; then
        echo "$prefix_file: these are no starts of the name of a Java type: $wrong"
        prefixes=""
        type_status=1
    fi
fi

if [ "${#decisions[@]}" -eq 0 ] || [ "$type_status" -ne 0 ]; then
    : # no decision among the files, so no type to check
elif [ -z "$prefixes" ]; then
    # on stderr, like every line which is not a find
    echo "No prefix in $prefix_file, so the types the decisions name are not checked." >&2
else
    # The types of the repository: every file name of a .java file, and every type a .java
    # file declares. The whole repository, even when only some files were given.
    sources=()
    while IFS= read -r source; do
        sources+=("$source")
    done < <(find . -type f -name '*.java' \
        -not -path '*/.git/*' -not -path '*/target/*' -not -path '*/node_modules/*')
    types=""
    if [ "${#sources[@]}" -gt 0 ]; then
        types=$({
            for source in "${sources[@]}"; do
                source=${source##*/}
                echo "${source%.java}"
            done
            printf '%s\0' "${sources[@]}" \
                | xargs -0 grep -hoE '(class|interface|enum|record)[[:space:]]+[A-Z][A-Za-z0-9_]*' \
                | awk '{ print $NF }'
        } | sort -u)
    fi

    awk -v prefixes="$prefixes" -v elsewhere="$elsewhere" -v types="$types" '
        BEGIN {
            prefix_count = split(prefixes, prefix, "\n")
            split(elsewhere, others, "\n")
            for (i in others) if (others[i] != "") foreign[others[i]] = 1
            split(types, names, "\n")
            for (i in names) if (names[i] != "") known[names[i]] = 1
        }

        # A type of this repository starts with one of its prefixes, and the next letter is a
        # capital or a digit. The prefix alone is no type, and neither is a type which the
        # repository says lives somewhere else.
        function ours(type,   i, next_letter) {
            if (type in foreign) return 0
            for (i = 1; i <= prefix_count; i++) {
                if (substr(type, 1, length(prefix[i])) != prefix[i]) continue
                next_letter = substr(type, length(prefix[i]) + 1, 1)
                if (next_letter != "" && next_letter ~ /[A-Z0-9]/) return 1
            }
            return 0
        }

        # One citation: a type, maybe a member or a nested type after it, maybe a list of
        # parameters at the end. Anything else, a sentence or a path, is no citation of a type.
        function cite(text,   type, rest) {
            sub(/^[ \t]+/, "", text)
            sub(/[ \t]+$/, "", text)
            sub(/[.]java$/, "", text)
            sub(/[(][^()]*[)]$/, "", text)
            if (text !~ /^[A-Z][A-Za-z0-9_]*([.#][A-Za-z_][A-Za-z0-9_]*)*$/) return
            type = text
            sub(/[.#].*/, "", type)
            if (!ours(type)) return
            cited++
            if (!(type in known)) {
                printf "%s:%d: \"%s\" names a type of this repository, and there is no" \
                    " %s.java and no .java file which declares it\n", name, FNR, type, type
                found = 1
                return
            }
            rest = substr(text, length(type) + 1)
            if (rest != "") {
                # on stderr: it is no find, but it must not go by unseen either
                printf "%s:%d: \"%s\" names %s after the type, and that is not checked." \
                    " Only %s is.\n", name, FNR, text, substr(rest, 2), type > "/dev/stderr"
                unchecked++
            }
        }

        FNR == 1 { name = FILENAME; sub(/^[.]\//, "", name) }

        {
            line = $0
            while (match(line, /[{]@code [^}]*[}]/)) {
                cite(substr(line, RSTART + 7, RLENGTH - 8))
                line = substr(line, 1, RSTART - 1) " " substr(line, RSTART + RLENGTH)
            }
            while (match(line, /`[^`]+`/)) {
                cite(substr(line, RSTART + 1, RLENGTH - 2))
                line = substr(line, 1, RSTART - 1) " " substr(line, RSTART + RLENGTH)
            }
            while (match(line, /[A-Z][A-Za-z0-9_]*([.][A-Za-z_][A-Za-z0-9_]*)*#[A-Za-z_][A-Za-z0-9_]*/)) {
                cite(substr(line, RSTART, RLENGTH))
                line = substr(line, 1, RSTART - 1) " " substr(line, RSTART + RLENGTH)
            }
        }

        END {
            printf "Read %d name(s) of a type of this repository in the decisions, and did not" \
                " check what %d of them name after the type.\n", cited, unchecked > "/dev/stderr"
            exit (found ? 1 : 0)
        }
    ' "${decisions[@]}"
    type_status=$?
fi

if [ "$status" -eq 0 ] && [ "$type_status" -eq 0 ]; then
    echo "Every citation of a decision points at something which exists."
    exit 0
fi

if [ "$status" -ne 0 ]; then
    cat <<'EOF'

A citation of a decision which is still waiting for its number names its file, and nothing
else: DECISIONS.pending/<story>.md, in javadoc inside a {@code} tag. When the decision gets
its number, one search over the repository finds every citation of it.
EOF
fi

if [ "$type_status" -ne 0 ]; then
    cat <<EOF

A decision names a type of this repository which is gone. Name the type which holds the
proof today. If the decision tells the history of a type which is gone on purpose, write its
name as plain text, without backticks and without a '#'. If the type lives in another
repository, add a line '!<type>' to $prefix_file.
EOF
fi

exit 1
