#!/bin/sh
# Merge `main` into the branch of the oldest pull request that waits for auto-merge, and start its tests. The workflow
# `update_pull_requests.yml` says when and why.
set -e
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

# Merge `main` into the commit that is checked out. If the branch was stacked on a pull request that is now merged,
# `main` has the changes of that pull request as one new commit, and git would report a conflict wherever the branch
# changed the same lines again:
#
#     main     a ─────────── b, with the changes of 1 and 2
#               \
#     branch     1 ── 2 ── 3, which changes a line of 2 again
#
# So for each new commit of `main`, first merge the last commit of its pull request, which the branch may share. If
# that commit has the same files as the one of `main`, nothing of `main` is missing any more, and `--strategy ours`
# only notes that it is merged.
merge_main() {
    for merged in $(git rev-list --first-parent --reverse HEAD..origin/main); do
        head=$(gh api "repos/$GITHUB_REPOSITORY/commits/$merged/pulls" --jq ".[] | select(.merge_commit_sha == \"$merged\") | .head.sha")
        if [ -n "$head" ] && git fetch --quiet origin "$head" &&
            ! git merge-base --is-ancestor "$(git merge-base HEAD "$head")" origin/main &&
            [ "$(git rev-parse "$head^{tree}")" = "$(git rev-parse "$merged^{tree}")" ]; then
            git merge --quiet --no-edit -m "Merge main into $branch" "$head" || return 1
            git merge --quiet --no-edit -m "Merge main into $branch" --strategy ours "$merged" || return 1
        fi
    done
    git merge --quiet --no-edit -m "Merge main into $branch" origin/main
}

# The pull requests of this repository into `main` that wait for auto-merge.
waiting=$(gh api "repos/$GITHUB_REPOSITORY/pulls?base=main&state=open&sort=created&direction=asc&per_page=100" \
    --jq '.[] | select(.auto_merge != null and .head.repo.full_name == .base.repo.full_name) | "\(.number) \(.head.ref)"')

echo "$waiting" | while read -r number branch; do
    [ -n "$number" ] || continue
    git fetch --quiet origin "$branch"
    commit=$(git rev-parse FETCH_HEAD)
    # The newest result of the check `all tests`: its conclusion, `running`, or nothing if the tests never started.
    result=$(gh api "repos/$GITHUB_REPOSITORY/commits/$commit/check-runs?check_name=all%20tests" --jq '.check_runs[0] | select(. != null) | .conclusion // "running"')
    if [ -z "$result" ] && gh api "repos/$GITHUB_REPOSITORY/actions/workflows/test.yml/runs?head_sha=$commit" \
        --jq '.workflow_runs[].status' | grep -qvx completed; then
        result=running
    fi
    case "$result" in
        running) echo "$number: its tests run"; exit ;;
        success | "") ;;
        *) echo "$number: its tests failed"; continue ;;
    esac
    if git merge-base --is-ancestor origin/main "$commit"; then
        [ "$result" = success ] && { echo "$number: GitHub merges it"; exit; }
        echo "$number: its tests never started"
    else
        git checkout --quiet --detach "$commit"
        if ! merge_main; then
            echo "$number: it conflicts with main"
            git merge --abort
            continue
        fi
        # GitHub lets no job push a version of a workflow file that isn't in the repository yet. So if both the branch and
        # `main` changed the same workflow file, the user presses "Update branch".
        if ! git push origin "HEAD:refs/heads/$branch"; then
            echo "::error::Press \"Update branch\" on pull request $number: GitHub refused the push"
            continue
        fi
    fi
    # GitHub starts no workflow for a push made with the token of a job, so start the tests here.
    gh workflow run test.yml --ref "$branch"
    echo "$number: started its tests"
    exit
done
