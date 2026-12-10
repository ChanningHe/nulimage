#!/usr/bin/env bash
# Report job of health.yml: turns the conclusions of the run's image jobs into
# one GitHub issue "main: <image>" per image. The issue is created or updated
# while any architecture of the image does not succeed, and closed when all of
# them do.
#
# It runs in its own job and reads the conclusions from the API, because a job
# that times out, loses its runner or fails at checkout never reaches a
# reporting step of its own. Image jobs are the ones named "<image> (<runner>)".
# A failing gh or jq, or a run without any image job, exits 1 and leaves the
# issues untouched: "could not tell" must not look like "healthy".
#
# Env: GH_TOKEN, GH_REPO for gh; GITHUB_RUN_ID the run to report on;
#      GITHUB_SERVER_URL (optional) for the run link
set -euo pipefail

: "${GH_REPO:?}" "${GITHUB_RUN_ID:?}"

readonly LABEL=main-health
readonly JOB_NAME_RE='^([a-z0-9][a-z0-9-]*) \(([^()]+)\)$'
readonly RUN_URL="${GITHUB_SERVER_URL:-https://github.com}/${GH_REPO}/actions/runs/${GITHUB_RUN_ID}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

issue_title() { printf 'main: %s' "$1"; }

# open_issue IMAGE: prints the number of the open issue, nothing when there is none.
open_issue() {
  jq -r --arg t "$(issue_title "$1")" '[.[] | select(.title == $t)][0].number // empty' <<<"$issues"
}

report_failure() {
  local image=$1 number text="$work/issue.md"
  {
    printf "\`%s\` on main does not pass its nightly build, test and scan.\n\n" "$image"
    cat "$work/$image.failed"
    printf '\nA failing Scan step is a vulnerability in what main pins; Build or Test means main is broken.\n'
    printf 'Pull requests that touch this image stay red until this is fixed. '
    printf 'This issue closes itself when the nightly run passes.\n\nRun: %s\n' "$RUN_URL"
  } >"$text"
  number=$(open_issue "$image")
  if [[ -n $number ]]; then
    gh issue edit "$number" --body-file "$text" >/dev/null
    echo "updated issue #$number for $image"
  else
    gh issue create --title "$(issue_title "$image")" --label "$LABEL" --body-file "$text"
  fi
}

report_healthy() {
  local number
  number=$(open_issue "$1")
  [[ -n $number ]] || return 0
  gh issue close "$number" --comment "Nightly build, test and scan of \`$1\` on main pass on every architecture. Run: $RUN_URL"
}

jobs=$(gh api --paginate "repos/${GH_REPO}/actions/runs/${GITHUB_RUN_ID}/jobs")
# One line per job: name, conclusion, url, first step that did not succeed.
rows=$(jq -r '.jobs[] | [
    .name,
    (.conclusion // "unfinished"),
    .html_url,
    ([.steps[]? | select(.conclusion != "success" and .conclusion != "skipped")][0].name // "no step")
  ] | @tsv' <<<"$jobs")

images=()
while IFS=$'\t' read -r name conclusion url step; do
  [[ $name =~ $JOB_NAME_RE ]] || continue
  image=${BASH_REMATCH[1]} runner=${BASH_REMATCH[2]}
  if [[ ! -e "$work/$image.failed" ]]; then
    images+=("$image")
    : >"$work/$image.failed"
  fi
  [[ $conclusion == success ]] ||
    printf -- '- %s: %s at %s, %s\n' "$runner" "$conclusion" "$step" "$url" >>"$work/$image.failed"
done <<<"$rows"

((${#images[@]} > 0)) || { echo "run ${GITHUB_RUN_ID} has no image job" >&2; exit 1; }

gh label create "$LABEL" --force --color D93F0B --description "An image on main fails its nightly build, test or scan" >/dev/null
issues=$(gh issue list --state open --label "$LABEL" --limit 200 --json number,title)

for image in "${images[@]}"; do
  if [[ -s "$work/$image.failed" ]]; then
    report_failure "$image"
  else
    report_healthy "$image"
  fi
done
