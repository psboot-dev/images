#!/bin/bash
# The bump workflow's pull request: bump-pr.sh <branch> <file> <title> <body> <workflow>...: <file> committed to
# <branch>, its pull request opened or updated, and the workflows started on it (pushes and pull requests made with the
# workflow's token start none; a dispatch does).
set -euo pipefail
branch="$1" file="$2" title="$3" body="$4"
shift 4

if git fetch -q origin "$branch" 2>/dev/null && git diff --quiet FETCH_HEAD -- "$file"; then
    echo "$branch already has this"
    exit 0
fi
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git commit -qm "$title" -- "$file"
git push -f origin "HEAD:refs/heads/$branch"
n="$(gh api "repos/$GITHUB_REPOSITORY/pulls?head=$GITHUB_REPOSITORY_OWNER:$branch&state=open" --jq '.[0].number // empty')"
if [ -z "$n" ]; then
    gh api "repos/$GITHUB_REPOSITORY/pulls" -f title="$title" -f head="$branch" -f base=main -f body="$body" --jq .html_url
else
    gh api -X PATCH "repos/$GITHUB_REPOSITORY/pulls/$n" -f title="$title" -f body="$body" --jq .html_url
fi
for w in "$@"; do
    gh api -X POST "repos/$GITHUB_REPOSITORY/actions/workflows/$w/dispatches" -f ref="$branch"
done
