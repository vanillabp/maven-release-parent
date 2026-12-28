#!/usr/bin/env bash
#
# Reports a build of main which a push started: an issue when it is red, a comment when it is
# green again. .github/workflows/main-build-issue.yaml runs it for every repository and says
# there when an issue is opened and when a comment is enough.
#
# Reads from the environment:
#   GH_TOKEN, GH_REPO   the repository whose build it is
#   WORKFLOW_NAME, RUN_ID, RUN_URL, RUN_CONCLUSION, HEAD_SHA, COMMIT_MESSAGE, SERVER_URL
#                       the run which ended
#   JOB_LOG_EXCERPT     the script which reads the reason out of a job log
#   NIGHT_LABEL         the label of the issues of a red night in that repository
#
# test_main_build_issue.py runs it against a made-up GitHub.

set -o errexit -o nounset -o pipefail

night_label=${NIGHT_LABEL:-nightly-build}
label=main-build
title="Build of main: \"$WORKFLOW_NAME\" is red after a push"

case "$RUN_CONCLUSION" in
  success) state=green ;;
  failure | timed_out | startup_failure) state=red ;;
  # 'cancelled' is somebody stopping the run, or a newer push taking its place.
  # That newer run reports for itself. 'skipped' and 'neutral' say nothing either.
  *)
    echo "The run ended as '$RUN_CONCLUSION', which says nothing either way."
    exit 0
    ;;
esac

# The label is how an open issue is found again, so it has to exist before the
# first issue carries it. Creating a label which is already there is an error
# rather than a no-op, and that error is the normal case here.
gh label create "$label" --color B60205 \
  --description "A build of main after a push which is red" \
  >/dev/null 2>&1 || true

work=$(mktemp -d)
since=$(date -u -d '-24 hours' +%FT%TZ)

# Every text written here, and by the nightly workflow of the repository, has a marker
# which says red or green. These are all texts of an issue, oldest first, each with its time.
texts_of() {
  gh issue view "$1" --json body,createdAt,comments \
    | jq -c '[{body, createdAt}] + [.comments[] | {body, createdAt}]'
}

# The open issues of a red main, of the night and of a push alike, lowest first. The issue of a
# preview line of Camunda 8 is left out. It has the label of the night as well, but the workers
# of vanillabp/ops skip it, so a red push would get lost in it.
open_issues() {
  gh issue list --state open --limit 100 --json number,labels \
    | jq -r --arg night "$night_label" '.[]
             | select([.labels[].name] | (index("main-build") or index($night)) and (index("preview-line") | not))
             | .number' \
    | sort -n
}

# The lowest open issue whose newest red report is less than 24 hours old, the
# issue of the same day. Lower than the number given, if one is given.
same_day_issue() {
  local below=${1:-}
  for n in $(open_issues); do
    if [ -n "$below" ] && [ "$n" -ge "$below" ]; then
      break
    fi
    newest_red=$(texts_of "$n" \
      | jq -r --arg night "$night_label" 'map(select((.body | contains("main-build-state: red"))
               or (.body | contains($night + "-state: red"))))
               | last | .createdAt // empty')
    if [ -n "$newest_red" ] && [[ "$newest_red" > "$since" ]]; then
      echo "$n"
      return
    fi
  done
}

if [ "$state" = green ]; then
  # Only worth saying where the newest report is a red one of this workflow.
  # Otherwise every quiet push would add a comment.
  for n in $(open_issues); do
    last=$(texts_of "$n" | jq -r 'last | .body')
    if grep -qF 'main-build-state: red' <<< "$last" \
      && grep -qF "main-build-workflow: $WORKFLOW_NAME -->" <<< "$last"; then
      {
        echo "\"$WORKFLOW_NAME\" is green on main again."
        echo
        echo "- run: $RUN_URL"
        echo "- trigger: a push to main"
        echo "- commit: $SERVER_URL/$GH_REPO/commit/$HEAD_SHA"
        echo
        echo "This does not close the issue. vanillabp/ops closes it once the"
        echo "newest run of the workflow which the newest text here links to is"
        echo "green. Whoever merged the fix may close it as well."
        echo
        echo "<!-- main-build-state: green -->"
        echo "<!-- main-build-workflow: $WORKFLOW_NAME -->"
      } > "$work/body.md"
      gh issue comment "$n" --body-file "$work/body.md"
    fi
  done
  exit 0
fi

# The first line of the commit message names the pull request of a merge.
subject=$(head -n 1 <<< "$COMMIT_MESSAGE")

{
  echo "\"$WORKFLOW_NAME\" is red on main, in the build which a push started."
  echo
  echo "- run: $RUN_URL"
  echo "- trigger: a push to main, not the night"
  echo "- commit: $SERVER_URL/$GH_REPO/commit/$HEAD_SHA"
  echo "- commit message: $subject"
  echo
  echo "Which side moved. A push build reads the snapshots which are newest at that"
  echo "moment. If the night of the same day is green, this push brought the break:"
  echo "revert the merge, or fix it forward. If the night is red as well, it is in"
  echo "this issue, and a snapshot from upstream moved under this repository."
  echo
} > "$work/body.md"

# Every job which failed, with the reason out of its log.
if gh api --paginate "repos/$GH_REPO/actions/runs/$RUN_ID/jobs" \
    --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "timed_out")
          | [.id, .name, .html_url] | @tsv' > "$work/red.tsv" \
  && [ -s "$work/red.tsv" ]; then
  while IFS=$'\t' read -r id name url; do
    {
      echo "Job \`$name\` failed: $url"
      echo
    } >> "$work/body.md"
    # A job log carries colour codes, and gh refuses to print a response with
    # escape sequences unless told to.
    gh api --allow-escape-sequences "repos/$GH_REPO/actions/jobs/$id/logs" \
      > "$work/job.log" 2>/dev/null || true
    # The action use-maven tells GitHub to mark the errors of Maven, and in the log such a line
    # then starts with '##[error][ERROR]'. The excerpt takes '##[error]' for a line of the
    # runner and drops it, and with it the name of the red test.
    sed -i -E 's/##\[error\](\[ERROR\])/\1/' "$work/job.log"
    excerpt=$("$JOB_LOG_EXCERPT" "$work/job.log")
    if [ -n "$excerpt" ]; then
      {
        echo '```'
        printf '%s\n' "$excerpt"
        echo '```'
      } >> "$work/body.md"
    else
      echo "The log of that job gives no reason which could be quoted here." \
        >> "$work/body.md"
    fi
    echo >> "$work/body.md"
  done < "$work/red.tsv"
else
  {
    echo "No job of the run is marked red, or GitHub did not hand out the list of"
    echo "jobs. The run above is the place to read."
    echo
  } >> "$work/body.md"
fi

markers() {
  echo "<!-- main-build-state: red -->"
  echo "<!-- main-build-workflow: $WORKFLOW_NAME -->"
}

# The open issue of this workflow first, then the issue of the same day, which
# is the issue of the night.
number=$(gh issue list --state open --label "$label" --limit 100 \
  --json number,title \
  | jq -r --arg t "$title" 'map(select(.title == $t)) | .[0].number // empty')
if [ -z "$number" ]; then
  number=$(same_day_issue)
fi

if [ -n "$number" ]; then
  markers >> "$work/body.md"
  gh issue comment "$number" --body-file "$work/body.md"
  echo "Main is red and issue #${number} already had it."
  exit 0
fi

cp "$work/body.md" "$work/comment.md"
markers >> "$work/comment.md"
{
  echo "While this issue is open, every further red push is a comment here, and so"
  echo "is a red night within 24 hours of the newest red report. vanillabp/ops"
  echo "closes the issue once the newest run of the workflow which the newest text"
  echo "links to is green. Whoever fixes the break may close it as well."
  echo
  markers
} >> "$work/body.md"
url=$(gh issue create --title "$title" --label "$label" --body-file "$work/body.md")
created=${url##*/}

# A red night and a red push can end within seconds of each other, so both can find no
# issue and both open one. Where the issue of this run got the higher number, its report
# moves to the lower one, and this issue is closed. The night does not do the same from its
# side, so where the night got the higher number, both issues stay open.
lower=$(same_day_issue "$created")
if [ -n "$lower" ]; then
  gh issue comment "$lower" --body-file "$work/comment.md"
  gh issue close "$created" --reason "not planned" \
    --comment "The same break is reported in #${lower} already. The report moved there."
  echo "Issue #${lower} was opened at the same time, the report moved there."
fi
