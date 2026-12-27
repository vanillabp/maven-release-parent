#!/usr/bin/env bash
# Versions in a release build. A release works on a release branch, and main keeps its
# SNAPSHOT dependencies on the other VanillaBP repositories until those are on Maven
# Central. This script is how the release branch gets the released versions instead. It is
# no tool of the release train alone: a single release uses it as well. See the README of
# maven-release-parent.
#
# The release workflows of the other repositories download this file from main, also those of
# older branches. So what works today has to keep working: do not rename or remove a command,
# and make a new argument optional. See the README, section "Versions in a release".
#
#   release-versions.sh commit-is-green [--without <workflow file>]... <workflow file>...
#       In a release build, as the first step after the checkout. Stops unless the commit of
#       the release, GITHUB_SHA, has passed all tests. Each file named is a workflow which
#       runs all tests of the repository, and a green run of one of them is enough. Name the
#       one which a person can start without publishing anything first, because the message
#       about a missing run tells to start that one. Runs of pull requests are no proof, for
#       they tested the merge with another branch. Beyond that no workflow run, commit status
#       or check of another app may be red or running on the commit. Runs of the release
#       workflow itself do not count. A run started by a schedule or by hand does not count
#       either when a later one of the same workflow has passed. Neither do the runs of a
#       file behind --without, for example chain-check.yaml. The commit may be on any branch,
#       so a hotfix is released the same way. When GitHub does not answer, the release stops
#       as well. Needs GH_TOKEN with 'actions: read', 'checks: read' and 'statuses: read'.
#   release-versions.sh raise [<train>]
#       In a release build, after the own version is set and after
#       'release-train.sh prepare', before the build. In every pom.xml of the repository, a
#       version 'x-SNAPSHOT' of an artifact of a group 'io.vanillabp*' which this repository
#       does not build becomes 'x'. That works for a literal version and for a property
#       like 'adapter-platform.version'. 'x' is taken when the bundles of the train hold it
#       or when Maven Central has it. If one artifact has neither, nothing is changed, and
#       the message names the artifact and the repository which has to be released first.
#       The changed versions are printed and written to $RUNNER_TEMP/raised-versions.txt
#       for the release commit.
#   release-versions.sh unpublished <version>...
#       In a release build, before anything leaves the build. Stops if Maven Central has
#       one of the given versions of an artifact this repository builds. Below that line a
#       release may move its tag and replace its release branch, because nothing of that
#       version can be used by anybody yet.
#   release-versions.sh no-snapshots [<directory>]
#       In a release build, after 'raise', before the build. Stops if a pom.xml of the
#       repository still names a SNAPSHOT. 'raise' changes those of io.vanillabp* only, so
#       this is the step which finds a SNAPSHOT of anybody else, for example of a library
#       which is not on Maven Central yet. A property which holds the version of the
#       repository itself, like 'revision', is left out, because the build overrides it.
#       With a directory it reads every *.pom below it instead, which is what
#       release-train.yaml does with the merged bundle before the upload.
#   release-versions.sh stale-releases [<train> [<repository>...]]
#       In a release build, after 'raise'. Finds a released version 'x' of an artifact of a
#       group 'io.vanillabp*' which this repository does not build, in a literal version or
#       in a property, and asks the repository which builds it whether its default branch
#       has commits after the tag 'x'. Such a reference is an error when that repository is
#       part of the train and the train does not release 'x' itself: the train ships the
#       newer version, and this repository would ship against the older one. Otherwise it is
#       listed with the number of newer commits and passes. The comment
#       '<!-- stale-release: accepted, <reason> -->' right before the property or the
#       version, or behind it on the same line, accepts a reference: it is listed and never
#       an error. SNAPSHOTs are left to 'raise' and 'no-snapshots'. The repositories of the
#       train are the ones with a bundle in it, and the ones named after the train, which
#       have none yet. release-train.yaml does the latter through 'release-train.sh
#       stale-releases' before the releases are built. The repositories are read with git
#       over https, which needs no token for a public repository and changes nothing.
#
# A profile which sets 'camunda8.line.preview' to true is not read. It is the line of a Camunda
# minor which is not released yet. That line is never released itself, and it names the SNAPSHOT
# of an adapter which is never released either.
#
# The bundles of a train are the ones 'release-train.sh prepare' downloaded to
# $RUNNER_TEMP/release-train-work. They are read there and not in ~/.m2/repository, because
# the local repository may come from the cache of an older run and hold a build which is
# not part of this train.
#
# Environment, for tests: CENTRAL_URL (default https://repo1.maven.org/maven2),
# SNAPSHOTS_URL (default https://central.sonatype.com/repository/maven-snapshots),
# RELEASE_TRAIN_WORK (default $RUNNER_TEMP/release-train-work), GITHUB_API_URL (default
# https://api.github.com), GITHUB_SERVER_URL (default https://github.com), where the
# repositories are cloned from.
set -euo pipefail

command=${1:-}
shift || true
case "$command" in
  commit-is-green) ;;
  raise) [ $# -le 1 ] || { echo "::error::usage: release-versions.sh raise [<train>]" >&2; exit 1; } ;;
  unpublished) [ $# -ge 1 ] || { echo "::error::usage: release-versions.sh unpublished <version>..." >&2; exit 1; } ;;
  no-snapshots) [ $# -le 1 ] || { echo "::error::usage: release-versions.sh no-snapshots [<directory>]" >&2; exit 1; } ;;
  stale-releases) ;;
  *) echo "::error::usage: release-versions.sh commit-is-green|raise|unpublished|no-snapshots|stale-releases ..." >&2; exit 1 ;;
esac

exec python3 -I - "$command" "$@" <<'PYTHON'
import glob
import http.client
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

GROUP = "io.vanillabp"
SUFFIX = "-SNAPSHOT"
CENTRAL = os.environ.get("CENTRAL_URL", "https://repo1.maven.org/maven2").rstrip("/")
SNAPSHOTS = os.environ.get(
    "SNAPSHOTS_URL", "https://central.sonatype.com/repository/maven-snapshots").rstrip("/")
TEMP = os.environ.get("RUNNER_TEMP", "/tmp")
WORK = os.environ.get("RELEASE_TRAIN_WORK", os.path.join(TEMP, "release-train-work"))
PROPERTY_ONLY = re.compile(r"\$\{([^}]+)\}")


def fail(message):
    print(f"::error::{message}", file=sys.stderr)
    sys.exit(1)


def local(tag):
    return tag.rsplit("}", 1)[-1] if isinstance(tag, str) else ""


def text(element):
    return (element.text or "").strip() if element is not None else ""


def pom_files():
    """Every pom.xml of the repository, as the SNAPSHOT check of the workflows sees them."""
    found = []
    for directory, subdirectories, files in os.walk("."):
        subdirectories[:] = sorted(
            d for d in subdirectories if d not in (".git", "target", "node_modules", "src"))
        if "pom.xml" in files:
            found.append(os.path.join(directory, "pom.xml")[2:])
    return sorted(found)


class Pom:
    def __init__(self, path, comments=False):
        self.path = path
        try:
            parser = ET.XMLParser(target=ET.TreeBuilder(insert_comments=True)) if comments else None
            self.root = ET.parse(path, parser).getroot()
        except ET.ParseError as error:
            fail(f"{path} is no valid XML: {error}")
        self.leave_out_the_preview_line()
        children = {local(c.tag): c for c in self.root}
        parent = {local(c.tag): text(c) for c in children.get("parent", [])}
        self.group = text(children.get("groupId")) or parent.get("groupId", "")
        self.artifact = text(children.get("artifactId"))

    def leave_out_the_preview_line(self):
        """A profile which sets 'camunda8.line.preview' to true builds against a pre-release
        of the next Camunda minor. That line is never released and always names SNAPSHOTs, so
        nothing in its profile says anything about a release of the other lines."""
        for profiles in [element for element in self.root if local(element.tag) == "profiles"]:
            for profile in list(profiles):
                if any(local(value.tag) == "camunda8.line.preview" and text(value) == "true"
                       for section in profile if local(section.tag) == "properties" for value in section):
                    profiles.remove(profile)

    def group_of(self, value):
        if value in ("${project.groupId}", "${pom.groupId}", "${groupId}"):
            return self.group
        return value

    def references(self):
        """(groupId, artifactId, version) of everything which names a version: dependency,
        parent, plugin, extension, annotation processor path and the like."""
        for element in self.root.iter():
            if element is self.root:
                continue
            children = {}
            for child in element:
                children.setdefault(local(child.tag), child)
            if "artifactId" not in children or "version" not in children:
                continue
            group = self.group_of(text(children.get("groupId")))
            yield group, text(children["artifactId"]), text(children["version"])

    def properties(self):
        for element in self.root.iter():
            if local(element.tag) == "properties":
                for child in element:
                    if isinstance(child.tag, str):
                        yield local(child.tag), text(child)


def analyse(poms, wanted=None):
    """What has to change: properties and literal versions which hold a SNAPSHOT of an
    io.vanillabp* artifact this repository does not build. With another test for the
    version it finds other versions the same way."""
    own = {(p.group, p.artifact) for p in poms}
    definitions = {}
    for pom in poms:
        for name, value in pom.properties():
            definitions.setdefault(name, []).append((pom, value))
    users = {}  # property -> artifacts whose version it decides
    literals = []  # (pom, group, artifact, version)
    for pom in poms:
        for group, artifact, version in pom.references():
            if not group.startswith(GROUP) or (group, artifact) in own:
                continue
            match = PROPERTY_ONLY.fullmatch(version)
            if match:
                users.setdefault(match.group(1), set()).add((group, artifact))
            elif wanted(version) if wanted else version.endswith(SUFFIX):
                literals.append((pom, group, artifact, version))
    # a property may stand for another one, e.g. a line property of a Camunda 8 line
    changed = True
    while changed:
        changed = False
        for name, artifacts in list(users.items()):
            for _, value in definitions.get(name, []):
                for inner in PROPERTY_ONLY.findall(value):
                    known = users.setdefault(inner, set())
                    if not artifacts <= known:
                        known |= artifacts
                        changed = True
    properties = []  # (pom, name, version, artifacts)
    for name, artifacts in sorted(users.items()):
        for pom, value in definitions.get(name, []):
            if wanted(value) if wanted else value.endswith(SUFFIX) and "${" not in value:
                properties.append((pom, name, value, sorted(artifacts)))
    return properties, literals


def path_of(group, artifact, version, extension="pom"):
    return f"{group.replace('.', '/')}/{artifact}/{version}/{artifact}-{version}.{extension}"


def request(url, method="HEAD", tolerant=False):
    """The body of the answer, b'' for HEAD, or None if the server does not have it. A
    server which cannot answer stops the script, unless the question is a tolerant one."""
    for attempt in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, method=method), timeout=30) as answer:
                return answer.read() if method == "GET" else b""
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            problem = f"HTTP {error.code}"
        except (urllib.error.URLError, TimeoutError) as error:
            problem = str(error)
        time.sleep(2 ** attempt)
    if tolerant:
        return None
    fail(f"Cannot ask {url}: {problem}")


def bundles():
    """Path in a bundle -> the slot whose bundle holds it."""
    content = {}
    for bundle in sorted(glob.glob(os.path.join(WORK, "*", "central-bundle.zip"))):
        slot = os.path.basename(os.path.dirname(bundle))
        with zipfile.ZipFile(bundle) as archive:
            for entry in archive.namelist():
                content.setdefault(entry, slot)
    return content


def repository_of(group, artifact, snapshot):
    """The GitHub repository which builds an artifact, read from the <scm> of its snapshot
    POM or of the parents in the same repository. None if that cannot be found."""
    for _ in range(5):
        directory = f"{SNAPSHOTS}/{group.replace('.', '/')}/{artifact}/{snapshot}"
        metadata = request(f"{directory}/maven-metadata.xml", "GET", tolerant=True)
        if metadata is None:
            return None
        values = re.findall(
            rb"<extension>pom</extension>\s*<value>([^<]+)</value>", metadata)
        if not values:
            return None
        pom = request(f"{directory}/{artifact}-{values[0].decode()}.pom", "GET", tolerant=True)
        if pom is None:
            return None
        found = re.search(rb"github\.com[/:]([\w.-]+/[\w.-]+?)(?:\.git)?[/<]", pom.split(b"<scm>", 1)[-1]) \
            if b"<scm>" in pom else None
        if found:
            return found.group(1).decode()
        parent = re.search(rb"<parent>(.*?)</parent>", pom, re.S)
        if not parent:
            return None
        coordinates = {k.decode(): v.decode() for k, v in
                       re.findall(rb"<(groupId|artifactId|version)>\s*([^<\s]+)\s*</", parent.group(1))}
        if not coordinates.get("version", "").endswith(SUFFIX):
            return None  # release-parent, which is not where the artifact is built
        group, artifact, snapshot = coordinates["groupId"], coordinates["artifactId"], coordinates["version"]
    return None


def replace_property(content, name, old, new):
    pattern = re.compile(r"(<" + re.escape(name) + r">\s*)" + re.escape(old) + r"(\s*</" + re.escape(name) + r">)")
    return pattern.subn(lambda m: m.group(1) + new + m.group(2), content)


def replace_literal(content, group, artifact, old, new):
    """The version of each element which names the artifact, wherever groupId and version
    stand in it. Elements which nest others (plugin) are cut at the first inner element."""
    block = re.compile(
        r"<(dependency|parent|plugin|extension|path|artifactItem)>((?:(?!<(?:dependency|parent|plugin|extension|path|artifactItem|dependencies|configuration|executions)>).)*?)</\1>|"
        r"<(plugin)>((?:(?!<(?:dependencies|configuration|executions)>).)*?)<(?:dependencies|configuration|executions)>",
        re.S)
    count = 0

    def one(match):
        nonlocal count
        whole = match.group(0)
        if not re.search(r"<artifactId>\s*" + re.escape(artifact) + r"\s*</artifactId>", whole):
            return whole
        groups = [re.escape(group), r"\$\{project\.groupId\}", r"\$\{pom\.groupId\}", r"\$\{groupId\}"]
        if not re.search(r"<groupId>\s*(?:" + "|".join(groups) + r")\s*</groupId>", whole):
            return whole
        changed, n = re.subn(r"(<version>\s*)" + re.escape(old) + r"(\s*</version>)",
                             lambda m: m.group(1) + new + m.group(2), whole)
        count += n
        return changed

    return block.sub(one, content), count


def raise_versions(train):
    poms = [Pom(p) for p in pom_files()]
    properties, literals = analyse(poms)
    if not properties and not literals:
        print(f"No version of an {GROUP}* artifact from outside this repository is a SNAPSHOT.")
        return
    in_bundles = bundles() if train else {}
    source = {}

    def find(group, artifact, version):
        key = (group, artifact, version)
        if key not in source:
            slot = in_bundles.get(path_of(group, artifact, version))
            if slot:
                source[key] = f"bundle of {slot}"
            elif request(f"{CENTRAL}/{path_of(group, artifact, version)}") is not None:
                source[key] = "Maven Central"
            else:
                source[key] = None
        return source[key]

    changes = []  # (pom, kind, name, old, new, artifacts)
    seen = set()
    for pom, name, old, artifacts in properties:
        if (pom.path, name, old) not in seen:  # a property may be set in a profile again
            seen.add((pom.path, name, old))
            changes.append((pom, "property", name, old, old[:-len(SUFFIX)], artifacts))
    for pom, group, artifact, old in literals:
        if (pom.path, artifact, old) not in seen:  # one replacement changes every place in the file
            seen.add((pom.path, artifact, old))
            changes.append((pom, "version", f"{group}:{artifact}", old, old[:-len(SUFFIX)], [(group, artifact)]))

    missing = {}
    for _, _, _, old, new, artifacts in changes:
        for group, artifact in artifacts:
            if find(group, artifact, new) is None:
                missing[(group, artifact, new)] = old
    if missing:
        where = f"in the bundles of the train '{train}' or on Maven Central" if train else "on Maven Central"
        print(f"::error::{len(missing)} released versions which this release needs are not {where}:", file=sys.stderr)
        if train:
            slots = sorted(set(in_bundles.values()))
            print(f"  (bundles of the train read: {', '.join(slots) or 'none'})", file=sys.stderr)
        repositories = set()
        for (group, artifact, version), snapshot in sorted(missing.items()):
            repository = repository_of(group, artifact, snapshot)
            repositories.add(repository or f"the repository which builds {group}:{artifact}")
            print(f"  {group}:{artifact}:{version}, built by {repository or 'an unknown repository'}", file=sys.stderr)
        first = ", ".join(sorted(repositories))
        if train:
            fail(f"Release {first} in the train '{train}' before this repository, then run this release again. "
                 "Nothing was changed, tagged or pushed.")
        fail(f"Release {first} first and wait until Maven Central has it, or release both in one train. "
             "Nothing was changed, tagged or pushed.")

    edits = {}
    for pom, kind, name, old, new, artifacts in changes:
        if pom.path not in edits:
            with open(pom.path, encoding="utf-8") as f:
                edits[pom.path] = f.read()
        if kind == "property":
            edits[pom.path], n = replace_property(edits[pom.path], name, old, new)
        else:
            edits[pom.path], n = replace_literal(edits[pom.path], *name.split(":"), old, new)
        if n == 0:
            fail(f"Cannot find the {kind} {name} = {old} in {pom.path} to change it")
    for path, content in edits.items():
        with open(path, "w", encoding="utf-8") as f:
            f.write(content)

    left_properties, left_literals = analyse([Pom(p) for p in pom_files()])
    if left_properties or left_literals:
        for pom, name, value, _ in left_properties:
            print(f"  {pom.path}: property {name} = {value}", file=sys.stderr)
        for pom, group, artifact, value in left_literals:
            print(f"  {pom.path}: {group}:{artifact} = {value}", file=sys.stderr)
        fail("Some SNAPSHOT versions could not be changed, see above")

    lines = []
    for pom, kind, name, old, new, artifacts in changes:
        froms = sorted({source[(g, a, new)] for g, a in artifacts})
        lines.append(f"- {pom.path}: {kind} {name} {old} -> {new} ({', '.join(froms)})")
    report = "Released versions of VanillaBP dependencies:\n" + "\n".join(lines) + "\n"
    print(report, end="")
    with open(os.path.join(TEMP, "raised-versions.txt"), "w", encoding="utf-8") as f:
        f.write(report)
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as f:
            f.write("## " + report.replace(":\n", "\n\n", 1) + "\n")


def unpublished(versions):
    own = sorted({(p.group, p.artifact) for p in (Pom(p) for p in pom_files())})
    found = []
    for version in versions:
        for group, artifact in own:
            if request(f"{CENTRAL}/{path_of(group, artifact, version)}") is not None:
                found.append(f"{group}:{artifact}:{version}")
    if found:
        fail("Maven Central has this version already, and a version there never changes. "
             "Release a new version. Found: " + ", ".join(found))
    print(f"Maven Central has no artifact of this repository in version {', '.join(versions)}.")


def published_poms(directory):
    found = []
    for folder, _, files in os.walk(directory):
        found += [os.path.join(folder, name) for name in files if name.endswith(".pom")]
    return sorted(found)


def properties_of_own_version(pom):
    """Names of the properties which decide the version of this POM, as ${revision} does."""
    names = set()
    for child in pom.root:
        if local(child.tag) == "version":
            names.update(PROPERTY_ONLY.findall(text(child)))
        elif local(child.tag) == "parent":
            for inner in child:
                if local(inner.tag) == "version":
                    names.update(PROPERTY_ONLY.findall(text(inner)))
    return names


def leaves(element):
    """(leaf element, name of its parent) of everything below the element."""
    for child in element:
        if not isinstance(child.tag, str):
            continue
        if len(child):
            yield from leaves(child)
        else:
            yield child, local(element.tag)


def no_snapshots(directory):
    poms = [Pom(p) for p in (published_poms(directory) if directory else pom_files())]
    read_properties = set()
    own_version = set()
    for pom in poms:
        own_version |= properties_of_own_version(pom)
        for leaf, _ in leaves(pom.root):
            read_properties.update(PROPERTY_ONLY.findall(text(leaf)))
    users = {}  # property -> artifacts whose version it decides
    for pom in poms:
        for group, artifact, version in pom.references():
            for name in PROPERTY_ONLY.findall(version):
                users.setdefault(name, set()).add(f"{group}:{artifact}")
    found = []
    for pom in poms:
        for leaf, parent in leaves(pom.root):
            value = text(leaf)
            if not value.endswith(SUFFIX):
                continue
            name = local(leaf.tag)
            if parent == "properties":
                # nothing can depend on a property nobody reads
                if name not in read_properties:
                    continue
                # a build sets the version of the repository from outside. In a published
                # POM that has already happened, so there it would be a defect.
                if not directory and name in own_version:
                    continue
                used_by = ", ".join(sorted(users.get(name, []))) or "nothing which names a version"
                found.append(f"{pom.path}: property {name} = {value}, used by {used_by}")
            else:
                found.append(f"{pom.path}: <{name}> = {value}")
    if found:
        print(f"::error::{len(found)} SNAPSHOT versions are left, and a release must not depend on "
              "something which can still change:", file=sys.stderr)
        for line in found:
            print(f"  {line}", file=sys.stderr)
        fail("Release what these versions name, wait until Maven Central has it, and name the released "
             "version on main. Versions of io.vanillabp* are raised by 'raise' and do not end up here "
             "unless the build of this repository left one behind. " +
             ("Nothing was uploaded." if directory else "Nothing was tagged or pushed."))
    print(f"No SNAPSHOT is left in the {len(poms)} POMs of this release.")


def github(path):
    """One answer of the GitHub API for this repository. Without an answer the release stops."""
    api = os.environ.get("GITHUB_API_URL", "https://api.github.com").rstrip("/")
    url = f"{api}/repos/{environment('GITHUB_REPOSITORY')}/{path}"
    question = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {environment('GH_TOKEN')}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28"})
    for attempt in range(3):
        if attempt:
            time.sleep(2 ** attempt)
        try:
            with urllib.request.urlopen(question, timeout=30) as answer:
                return json.load(answer)
        except urllib.error.HTTPError as error:
            problem = f"HTTP {error.code}"
            if error.code in (401, 403, 404):
                problem += ". The job needs the permissions 'actions: read', 'checks: read' and 'statuses: read'"
                break
        except (OSError, http.client.HTTPException, ValueError) as error:
            problem = str(error) or type(error).__name__
    fail(f"Cannot read from GitHub whether this commit has passed its tests, so the release stops. {url}: {problem}. "
         "Nothing was built, tagged or pushed.")


def github_list(path, key):
    """All entries of an answer which comes in pages."""
    found = []
    page = 1
    while True:
        separator = "&" if "?" in path else "?"
        answer = github(f"{path}{separator}per_page=100&page={page}")
        found += answer[key]
        if len(found) >= answer["total_count"]:
            return found
        if not answer[key]:
            fail(f"GitHub names {answer['total_count']} {key} for this commit and lists {len(found)} of them, "
                 "so nobody knows whether they all passed. Start the release again.")
        page += 1


def environment(name):
    value = os.environ.get(name, "")
    if not value:
        fail(f"commit-is-green needs the environment variable {name}")
    return value


PASSED = ("success", "skipped", "neutral")


def state_of(run):
    """A run which is not completed has an empty conclusion, so the status is read first."""
    if run["status"] != "completed":
        return "running"
    return "green" if run["conclusion"] in PASSED else "red"


# A run of a pull request is listed under its head commit, but it tested the merge with the base.
TESTED_THE_COMMIT = ("push", "schedule", "workflow_dispatch")


def commit_is_green(arguments):
    usage = "usage: release-versions.sh commit-is-green [--without <workflow file>]... <workflow file>..."
    all_tests, not_counted = [], []
    rest = list(arguments)
    while rest:
        argument = rest.pop(0)
        if argument == "--without" and rest:
            not_counted.append(rest.pop(0))
        elif argument.startswith("-"):
            fail(usage)
        else:
            all_tests.append(argument)
    if not all_tests:
        fail(f"{usage}. Name at least one workflow which runs all tests.")
    for workflow in all_tests + not_counted:
        # a file which was renamed would not be found any more, and nobody would know why
        if not os.path.isfile(os.path.join(".github/workflows", workflow)):
            fail(f"commit-is-green is told to look at the workflow {workflow}, and .github/workflows has no such file. "
                 "Correct the name in the release workflow. Nothing was built, tagged or pushed.")
    commit = environment("GITHUB_SHA")
    branch = environment("GITHUB_REF_NAME")
    repository = environment("GITHUB_REPOSITORY")
    if environment("GITHUB_REF_TYPE") != "branch":
        fail(f"This release was started on the tag {branch}. A release ends with a pull request to the branch it "
             "was started on, so start it on a branch. Nothing was built, tagged or pushed.")
    # The checks below are those of GITHUB_SHA. They say nothing about another commit.
    git = subprocess.run(["git", "rev-parse", "--verify", "--quiet", "HEAD"], capture_output=True, text=True)
    if git.stdout.strip() != commit:
        fail(f"This release was started on commit {commit}, and the checkout is at "
             f"{git.stdout.strip() or 'an unknown commit'}. The step has to come directly after the checkout. "
             "Nothing was built, tagged or pushed.")

    def workflow_of(run):
        return os.path.basename(run["path"].split("@")[0])

    this_release = github(f"actions/runs/{environment('GITHUB_RUN_ID')}")
    # An earlier release of this commit which failed must not stop the next one.
    all_runs = github_list(f"actions/runs?head_sha={commit}", "workflow_runs")
    without = {workflow_of(this_release), *not_counted}
    runs = [run for run in all_runs if workflow_of(run) not in without]

    def started(run):
        return run.get("run_started_at") or run["created_at"]

    def superseded(run):
        """A red nightly is mostly started a second time by hand, as a new run."""
        again = ("schedule", "workflow_dispatch")
        return state_of(run) == "red" and run["event"] in again and any(
            later["event"] in again and workflow_of(later) == workflow_of(run)
            and later["head_branch"] == run["head_branch"] and started(later) > started(run)
            and later["status"] == "completed" and later["conclusion"] == "success"
            for later in runs)

    counted = [run for run in runs if not superseded(run)]
    of_a_run = {run["check_suite_id"] for run in all_runs + [this_release]}
    checks = github_list(f"commits/{commit}/check-runs?filter=latest", "check_runs")

    def result_of(run):
        return run["conclusion"] if run["status"] == "completed" else run["status"]

    found = []  # (state, name, link)
    for run in counted:
        # The run decides, not its jobs: a job with continue-on-error may fail. The jobs only
        # tell the reader where to look. A run which waits for its turn has none yet.
        state = state_of(run)
        jobs = [check for check in checks
                if check["check_suite"]["id"] == run["check_suite_id"] and state_of(check) == state]
        if state == "green" or not jobs:
            found.append((state, f"{run['name']} ({result_of(run)})", run["html_url"]))
        else:
            found += [(state, f"{run['name']} / {job['name']} ({result_of(job)})", job["html_url"]) for job in jobs]
    found += [(state_of(check), f"{check['name']} ({result_of(check)})", check["html_url"])
              for check in checks if check["check_suite"]["id"] not in of_a_run]
    for status in github_list(f"commits/{commit}/status", "statuses"):
        state = {"success": "green", "pending": "running"}.get(status["state"], "red")
        found.append((state, f"{status['context']} ({status['state']})", status.get("target_url") or "no link"))

    red = [entry for entry in found if entry[0] == "red"]
    running = [entry for entry in found if entry[0] == "running"]
    for state, name, link in red + running:
        print(f"::error::Not green on commit {commit}: {name}, {link}", file=sys.stderr)
    if red:
        fail("A build of this commit is red, so it is not released. Fix the red build first. If it failed "
             "by accident, run it again. Start the release again when it is green. "
             "Nothing was built, tagged or pushed.")
    if running:
        fail("A build of this commit is still running, so it is not released. Wait until it is green and "
             "start the release again. Nothing was built, tagged or pushed.")
    tested = [run for run in counted if workflow_of(run) in all_tests
              and run["event"] in TESTED_THE_COMMIT and run["conclusion"] == "success"]
    if not tested:
        fail(f"Commit {commit} has not passed all tests, so it is not released: GitHub knows no green run of "
             f"{' or '.join(all_tests)} on it. A release runs no tests itself. Start them with "
             f"'gh workflow run {all_tests[0]} -R {repository} --ref {branch}', wait until they are green and start "
             "the release again. Nothing was built, tagged or pushed.")
    print(f"Commit {commit} has passed all tests: {tested[0]['html_url']}. "
          f"Workflow runs, checks and statuses read: {len(found)}, all green.")


# Repositories whose published POMs name no repository in <scm>: a flattened POM drops it, and
# a POM whose parent is release-parent would inherit the one of maven-release-parent.
# (groupId, artifactId or its beginning followed by '*', repository)
BUILT_BY = (
    ("io.vanillabp", "camunda8-adapter*", "vanillabp/camunda8-adapter"),
    ("io.vanillabp", "vanillabp-bom", "vanillabp/adapter-platform-integration"),
    ("io.vanillabp", "spring-boot-support", "vanillabp/spring-boot-support"),
    ("io.vanillabp.businesscockpit", "businesscockpit-camunda8-adapter*", "vanillabp/business-cockpit-camunda8-adapter"),
)
RELEASED = re.compile(r"\d+(\.\d+)*([.-][0-9A-Za-z]+)*")
ACCEPTED = re.compile(r"\s*stale-release:\s*accepted\b[\s,:]*(.*?)\s*", re.S)
ORGANIZATION = "vanillabp"
NEWEST = 5  # commits shown of a default branch which is ahead


def is_released(version):
    return bool(RELEASED.fullmatch(version)) and not version.endswith(SUFFIX)


def train_repositories():
    """Slot -> repository of every bundle of the train, as train.json of the slot says."""
    found = {}
    for description in sorted(glob.glob(os.path.join(WORK, "*", "train.json"))):
        slot = os.path.basename(os.path.dirname(description))
        try:
            with open(description, encoding="utf-8") as f:
                repository = json.load(f)["repository"]
            # release-train.sh writes the name without the owner
            found[slot] = repository if "/" in repository else f"{ORGANIZATION}/{repository}"
        except (OSError, ValueError, KeyError) as error:
            fail(f"Cannot read which repository the bundle {slot} of the train comes from: {description}: {error}")
    return found


def scm_repository(pom):
    """owner/name of the GitHub repository in the <scm> block of a POM, or None."""
    scm = re.search(rb"<scm>(.*?)</scm>", pom, re.S)
    found = re.search(rb"github\.com[/:]([\w.-]+/[\w.-]+?)(?:\.git)?(?:[/<\s]|$)", scm.group(1)) if scm else None
    return found.group(1).decode() if found else None


def released_repository_of(group, artifact, version):
    """The GitHub repository which builds a released artifact: from the table above, else
    from the <scm> of its POM on Maven Central or of the parents in the same repository."""
    for known_group, pattern, repository in BUILT_BY:
        if known_group == group and (artifact == pattern or pattern.endswith("*") and artifact.startswith(pattern[:-1])):
            return repository
    for _ in range(5):
        pom = request(f"{CENTRAL}/{path_of(group, artifact, version)}", "GET", tolerant=True)
        if pom is None:
            return None
        found = scm_repository(pom)
        if found:
            return found
        parent = re.search(rb"<parent>(.*?)</parent>", pom, re.S)
        if not parent:
            return None
        coordinates = {k.decode(): v.decode() for k, v in
                       re.findall(rb"<(groupId|artifactId|version)>\s*([^<\s]+)\s*</", parent.group(1))}
        if not coordinates.get("groupId", "").startswith(GROUP) or coordinates.get("artifactId") == "release-parent":
            return None  # what the POM would inherit names another repository
        group, artifact, version = coordinates["groupId"], coordinates["artifactId"], coordinates.get("version", "")
    return None


# Repositories which release their pom.xml and nothing else. Their other files, scripts and
# workflows, are read from main and never from a release. So only a commit which touches the
# pom.xml makes a release of them older than its main.
RELEASES_ITS_POM_ONLY = {"vanillabp/maven-release-parent"}


def tag_names(version):
    """Tags a release of the version may have. A line of the Camunda 8 adapter is released as
    2.0.1-8.8 under the tag 2.0.1."""
    names = [version, f"v{version}"]
    numbers = re.match(r"\d+\.\d+\.\d+", version)
    if numbers and numbers.group(0) != version:
        names += [numbers.group(0), f"v{numbers.group(0)}"]
    return names


class Clones:
    """One clone per repository with the history of all branches and tags, without files:
    enough to count the commits after a tag, and quick also for a large repository."""

    def __init__(self):
        self.base = os.environ.get("GITHUB_SERVER_URL", "https://github.com").rstrip("/")
        self.directory = os.path.join(TEMP, "stale-releases-clones")
        self.problems = {}

    def git(self, directory, *arguments):
        return subprocess.run(["git", "-C", directory, *arguments], capture_output=True, text=True,
                              env={**os.environ, "GIT_TERMINAL_PROMPT": "0"})

    def clone(self, repository):
        """The directory of the clone, or None; then self.problems says why."""
        target = os.path.join(self.directory, repository.replace("/", "__") + ".git")
        if os.path.isdir(target):
            return target
        if repository in self.problems:
            return None
        os.makedirs(self.directory, exist_ok=True)
        done = self.git(self.directory, "clone", "--quiet", "--bare", "--filter=tree:0",
                        f"{self.base}/{repository}", target)
        if done.returncode != 0:
            lines = done.stderr.strip().splitlines()
            self.problems[repository] = [line for line in lines if line.startswith("fatal:")][:1] or lines[-1:] \
                or ["git clone failed"]
            return None
        return target

    def ahead(self, repository, version):
        """(tag, number of commits of the default branch after it, first lines of the newest
        of them), or (None, None, problem)."""
        clone = self.clone(repository)
        if clone is None:
            return None, None, f"it cannot be read: {' '.join(self.problems[repository])}"
        for tag in tag_names(version):
            if self.git(clone, "rev-parse", "--verify", "--quiet", f"refs/tags/{tag}^{{commit}}").returncode == 0:
                break
        else:
            return None, None, f"it has no tag {version}"
        released = ["--", "pom.xml"] if repository in RELEASES_ITS_POM_ONLY else []
        count = self.git(clone, "rev-list", "--count", f"refs/tags/{tag}..HEAD", *released)
        log = self.git(clone, "log", f"--max-count={NEWEST}", "--format=%h %s", f"refs/tags/{tag}..HEAD", *released)
        if count.returncode != 0 or log.returncode != 0:
            return None, None, f"git cannot compare its tag {tag} with its default branch: {(count.stderr or log.stderr).strip()}"
        return tag, int(count.stdout.strip()), log.stdout.strip().splitlines()


def acceptance(element, parent_of):
    """The reason of a '<!-- stale-release: accepted, ... -->' right before the element or
    behind it on the same line, or None."""
    parent = parent_of.get(element)
    if parent is None:
        return None
    siblings = list(parent)
    at = siblings.index(element)
    candidates = []
    if at > 0:
        candidates.append(siblings[at - 1])
    if at + 1 < len(siblings) and "\n" not in (element.tail or ""):
        candidates.append(siblings[at + 1])
    for candidate in candidates:
        if candidate.tag is ET.Comment:
            match = ACCEPTED.fullmatch(candidate.text or "")
            if match:
                return match.group(1) or "no reason given"
    return None


def own_repository():
    """owner/name of the repository which is checked, as the workflow or the git remote says."""
    if os.environ.get("GITHUB_REPOSITORY"):
        return os.environ["GITHUB_REPOSITORY"]
    remote = subprocess.run(["git", "remote", "get-url", "origin"], capture_output=True, text=True)
    found = re.search(r"[/:]([\w.-]+/[\w.-]+?)(?:\.git)?/?$", remote.stdout.strip())
    return found.group(1) if found else ""


def name_of(repository):
    return repository.rsplit("/", 1)[-1]


def stale_releases(train, planned):
    poms = [Pom(p, comments=True) for p in pom_files()]
    properties, literals = analyse(poms, is_released)
    own = own_repository()
    slots = train_repositories() if train else {}
    in_bundles = bundles() if train else {}
    members = {name_of(r) for r in slots.values()} | {name_of(r) for r in planned}

    # (pom, what, value, element, artifacts): what is 'property x' or 'version of g:a'
    references = []
    seen = set()
    for pom, name, value, artifacts in properties:
        parent_of = {child: parent for parent in pom.root.iter() for child in parent}
        for element in pom.root.iter():
            if local(element.tag) == "properties":
                for child in element:
                    if local(child.tag) == name and text(child) == value and (pom.path, name, value) not in seen:
                        seen.add((pom.path, name, value))  # a property may be set in a profile again
                        references.append((pom, f"property {name}", value, child, parent_of, artifacts))
    for pom, group, artifact, value in literals:
        if (pom.path, group, artifact, value) in seen:
            continue
        seen.add((pom.path, group, artifact, value))
        parent_of = {child: parent for parent in pom.root.iter() for child in parent}
        for element in pom.root.iter():
            children = {local(c.tag): c for c in element if isinstance(c.tag, str)}
            if text(children.get("artifactId")) == artifact and text(children.get("version")) == value \
                    and pom.group_of(text(children.get("groupId"))) == group:
                references.append((pom, f"version of {group}:{artifact}", value, children["version"],
                                   parent_of, [(group, artifact)]))
                break

    clones = Clones()
    errors, listed, unchecked = [], [], []
    for pom, what, value, element, parent_of, artifacts in references:
        reason = acceptance(element, parent_of)
        if reason is None and local(element.tag) == "version":
            reason = acceptance(parent_of.get(element), parent_of)  # before the dependency or parent
        by_repository = {}
        for group, artifact in artifacts:
            slot = in_bundles.get(path_of(group, artifact, value))
            repository = slots.get(slot) if slot else None
            repository = repository or released_repository_of(group, artifact, value)
            by_repository.setdefault(repository, []).append((group, artifact))
        for repository, built in sorted(by_repository.items(), key=lambda entry: entry[0] or ""):
            names = ", ".join(f"{g}:{a}" for g, a in built[:3]) + (f" and {len(built) - 3} more" if len(built) > 3 else "")
            where = f"{pom.path}: {what} = {value} names {names}"
            if repository is None:
                unchecked.append(f"{where}, and nobody can tell which repository builds it")
                continue
            if own and name_of(repository) == name_of(own):
                continue
            in_train = name_of(repository) in members
            tag, count, newest = clones.ahead(repository, value)
            if tag is None:
                unchecked.append(f"{where}, built by {repository}, but {newest}")
                if in_train and reason is None:
                    errors.append((f"{where}, built by {repository}, which is part of the train '{train}', "
                                   f"and {newest}, so nobody can tell whether the train releases something newer", []))
                continue
            if count == 0:
                continue
            ahead = f"its default branch has {count} commit{'s' if count != 1 else ''} after the tag {tag}"
            released_here = all(path_of(g, a, value) in in_bundles for g, a in built)
            if reason is not None:
                listed.append((f"{where}, built by {repository}: {ahead}. Accepted: {reason}", newest))
            elif in_train and not released_here:
                errors.append((f"{where}, built by {repository}, which is part of the train '{train}': {ahead}. "
                               "The train releases a newer version, and this repository would ship against the "
                               "older one", newest))
            elif in_train:
                listed.append((f"{where}, built by {repository}, released by the train '{train}': {ahead}, "
                               "and no release of this train holds them", newest))
            else:
                outside = f"the train '{train}'" if train else "this release"
                listed.append((f"{where}, built by {repository}, which is not part of {outside}: {ahead}. "
                               "This release uses the version on Maven Central", newest))

    report = []
    for line, newest in errors:
        print(f"::error::{line}:", file=sys.stderr)
        for commit in newest:
            print(f"    {commit}", file=sys.stderr)
        report.append(("Error", line, newest))
    for line, newest in listed:
        print(f"{line}:")
        for commit in newest:
            print(f"    {commit}")
        report.append(("Listed", line, newest))
    for line in unchecked:
        print(f"::warning::Not checked: {line}")
        report.append(("Not checked", line, []))
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary and report:
        with open(summary, "a", encoding="utf-8") as f:
            f.write(f"## Older releases named by {name_of(own) or 'this repository'}\n\n")
            for kind, line, newest in report:
                f.write(f"- **{kind}:** {line}\n")
                for commit in newest:
                    f.write(f"  - `{commit}`\n")
            f.write("\n")
    if errors:
        fail(f"{len(errors)} reference{'s' if len(errors) != 1 else ''} name{'' if len(errors) != 1 else 's'} an older release of a repository which this train releases again. "
             "Name the version of the train instead, its SNAPSHOT on main, so 'raise' takes the released one. "
             "To keep the older version on purpose, put '<!-- stale-release: accepted, <reason> -->' right before "
             "the property or the version. Nothing was changed, tagged or pushed.")
    print(f"{len(references)} reference{'s' if len(references) != 1 else ''} to released {GROUP}* versions read, {len(listed)} listed, "
          f"{len(unchecked)} not checked, none is an error.")


if sys.argv[1] == "commit-is-green":
    commit_is_green(sys.argv[2:])
elif sys.argv[1] == "raise":
    raise_versions(sys.argv[2] if len(sys.argv) > 2 else "")
elif sys.argv[1] == "no-snapshots":
    no_snapshots(sys.argv[2] if len(sys.argv) > 2 else None)
elif sys.argv[1] == "stale-releases":
    stale_releases(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3:])
else:
    unpublished(sys.argv[2:])
PYTHON
