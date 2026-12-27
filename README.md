![](./readme/vanillabp-headline.png)

This repository holds the parent POM of the VanillaBP repositories, the build files they share and
the tools for their releases. If you only want to use a shared check in another repository, read
[Shared build files](#shared-build-files). If you want to release, start with
[How to release](#how-to-release).

1. [What a build produces](#what-a-build-produces)<br>
   Which jars a build and a release make, and why a snapshot has no javadoc jar.
2. [Where snapshots are published and read](#where-snapshots-are-published-and-read)<br>
   The snapshot repository on Maven Central, which needs no login to read.
3. [Shared build files](#shared-build-files)<br>
   The actions and check scripts the other repositories use from `main`.
4. [How to release](#how-to-release)<br>
   All steps of a release in their order, and which of them `vanillabp-ops` does.
5. [Releasing several repositories as one deployment](#releasing-several-repositories-as-one-deployment)<br>
   How a release train stays within the limits of Maven Central.
6. [A release needs a tested commit](#a-release-needs-a-tested-commit)<br>
   Why a release runs no tests and which checks its commit must have passed.
7. [Versions in a release](#versions-in-a-release)<br>
   How the snapshot versions on `main` become release versions.
8. [Older releases of a repository whose main has changed](#older-releases-of-a-repository-whose-main-has-changed)<br>
   The check which finds a release that names an outdated release of another repository.
9. [Noteworthy & Contributors](#noteworthy--contributors)<br>
   Who develops VanillaBP.
10. [License](#license)<br>
    The license of this repository.

## What a build produces

Every build runs the javadoc check in the `package` phase. It breaks on an error, which is a
reference javadoc cannot resolve or broken HTML. It lets a warning pass, which is mostly a missing
comment.

The `release` profile adds to that. It packs the sources jar and the javadoc jar, and it signs
what the build produced. The release workflows use it together with `central-portal`.

A snapshot is deployed without that profile, so it carries no javadoc jar. That changed with
version 1.2.1, which moved the `attach-javadocs` execution into the profile. Before that the
execution sat in the managed section, and a repository which named the javadoc plugin in its own
build got a javadoc jar out of every build it ran.

This is not an oversight. Nobody here reads javadoc from a snapshot. The local Maven repository of
a development machine was searched for it: it holds many sources jars fetched from a remote, and
markers of many more that were asked for and did not exist, and not one entry of either kind for
javadoc. An IDE which offers to download sources and documentation asks for the sources.

If that ever changes, the two ways out are to give the snapshot deploy `-P release` or to bind
`attach-javadocs` back into the managed section.

Sources are the other half of that question, and they got the other answer. This POM attaches
them in the `release` profile as well, so a snapshot got none out of it, and for sources somebody
does ask: an IDE which jumps into a class offers to fetch them, and the local Maven repository of
a development machine is full of markers of sources jars which were asked for and were not there.
Every repository which publishes snapshots therefore binds `maven-source-plugin` in its own build,
the way `adapter-platform-integration` always has.

That binding is not in this POM, although here it would be written once. It would not reach
everyone: `camunda7-adapter` and `camunda8-adapter` have no parent POM at all, the Business
Cockpit repositories still name version 1.1.1, and every other repository would have to wait for
a release of this POM and then raise its parent version. All five would go on publishing
snapshots without sources until that was done, and two of them for good. A build which packs its
sources costs about a tenth of a second per module.

## Where snapshots are published and read

Snapshots live on Maven Central, in the snapshot repository
`https://central.sonatype.com/repository/maven-snapshots/`. This POM names it under
`<repositories>`, so every repository which inherits this POM resolves the snapshots of the others
from there. Reading needs no login. That is what lets the build of a pull request from a fork
resolve the snapshots it depends on, because GitHub gives such a build no secrets.

One repository serves every namespace which has snapshots switched on in the Central Portal. It
answers for `io.vanillabp` and for `com.phactum` alike, so there is no second entry for the second
namespace.

To publish a snapshot, run `mvn deploy -P central-portal` on a version ending in `-SNAPSHOT`. The
publishing plugin looks at the version: a release goes to the Central Portal as a deployment, a
snapshot goes straight to the snapshot repository. Both use the server id `vanillabp-central` and
the same Central Portal token. A snapshot needs neither a signature nor a javadoc jar, so the
`release` profile is not needed for it.

Central removes a snapshot about 90 days after it was published. A repository whose `main` does not
change for that long loses its snapshot, and the next build which depends on it fails and says so.
None of the repositories publishes on a schedule today. That was decided on purpose: a push to
`main` publishes again, and a missing snapshot shows up in the first build which needs it.

## Shared build files

Many VanillaBP repositories need the same build files. Each of these files exists once, here. The
other repositories use it from `main` and hold no copy.

|                     File                      |                                                       What it does                                                        |
|-----------------------------------------------|---------------------------------------------------------------------------------------------------------------------------|
| `.github/actions/use-maven`                   | Puts Maven 3.9 on the `PATH`, from the Actions cache or from Maven Central, and shows the errors of Maven on the run page |
| `.github/actions/forget-cached-snapshots`     | Removes our own snapshots and the marks of failed downloads from the restored Maven cache                                 |
| `.github/actions/count-fetched-artifacts`     | Counts the released artifacts Maven fetched past the restored cache in a job (`step: mark`, then `step: report`)          |
| `.github/actions/check-orphaned-javadoc`      | Runs `check-orphaned-javadoc.sh` in a workflow                                                                            |
| `.github/actions/check-decision-citations`    | Runs `check-decision-citations.sh` in a workflow                                                                          |
| `.github/actions/check-readme-toc`            | Runs `check-readme-toc.sh` in a workflow                                                                                  |
| `.github/workflows/main-build-issue.yaml`     | Gives a red build of `main` a GitHub issue, see [below](#an-issue-for-a-red-build-of-main)                                |
| `.github/scripts/check-orphaned-javadoc.sh`   | Finds a javadoc block which javadoc drops, because a second one follows it                                                |
| `.github/scripts/check-decision-citations.sh` | Finds a citation of a decision which points at nothing, and a type of the repository a decision names which is gone       |
| `.github/scripts/check-readme-toc.sh`         | Finds a `README.md` with four or more `##` sections and no table of contents                                              |
| `.github/scripts/check-decision-numbers.sh`   | Finds a decision number which `main` or an open pull request already uses                                                 |

A workflow uses an action like this:

```yaml
- uses: vanillabp/maven-release-parent/.github/actions/use-maven@main
```

To run a check script on your machine, stand in the repository you want to check. This command
fetches the script and runs it:

```bash
script=$(curl -fsSL https://raw.githubusercontent.com/vanillabp/maven-release-parent/main/.github/scripts/check-decision-numbers.sh) && bash -c "$script"
```

For another script, change the name at the end of the address. GitHub may serve the old text of a
script for about five minutes after a merge.

### Types named in a decision

`check-decision-citations.sh` also checks that a Java type which `DECISIONS.md` or a file in
`DECISIONS.pending` names still exists in the repository. A type is named in a `{@code}` tag, in
backticks, or with a member after a `#`. It is found when the repository holds a file `<type>.java`
or a `.java` file which declares it. A member after the type is not checked, and the script prints a
line for each one which says so.

Only types which start with a prefix of the repository are checked, so `Duration` or `ActivatedJob`
are left alone. A repository lists its prefixes in `.github/decision-type-prefixes`, one per line. A
line which starts with `!` names a type which has one of the prefixes but lives in another
repository:

```text
# the prefixes of the types of this repository
Camunda8
# of the Camunda 8 adapter, which the decisions of this extension name
!Camunda8Scoping
```

Without that file the check of types is off. Switch it on with a pull request of the repository, so
a stale name turns that pull request red and not its `main`. A decision which tells the history of a
type which is gone on purpose writes its name as plain text, without backticks and without a `#`.

### Tables of contents in READMEs

`check-readme-toc.sh` reads every `README.md` of the repository, module READMEs included, and
skips `node_modules`, `target` and `.git`. A README with four or more `##` sections needs a table of
contents before its first `##` heading: a numbered list of links to its sections, each with one
short sentence. A heading inside a fenced code block does not count. How such a list looks is in
the section
[How a wiki page is built](https://github.com/vanillabp/development-workspace/blob/main/.claude/skills/vanillabp-docs-and-wikis/SKILL.md#1-how-a-wiki-page-is-built)
of the docs skill. A workflow runs it after the checkout:

```yaml
- uses: actions/checkout@v7
- uses: vanillabp/maven-release-parent/.github/actions/check-readme-toc@main
```

### An issue for a red build of main

Nobody looks at the build which a merge starts. `main-build-issue.yaml` gives a red one a GitHub
issue, comments on it at the next red one, and says when `main` is green again. The rules stand at
the top of that file. It needs a caller in each repository, because GitHub starts it at the end of
a workflow of that repository:

```yaml
name: Main build issue
"on":
  workflow_run:
    # the workflows which build main on a push, by name
    workflows: ["Build and publish snapshots"]
    types: [completed]
permissions:
  contents: read
jobs:
  issue:
    permissions:
      contents: read
      actions: read
      issues: write
    uses: vanillabp/maven-release-parent/.github/workflows/main-build-issue.yaml@main
    with:
      # the label of the issues of a red night, so that a push does not open a second one
      night-label: nightly-platform-snapshot
```

### Changing a shared file

A change takes effect in every repository with the merge, without a pull request there. It also
reaches older branches which use the file, release branches included. A mistake turns all builds
red at once. So:

- Keep the path and the name of a file, and the inputs of an action. Workflows on older branches
  still use them. If you have to rename something, leave the old name in place next to the new one.
- A new input needs a default which does what the action did before.
- An action must work in the organizations `vanillabp` and `vanillabp-blueprints`, and in the pull
  request of a fork. It cannot read a secret, and it must not need more than `contents: read`.
  `main-build-issue.yaml` is the exception: it never runs in a pull request and writes an issue.
- A check script runs in the repository it checks. It reads nothing from its own directory, and it
  must also run as text (`bash -c "$script"`), because that is how people run it.
- A check which becomes stricter can turn the pull requests of every repository red. Run it in all of
  them first.
- The time `use-maven` may take for a download has to fit into a job with a limit of 30 minutes.
  The blueprints have such jobs.

The job `shared-build-files-verified` in `checks.yaml` tests the scripts and runs each action once.
To try a change in another repository before the merge, name your branch instead of `main` behind
the `@` in a pull request there.

The references say `@main` on purpose. Renovate leaves them alone, because our preset does not pin
actions to a commit. Do not switch that on for this repository: a pinned reference is a copy again.

## How to release

A release of VanillaBP has the steps below, in this order. The column "Who" names who does a step.
A maintainer is a person with write access to the repositories. `vanillabp-ops` is the GitHub App
of [vanillabp/ops](https://github.com/vanillabp/ops). It prepares and follows up, but it never
releases, tags or uploads anything. What it does in each step is described in its
[playbook](https://github.com/vanillabp/ops/blob/main/OPERATIONS.md#p-release-preparation-claude-human),
task P.

| Step | What happens                                                                                                                                                                                                                                                                                                | Who                                    |
|------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|----------------------------------------|
| 1    | Open an issue in `vanillabp/ops` with the title `Release <train>`, for example `Release 2.0.2`. Name the train and the versions you plan, and the repositories if not all of them. Then start the worker for it (see below).                                                                                | Maintainer                             |
| 2    | The worker answers on the issue with a release plan: which repositories changed since their last release, the version and the train slot of each, the order, the deployments left this month on Maven Central, a draft of the release notes per repository, and which builds are not green yet.          | `vanillabp-ops`                        |
| 3    | The worker opens pull requests for the pages which name versions: the READMEs, the compatibility line of the skills and the blueprint index. A GitHub App cannot push to a wiki, so it lists the wiki pages which have to follow.                                                                          | `vanillabp-ops`                        |
| 4    | Check that the nightly builds are green and that the blueprints and `showcase-vuejs` build green against the snapshots. Test `showcase-vuejs` by hand. Merge the pull requests of step 3 and change the listed wiki pages.                                                                                 | Maintainer                             |
| 5    | Release `maven-release-parent` alone, without a train, if it changed. Start its workflow `Release 🚀` with the version.                                                                                                                                                                                     | Maintainer                             |
| 6    | Run `Release 🚀` in each repository of train one, in the order of the plan, each with the input `train`. Then run `Release train 🚂` in this repository with the same `train`, first with `dry_run`. See [Releasing several repositories as one deployment](#releasing-several-repositories-as-one-deployment). | Maintainer                             |
| 7    | The same for train two.                                                                                                                                                                                                                                                                                     | Maintainer                             |
| 8    | Each release opened a pull request `Merge release/<version> into main`, with the next snapshot. Merge them.                                                                                                                                                                                                | Maintainer                             |
| 9    | Each release drafted a GitHub release with generated notes. Put the notes of the plan on top and publish it, once Maven Central shows the version.                                                                                                                                                         | Maintainer                             |
| 10   | Comment on the release issue that the trains are on Maven Central. The worker then opens the pull requests which move the blueprints and `showcase-vuejs` from the snapshots to the released versions.                                                                                                     | Maintainer, then `vanillabp-ops`       |
| 11   | Merge those pull requests and close the release issue.                                                                                                                                                                                                                                                      | Maintainer                             |

Start the worker of step 1 like this, with the number and the link of the issue:

```shell
gh workflow run worker.yaml -R vanillabp/ops -f kind=release-preparation \
  -f repository=vanillabp/ops -f target=<issue number> -f url=<issue link>
```

The worker takes the issue as the plan of a maintainer only if its author has write access. It
asks on the issue when something is unclear, and an answer there continues it, as with every
worker of `vanillabp/ops`.

A hotfix of one repository needs no plan. Start `Release 🚀` on the hotfix branch without a train,
see [A release needs a tested commit](#a-release-needs-a-tested-commit).

## Releasing several repositories as one deployment

Sonatype limits what the `io.vanillabp` namespace may publish: 2500 files, 100 MB and 9
deployments a month. Every release of a repository is one deployment, and an update of all
repositories is 14 of them. A release train uploads the releases of several repositories as one
deployment.

First run the release workflow of each repository with the input `train`, for example `2.0`.
The build signs everything as usual but does not upload. It keeps its bundle as an Actions
artifact. Tag, draft GitHub release and the pull request with the next snapshot come as usual. Before
its build, a train release unpacks the bundles of the train which are already there into its
local Maven repository. That is how it finds a version of another repository which is not on
Maven Central yet, and it is why the releases of a train follow the order of the dependencies.

Then run `release-train.yaml` in this repository with the same `train`. It merges the bundles and
prints the files and MB per repository. It stops if a file is in two bundles or if the sum breaks
the limits. With `dry_run` it stops before the upload. Without it, it uploads the merged bundle
once and waits until Maven Central has published it.

A train needs version 0.12.0 of `central-publishing-maven-plugin`, which comes with
release-parent 2.0.0. A repository which still names 1.3.0 stops its train release before the
build. The workflows read the other repositories with the organization secret
`VANILLABP_USER_TOKEN`, which needs `actions:read` there.

Each repository has one slot per train. The Camunda 8 adapter and the Business Cockpit Camunda 8
adapter have one slot per release line. If a slot is built twice, the newest build counts. So a
failed validation is fixed like this: fix the repository, run its release workflow again with the
same `train`, then run `release-train.yaml` again. The fix may be a new patch version or the same
version again. For the same version the workflow moves the tag and reuses the release branch and
its pull request, see "Versions in a release" below.

The order for 2.0:

1. `maven-release-parent` alone, without a train. Every other repository names the new version on
   `main` first, and its pull request needs that version on Maven Central to build.
2. Train one: `spi-for-java`, `adapter-platform-integration`, `business-cockpit-spi-for-java`,
   `business-cockpit`. Then `release-train.yaml`.
3. Train two, in this order: `camunda8-adapter` (one run releases all three lines),
   `camunda7-adapter`, `cibseven-adapter`, `operaton-adapter`,
   `hazelcast-shared-election-cache`, `gruelbox-phase-two-outbox`,
   `business-cockpit-camunda7-adapter`, `business-cockpit-camunda8-adapter` (one run releases all
   three lines), `business-cockpit-cibseven-adapter`, `business-cockpit-operaton-adapter`. Then
   `release-train.yaml`.

`business-cockpit-spi-for-java` holds `io.vanillabp.businesscockpit:spi-for-java`, which lived in
`business-cockpit` up to Business Cockpit 1.0. `business-cockpit` reads it, so it comes first. It
reads nothing of the train but a release of `io.vanillabp:spi-for-java`, so it could also come at
the very start.

The Camunda 7 adapter publishes as `io.vanillabp` since version 2, so it rides in train two and
comes first there. The migration tests of `cibseven-adapter` and `operaton-adapter` run it next to
their own engine, and the tests of `hazelcast-shared-election-cache` boot with it. They read it from
the bundle of the same train. `gruelbox-phase-two-outbox` needs only the platform, so it could ride
in train one as well. It rides in train two next to `hazelcast-shared-election-cache`, which is built
the same way. The cockpit adapters of CIB seven and Operaton build on the engine adapters of the
same train, so those two come first.

The Camunda 8 adapter publishes as `io.vanillabp` since version 2, so it rides in train two. It
comes before `business-cockpit-camunda8-adapter`, which builds each of its lines against the line of
the Camunda 8 adapter with the same name and reads it from the bundle of the same train.

`process-engine-api-adapter` and `business-cockpit-process-engine-api-adapter` are not part of 2.0.

## A release needs a tested commit

Every release workflow is named `Release 🚀`. The rocket tells at a glance that it is the right
workflow to start.

A release runs no tests. Its commit must have passed all of them before. The commit can be on any
branch, so a hotfix is released like `main`: start the release workflow on the hotfix branch. It
builds the commit it was started on, and its pull request with the next snapshot goes back to that
branch.

A release workflow calls the command as the first step after the checkout, and names the workflows
which run all tests of its repository:

```yaml
- name: Refuse a commit which has not passed all tests
  env:
    GH_TOKEN: "${{ github.token }}"
  run: |
    curl -fsSL -o "$RUNNER_TEMP/release-versions.sh" "$RELEASE_VERSIONS_SH"
    bash "$RUNNER_TEMP/release-versions.sh" commit-is-green build.yaml publish-snapshots.yaml
```

It reads from GitHub what ran on the commit. If the workflow names `permissions`, the job needs
`actions: read`, `checks: read` and `statuses: read` next to what it has.

The release goes on when both of these are true:

- One of the named workflows has passed on this commit. A push, a schedule or a person must have
  started that run. The run of a pull request is no proof, because it tested the merge with another
  branch.
- Nothing else on the commit is red or still running: no other workflow run, no commit status and
  no check of another app. A run decides as a whole, so a job with `continue-on-error` holds up
  nothing.

Name first the workflow which a person can start on any branch without publishing anything. When no
named workflow has passed, the message tells how to start that one. On a hotfix branch this is the
usual way, because only a push to `main` starts the builds by itself:

```shell
gh workflow run build.yaml -R vanillabp/<repository> --ref <hotfix branch>
```

Some runs do not count:

- Those of the release workflow itself, so a release which failed can be started again.
- A red run which a schedule or a person started, when a later run of the same workflow on the same
  commit is green.
- Those of a workflow file behind `--without`, as in `--without chain-check.yaml`. Use it only for a
  workflow which says nothing about the commit itself.

A release which is refused names the run and its link. If that run is still going, wait until it is
green and start the release again. If it is red, fix the build first. A build which failed by
accident, for example because Maven Central did not answer, can run again on the same commit. The
release stops as well when GitHub does not answer.

The release of this repository calls the command as well, with the script of the commit it releases.
Its tests are in `checks.yaml`, which runs for every push to `main`, so each merge commit has its
green run without anybody asking for it. Only a commit without such a run, for example on a hotfix
branch, is refused, and the message says how to start one:

```shell
gh workflow run checks.yaml -R vanillabp/maven-release-parent --ref <branch>
```

## Versions in a release

`main` of every repository depends on the snapshots of the other VanillaBP repositories, for
example `adapter-platform.version` `2.0.0-SNAPSHOT`, until those are on Maven Central. Nobody
raises them there by hand before a release: a pull request with `2.0.0` before the upload cannot
get green checks.

The release workflow raises them on its release branch. After it set its own version, and after
it read the bundles of its train, it runs `.github/scripts/release-versions.sh raise`. That script
changes every `x-SNAPSHOT` of an artifact of a group `io.vanillabp*` which the repository does not
build into `x`, in a literal version and in a property alike. It takes `x` from the bundles of the
train first, then from Maven Central. A release without a train asks Maven Central only. It does
not touch the version of the repository itself, and it does not touch anything outside
`io.vanillabp*`. The release commit lists the versions it changed, and the pull request back into
`main` carries them, which is right once they are on Maven Central.

If one of those versions is in neither place, the script changes nothing and stops the release
before anything leaves the build: no tag, no branch, no pull request, no bundle. Its message names
the artifact and the repository which builds it, read from the snapshot on Maven Central. Release
that repository first, in the same train or alone, then run the release again with the same
version.

After that, `release-versions.sh no-snapshots` stops the release if any `pom.xml` still names a
SNAPSHOT. `raise` changes `io.vanillabp*` only, so this is the step which finds a SNAPSHOT of
anybody else, for example `com.phactum.mongodb:mongodb-changesets` in the Business Cockpit. Release
that library first and name its released version on `main`. A property which holds the version of
the repository itself, like `revision`, is left out, because the build overrides it, and so is a
property nobody reads. `release-train.yaml` runs the same check on the POMs of the merged bundle
before it uploads.

A profile which sets `camunda8.line.preview` to `true` is not read. It builds the line of a Camunda
minor which is not released yet. That line is never released, and it names the SNAPSHOT of an
adapter which is never released either.

Before that, `release-versions.sh unpublished` asks Maven Central for the version which is about
to be released. If it is there, the release stops: a version on Maven Central never changes. If it
is not there, nobody can use the tag yet, so every release, with or without a train, moves an
existing tag of the same version, replaces the release branch and reuses its open pull request. A
release which failed after it pushed its tag runs again with the same version.

The workflows download the scripts in `.github/scripts` from `main` of this repository, so a fix
reaches every repository at once. The release workflow of an older branch does that too, a hotfix
branch for example. So a change must not break a workflow which was written before it: do not
rename or remove a command, and make a new argument optional. A merge here takes effect in every
release which starts after it.

## Older releases of a repository whose main has changed

`raise` and `no-snapshots` make sure that no SNAPSHOT is released. They do not see the opposite
mistake: a repository names an older release of another VanillaBP repository, for example
`adapter-platform.version` `2.0.0`, while `main` of the platform has changed since that release.
Nothing fails then, and the release ships against the old version.

`release-versions.sh stale-releases [<train> [<repository>...]]` finds that. It reads every
`pom.xml` of the repository the way `raise` does, literal versions and properties. For each
released version `x` of an `io.vanillabp*` artifact which the repository does not build, it finds
the repository which builds it: from the bundle of the train, from a short table in the script, or
from the `<scm>` block of the POM on Maven Central and its parents. It clones that repository
without files and counts the commits of its default branch after the tag `x`. Of this repository it
counts only the commits which change `pom.xml`, because a release of it holds nothing else. A line of the
Camunda 8 adapter, for example `2.0.1-8.8`, is found under the tag `2.0.1`. The check reads public
repositories with git over https, so it needs no token and changes nothing.

What it reports depends on what is released together:

- The referenced repository is part of the same train, and the train does not release `x` itself:
  an **error**. The train releases a newer version, and this repository would ship against the older
  one. The message names the property, the artifact, the repository and the number of newer
  commits, and shows the first lines of the newest of them.
- The referenced repository is not part of the release, a single release or a train without it:
  the reference is **listed** with the number of newer commits, and the check passes. The release
  uses what is on Maven Central, which is the normal case, and a forgotten change is still visible.
- The default branch has no commit after the tag: nothing is said.
- A version which cannot be checked, because no repository is known or the tag is missing, is a
  warning. In a repository of the same train a missing tag is an error.

SNAPSHOTs are left to `raise` and `no-snapshots`. Everything found goes into the summary of the
run.

To keep an older version on purpose, put a comment right before the property, or behind it on the
same line:

```xml
<!-- stale-release: accepted, the fixes after 2.0.0 do not touch this adapter -->
<adapter-platform.version>2.0.0</adapter-platform.version>
```

A literal version is accepted the same way, with the comment before its `<version>` or before
the `<dependency>` which holds it. An accepted reference is listed with its reason and never an
error.

The repositories of a train are the ones with a bundle in it, read from the `train.json` of each
bundle, and the ones named after the train. Each repository runs the check in its release
workflow, after `raise`:

```yaml
- name: No older release of a repository whose main has changed
  run: bash "$RUNNER_TEMP/release-versions.sh" stale-releases "$TRAIN"
```

The releases of a train follow the order of their dependencies, so a repository which this one
reads has its bundle in the train already. Without a train the check only lists.

`release-train.yaml` runs it for every repository of the train, on its default branch, before the
bundles are merged, and stops before the upload if one of them has an error. It goes on after a
repository with an error, so the summary of the run shows the whole picture at once. To see that
picture before the releases of the train are built, start `release-train.yaml` with `dry_run` and
name the repositories of the train in the input `repositories`. Without a bundle the dry run ends
after the check.

## Noteworthy & Contributors

VanillaBP was developed by [Phactum](https://www.phactum.at) with the intention of giving back to the community as it has benefited the community in the past.

![Phactum](./readme/phactum.png)

## License

Copyright 2022 Phactum Softwareentwicklung GmbH

Licensed under the Apache License, Version 2.0
