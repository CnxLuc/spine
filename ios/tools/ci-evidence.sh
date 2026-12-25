#!/bin/zsh
# Waits for the screenshots and logs GitHub's CI publishes for the checked-out
# commit, on the branch ci-evidence/<branch>, then extracts them.
#
#   ios/tools/ci-evidence.sh <branch> <folder> [seconds to wait, default 540]
#
# It looks every 30 seconds until the newest evidence names HEAD, extracts it
# into <folder> and prints STATUS (commit, run, branch, outcome). If time runs
# out it prints WAITING and exits 2: run it again. It exits 1 if the evidence
# has no STATUS for exactly this commit, or can't be extracted. A run takes 15
# to 25 minutes, so an agent that can run it in the background should pass 2400
# and wait once. Fetching a public repository needs no sign-in; set SPINE_REMOTE
# to fetch from somewhere other than origin.
#
# Evidence is mostly screen recordings, up to hundreds of MB a run. It goes
# through a temporary folder, never this checkout's .git, which would keep
# every run's recordings long after the next run replaced them.
branch=$1 out=$2 max=${3:-540}
if [[ -z $branch || -z $out ]]; then print "usage: ios/tools/ci-evidence.sh <branch> <folder> [seconds]"; exit 64; fi
sha=$(git rev-parse HEAD) || exit 1
remote=${SPINE_REMOTE:-origin}
url=$(git remote get-url "$remote" 2>/dev/null) || url=$remote
export GIT_SSH_COMMAND=${GIT_SSH_COMMAND:-"ssh -o BatchMode=yes -o ConnectTimeout=20"}
ref=refs/heads/ci-evidence/$branch
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' INT TERM HUP
setopt pipefail
# look holds commits alone, to read whose evidence it is; all holds the files.
git init -q --bare "$tmp/look" && git init -q --bare "$tmp/all" || exit 1
start=$SECONDS seen=
while (( SECONDS - start < max )); do
  tip=$(git ls-remote "$url" "$ref" 2>/dev/null | cut -f1)
  if [[ -n $tip && $tip != $seen ]] \
    && git --git-dir="$tmp/look" fetch -q --depth 1 --filter=tree:0 "$url" "$ref" 2>/dev/null; then
    if [[ $(git --git-dir="$tmp/look" log -1 --format=%s FETCH_HEAD) == *" at $sha" ]]; then
      found=$(git --git-dir="$tmp/look" rev-parse FETCH_HEAD)
      # Another run may replace the evidence between the two downloads. If the
      # files aren't from the commit just read, look again.
      if git --git-dir="$tmp/all" fetch -q --depth 1 "$url" "$ref" 2>/dev/null \
        && [[ $(git --git-dir="$tmp/all" rev-parse FETCH_HEAD) == $found ]]; then
        report=$(git --git-dir="$tmp/all" show "$found:STATUS" 2>/dev/null)
        if ! grep -qx "commit $sha" <<< "$report"; then
          print -u2 "The evidence for $sha has no STATUS naming that commit, so it can't be trusted. Nothing was extracted."
          exit 1
        fi
        if ! { mkdir -p "$out" && git --git-dir="$tmp/all" archive "$found" | tar -x -C "$out" }; then
          print -u2 "Couldn't extract the evidence. What is in $out is incomplete."
          exit 1
        fi
        print "EVIDENCE READY in $out"
        print -r -- "$report"
        exit 0
      fi
    else
      seen=$tip
    fi
  fi
  sleep 30
done
print "WAITING: no evidence for $sha after $max seconds yet. Run this again."
exit 2
