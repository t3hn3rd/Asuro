#!/bin/sh
set -eu

cd "$(git rev-parse --show-toplevel)"
head=$(git rev-parse HEAD)

branch_base() {
    if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
        git fetch --no-tags --unshallow origin >&2
    fi
    git fetch --no-tags origin "refs/heads/$1" >&2
    git merge-base "$head" FETCH_HEAD
}

case "$DRONE_BUILD_EVENT" in
    pull_request)
        base=$(branch_base "$DRONE_TARGET_BRANCH")
        ;;
    push)
        case "${DRONE_COMMIT_BEFORE:-}" in
            ""|0000000000000000000000000000000000000000)
                base=$(branch_base "$DRONE_REPO_BRANCH")
                ;;
            *)
                base=$DRONE_COMMIT_BEFORE
                if ! git cat-file -e "$base^{commit}" 2>/dev/null; then
                    git fetch --no-tags origin "$base"
                fi
                ;;
        esac
        ;;
    *) exit 0 ;;
esac

# Export only files changed in the event, using the commit contents.
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
git diff --name-only -z --no-renames --diff-filter=AMT "$base" "$head" -- src/ > "$scratch/paths"
if [ ! -s "$scratch/paths" ]; then
    printf '%s\n' 'No changed source files to check.'
    exit 0
fi
mkdir "$scratch/src"
export GIT_INDEX_FILE="$scratch/index"
git read-tree "$head"
git -c core.autocrlf=false checkout-index --stdin -z --prefix="$scratch/" < "$scratch/paths"
asuro-recipes format --check "$scratch"
