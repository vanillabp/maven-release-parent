#!/bin/bash
# Says how many released artifacts Maven fetched from remote repositories in this job, which is
# the number of requests the Maven cache did not save. The build runs with
# '--no-transfer-progress', so its log names no download, and without this count nobody can
# tell a job which read everything from the cache from one which asked Maven Central for
# hundreds of files.
#
# Usage: report-fetched-artifacts.sh <marker file>
#
# The marker file is touched right after the cache was restored. Every released POM and JAR in
# the local repository which is newer than the marker was fetched by this job. Snapshots are
# not counted: the build installs its own modules as snapshots, and the snapshots of other
# VanillaBP repositories come from their snapshot repositories and not from Maven Central.
#
# The count goes into the summary of the job, and into a notice on the run page when it is not
# zero. A notice can be read through the API, so the numbers of many runs can be compared.
set -o nounset -o pipefail

marker=${1:?the marker file which was touched after the cache was restored}
repository="${HOME}/.m2/repository"
summary=${GITHUB_STEP_SUMMARY:-/dev/stdout}

if [ ! -f "${marker}" ] || [ ! -d "${repository}" ]; then
  echo "No marker or no local Maven repository, so there is nothing to count."
  exit 0
fi

list=$(mktemp)
find "${repository}" -type f -newer "${marker}" \( -name '*.pom' -o -name '*.jar' \) \
  ! -path '*-SNAPSHOT/*' > "${list}"
count=$(wc -l < "${list}" | tr -d ' ')
if [ "${count}" -eq 0 ]; then
  echo "Maven fetched no released artifact in this job. The cache had all of them." >> "${summary}"
  exit 0
fi
megabytes=$(xargs -d '\n' du -cb < "${list}" | tail -1 | awk '{ printf "%.0f", $1 / 1048576 }')

{
  echo "Maven fetched ${count} released POMs and JARs (${megabytes} MB) in this job, which the"
  echo "cache did not hold. The groups with the most of them:"
  echo
  echo "| Files | Group |"
  echo "| ----- | ----- |"
  # <repository>/<group as directories>/<artifact>/<version>/<file>
  sed "s|^${repository}/||" "${list}" \
    | awk -F/ '{ group = $1; for (i = 2; i <= NF - 3; i++) group = group "." $i; print group }' \
    | sort | uniq -c | sort -rn | head -10 \
    | awk '{ printf "| %s | %s |\n", $1, $2 }'
} >> "${summary}"
echo "::notice title=Fetched from remote repositories::${count} released POMs and JARs (${megabytes} MB) were not in the Maven cache."
