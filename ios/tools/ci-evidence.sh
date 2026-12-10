#!/bin/zsh
# Waits for the screenshots and logs GitHub's CI publishes for the checked-out
# commit, on the branch ci-evidence/<branch>, then extracts them.
#
#   ios/tools/ci-evidence.sh <branch> <folder> [seconds to wait, default 540]
#
# It fetches every 30 seconds until the newest evidence names HEAD, extracts it
# into <folder> and prints STATUS (commit, run, branch, outcome). If time runs
# out it prints WAITING and exits 2: run it again. A run takes 15 to 25
# minutes. Fetching a public repository needs no sign-in; set SPINE_REMOTE to
# fetch from somewhere other than origin.
branch=$1 out=$2 max=${3:-540}
if [[ -z $branch || -z $out ]]; then print "usage: ios/tools/ci-evidence.sh <branch> <folder> [seconds]"; exit 64; fi
sha=$(git rev-parse HEAD) || exit 1
remote=${SPINE_REMOTE:-origin}
export GIT_SSH_COMMAND=${GIT_SSH_COMMAND:-"ssh -o BatchMode=yes -o ConnectTimeout=20"}
start=$SECONDS
while (( SECONDS - start < max )); do
  if git fetch -q "$remote" "ci-evidence/$branch" 2>/dev/null; then
    if [[ $(git log -1 --format=%s FETCH_HEAD) == *$sha* ]]; then
      mkdir -p "$out" && git archive FETCH_HEAD | tar -x -C "$out" || exit 1
      print "EVIDENCE READY in $out"
      cat "$out/STATUS"
      exit 0
    fi
  fi
  sleep 30
done
print "WAITING: no evidence for $sha after $max seconds yet. Run this again."
exit 2
