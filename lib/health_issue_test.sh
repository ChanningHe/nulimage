#!/usr/bin/env bash
# Stub tests for lib/health_issue.sh: gh is replaced by a script that answers
# from environment variables and logs its calls; jq is the real one.
# Run from the repo root: lib/health_issue_test.sh
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

# gh: `api` prints STUB_JOBS, `issue list` prints STUB_ISSUES; either fails
# when its STUB_*_FAILS is set. Every call is logged, bodies included.
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >>"$STUB_LOG"
case "$1 $2" in
  "api --paginate") [[ -z ${STUB_API_FAILS:-} ]] || exit 1; echo "$STUB_JOBS" ;;
  "issue list") [[ -z ${STUB_LIST_FAILS:-} ]] || exit 1; echo "${STUB_ISSUES:-[]}" ;;
  "issue create" | "issue edit")
    while (($#)); do
      [[ $1 != --body-file ]] || cat "$2" >>"$STUB_LOG"
      shift
    done ;;
  *) ;;
esac
EOF
chmod +x "$tmp/bin/gh"

# job NAME CONCLUSION [FAILED_STEP]: one element of the API's jobs array.
job() {
  jq -cn --arg n "$1" --arg c "$2" --arg s "${3:-}" '{
    name: $n, conclusion: $c, html_url: ("https://example.invalid/" + $n),
    steps: ([{name: "Build", conclusion: "success"}]
      + (if $s == "" then [] else [{name: $s, conclusion: "failure"}, {name: "Post", conclusion: "skipped"}] end))
  }'
}
# jobs JOB...: the API document.
jobs() { printf '%s\n' "$@" | jq -cs '{jobs: .}'; }

fails=0
current=ok
current_name=
case_run() {
  local name=$1 want=$2 rc=0
  shift 2
  : >"$tmp/log"
  env PATH="$tmp/bin:$PATH" GH_REPO=o/r GITHUB_RUN_ID=42 STUB_LOG="$tmp/log" "$@" \
    "$root/lib/health_issue.sh" >"$tmp/out" 2>&1 || rc=$?
  current_name=$name
  current=ok
  if ((rc != want)); then
    echo "FAIL $name: exit $rc, want $want"
    sed 's/^/    /' "$tmp/out"
    fails=$((fails + 1))
    current=bad
  fi
}
logged() {
  [[ $current == ok ]] || return 0
  if ! grep -qE -- "$1" "$tmp/log"; then
    echo "FAIL $current_name: expected '$1' in the gh log"
    sed 's/^/    /' "$tmp/log"
    fails=$((fails + 1))
    current=bad
  fi
}
not_logged() {
  [[ $current == ok ]] || return 0
  if grep -qE -- "$1" "$tmp/log"; then
    echo "FAIL $current_name: unexpected '$1' in the gh log"
    sed 's/^/    /' "$tmp/log"
    fails=$((fails + 1))
    current=bad
  fi
}
done_case() { [[ $current != ok ]] || echo "ok   $current_name"; }

readonly WRITES='gh issue (create|edit|close)'
green=$(jobs "$(job "img (amd)" success)" "$(job "img (arm)" success)" "$(job report success)")
open7='[{"number":7,"title":"main: img"},{"number":8,"title":"main: other"}]'

case_run "all green without an issue writes nothing" 0 STUB_JOBS="$green"
not_logged "$WRITES"
done_case

case_run "all green closes the image's issue" 0 STUB_JOBS="$green" STUB_ISSUES="$open7"
logged "gh issue close 7 "
not_logged "gh issue (create|edit|close 8)"
done_case

case_run "one failing architecture opens an issue naming runner and step" 0 \
  STUB_JOBS="$(jobs "$(job "img (amd)" success)" "$(job "img (arm)" failure Scan)")"
logged "gh issue create --title main: img "
logged "^- arm: failure at Scan, "
not_logged "^- amd:"
done_case

# A job that hits its timeout is cancelled and never ran a reporting step.
case_run "a cancelled architecture counts as failing" 0 \
  STUB_JOBS="$(jobs "$(job "img (amd)" cancelled Test)" "$(job "img (arm)" success)")"
logged "gh issue create --title main: img "
logged "^- amd: cancelled at Test, "
done_case

case_run "a failing image with an open issue updates it" 0 STUB_ISSUES="$open7" \
  STUB_JOBS="$(jobs "$(job "img (amd)" failure Build)" "$(job "img (arm)" success)")"
logged "gh issue edit 7 "
not_logged "gh issue (create|close)"
done_case

case_run "images are reported independently" 0 STUB_ISSUES="$open7" \
  STUB_JOBS="$(jobs "$(job "img (amd)" failure Scan)" "$(job "other (amd)" success)")"
logged "gh issue edit 7 "
logged "gh issue close 8 "
done_case

case_run "failing jobs API leaves the issues untouched" 1 STUB_API_FAILS=1 STUB_ISSUES="$open7"
not_logged "$WRITES"
done_case

case_run "failing issue list leaves the issues untouched" 1 STUB_LIST_FAILS=1 \
  STUB_JOBS="$(jobs "$(job "img (amd)" failure Scan)")"
not_logged "$WRITES"
done_case

# Image jobs that never started (plan failed) leave nothing to judge.
case_run "a run without image jobs is an error, not healthy" 1 STUB_ISSUES="$open7" \
  STUB_JOBS="$(jobs "$(job plan failure Checkout)" "$(job report success)")"
not_logged "$WRITES"
done_case

if ((fails > 0)); then
  echo "$fails health issue stub test(s) failed"
  exit 1
fi
echo "all health issue stub tests passed"
