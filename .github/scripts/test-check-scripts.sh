#!/usr/bin/env bash
#
# Runs the check scripts in small repositories of its own and says whether each of them still
# finds what it looks for, and lets pass what is right.
#
# The scripts run as text, the way a developer runs them ('bash -c "$script"'), and as a file,
# the way a workflow runs them.

set -uo pipefail

scripts=$(CDPATH='' cd -- "$(dirname "$0")" && pwd)
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
failures=0

# $1 = what is tested, $2 = expected exit code, $3 = text the output must hold, $4... = command
expect() {
    what=$1 code=$2 text=$3
    shift 3
    output=$("$@" 2>&1)
    actual=$?
    if [ "$actual" -eq "$code" ] && grep -qF -- "$text" <<< "$output"; then
        echo "ok: $what"
    else
        echo "FAILED: $what (exit code $actual instead of $code)"
        printf '%s\n' "$output" | sed 's/^/    /'
        failures=$((failures + 1))
    fi
}

as_text() {
    bash -c "$(cat "$scripts/$1")"
}

# a git command which needs no configuration of the machine
commit() {
    git add --all &&
        git -c user.name=test -c user.email=test@example.org commit --quiet -m "$1"
}

# --- check-orphaned-javadoc.sh
mkdir "$work/javadoc" && cd "$work/javadoc" && git init --quiet . || exit 1
printf '/** One. */\nclass Fine {}\n' > Fine.java
expect 'a javadoc block in front of code passes' 0 'No javadoc block' \
    bash "$scripts/check-orphaned-javadoc.sh"
printf '/**\n * Lost.\n */\n\n/** One. */\nclass Bad {}\n' > Bad.java
expect 'a dropped javadoc block is found' 1 'Bad.java:1:' \
    bash "$scripts/check-orphaned-javadoc.sh"
mkdir deep && cd ./deep || exit 1
expect 'the javadoc check reads the whole repository from a directory below it' 1 'Bad.java:1:' \
    as_text check-orphaned-javadoc.sh

# --- check-decision-citations.sh
expect 'the citation check finds each kind of wrong citation' 0 'Self test passed.' \
    bash "$scripts/check-decision-citations.sh" --self-test
mkdir "$work/citations" && cd "$work/citations" && git init --quiet . || exit 1
printf '### 1. A decision\n' > DECISIONS.md
mkdir bin && cp "$scripts/check-decision-citations.sh" bin/
expect 'an old copy of the script is not reported' 0 'Every citation' \
    as_text check-decision-citations.sh
# the number is not written out, because this very file is read by the check as well
printf "// see decision %s in the repository's DECISIONS.md\n" 9 > Bad.java
expect 'a wrong citation is found when the script runs as text' 1 'Bad.java:1:' \
    as_text check-decision-citations.sh
rm Bad.java

# the names of types in a decision
cat > DECISIONS.md <<'MARKDOWN'
### 1. A decision

Proof: `DemoProof`, `Duration` and DemoProof#holds.
MARKDOWN
printf 'class DemoProof {}\n' > DemoProof.java
expect 'without a file of prefixes the types are not checked, and it says so' 0 \
    'No prefix in .github/decision-type-prefixes' as_text check-decision-citations.sh
mkdir .github && printf 'Demo\n' > .github/decision-type-prefixes
expect 'a type of the repository which exists passes' 0 'Every citation' \
    as_text check-decision-citations.sh
expect 'a member after # is reported as not checked' 0 \
    'DECISIONS.md:3: "DemoProof#holds" names holds after the type, and that is not checked' \
    as_text check-decision-citations.sh
cat >> DECISIONS.md <<'MARKDOWN'
It once was {@code DemoGone}, and it uses `Duration`.
MARKDOWN
expect 'a type of the repository which is gone is found' 1 'DECISIONS.md:4: "DemoGone" names a type' \
    as_text check-decision-citations.sh
output=$(as_text check-decision-citations.sh 2>&1)
if grep -q '"Duration" names a type' <<< "$output"; then
    echo "FAILED: a library type is reported"
    failures=$((failures + 1))
else
    echo "ok: a library type is left alone"
fi
printf 'camunda8\n' > .github/decision-type-prefixes
expect 'a prefix which no type name can start with is found' 1 'no starts of the name' \
    as_text check-decision-citations.sh

# --- check-readme-toc.sh
mkdir "$work/toc" && cd "$work/toc" && git init --quiet . || exit 1
printf 'Intro.\n\n## One\n\n## Two\n\n## Three\n' > README.md
expect 'a README with three sections passes' 0 'has a table of contents (1 read)' \
    as_text check-readme-toc.sh
mkdir module && printf 'Intro.\n\n## One\n\n## Two\n\n## Three\n\n## Four\n' > module/README.md
expect 'a README with four sections and no table of contents is found' 1 \
    'module/README.md: 4 sections' as_text check-readme-toc.sh
cat > module/README.md <<'MARKDOWN'
Intro.

1. [One](#one)<br>
   The first.
2. [Two](#two)<br>
   The second.

## One

## Two

## Three

## Four
MARKDOWN
expect 'a README with four sections and a table of contents passes' 0 'has a table of contents (2 read)' \
    bash "$scripts/check-readme-toc.sh"
cat > module/README.md <<'MARKDOWN'
Intro.

## One

```markdown
## Not a section
```

~~~text
```
## Not a section either
~~~

## Two

## Three
MARKDOWN
expect 'headings in fenced code blocks do not count' 0 'has a table of contents' \
    as_text check-readme-toc.sh
mkdir -p node_modules/lib target
printf '## One\n\n## Two\n\n## Three\n\n## Four\n' > node_modules/lib/README.md
cp node_modules/lib/README.md target/README.md
expect 'node_modules and target are skipped' 0 'has a table of contents (2 read)' \
    as_text check-readme-toc.sh
printf '## One\n\n## Two\n\n## Three\n\n## Four\n\n1. [One](#one)\n' > module/README.md
expect 'a list after the first section is no table of contents' 1 'module/README.md: 4 sections' \
    as_text check-readme-toc.sh

# --- check-decision-numbers.sh, against an origin in a directory and without a pull request
mkdir "$work/fake-gh" && printf '#!/bin/sh\nexit 0\n' > "$work/fake-gh/gh"
chmod +x "$work/fake-gh/gh"
export PATH="$work/fake-gh:$PATH"
git init --quiet --bare "$work/origin.git"
git init --quiet -b main "$work/numbers" && cd "$work/numbers" || exit 1
git remote add origin "$work/origin.git"
printf '### 1. The first\n' > DECISIONS.md
commit first && git push --quiet origin main || exit 1
git switch --quiet -c change
printf '### 1. The first\n\n### 2. Mine\n' > DECISIONS.md
commit mine || exit 1
expect 'a free decision number passes' 0 'No collision.' as_text check-decision-numbers.sh
git switch --quiet main
printf '### 1. The first\n\n### 2. Theirs\n' > DECISIONS.md
commit theirs && git push --quiet origin main || exit 1
git switch --quiet change
expect 'a decision number which main took is found' 1 'COLLISION: decision 2' \
    bash "$scripts/check-decision-numbers.sh"

if [ "$failures" -gt 0 ]; then
    echo "$failures test(s) failed."
    exit 1
fi
echo "All tests passed."
