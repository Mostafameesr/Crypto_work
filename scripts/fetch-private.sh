#!/usr/bin/env bash
set -euo pipefail
umask 077
destination=$1
pin_file=$2
requested=${SOURCE_SHA:-}
branch=${SOURCE_BRANCH:-main}
case "$branch" in
    main|feature/crypto-receiver) ;;
    *) echo "::error::Select main or feature/crypto-receiver."; exit 1 ;;
esac
[[ "$SOURCE_REPO" == "Mostafameesr/Crypto" ]] || { echo "::error::Set CRYPTO_SOURCE_REPO to the private owner/repo."; exit 1; }
[[ -z "$requested" || "$requested" =~ ^[a-f0-9]{40}$ ]] || { echo "::error::Enter an exact lowercase Git SHA."; exit 1; }
[[ "$SOURCE_TOKEN" =~ ^github_pat_[A-Za-z0-9_]+$ ]] || { echo "::error::Set CRYPTO_READ_TOKEN to a narrowly scoped read token."; exit 1; }
[[ ! -e "$destination" && ! -e "$pin_file" ]] || exit 1
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
api=https://api.github.com/repos/$SOURCE_REPO
fetch() {
    # Curl drops the Authorization header on cross-host redirects. Never use --location-trusted.
    curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 180 \
        --fail --silent --location --header "Authorization: Bearer $SOURCE_TOKEN" \
        --header "Accept: application/vnd.github+json" --output "$2" "$1"
}
if ! fetch "$api" "$scratch/repo.json" || ! fetch "$api/git/ref/heads/$branch" "$scratch/ref.json"; then
    echo "::error::The private source or branch could not be read. Check the repository and read-only token."
    exit 1
fi
SOURCE_SHA=$(jq -er '.object.sha' "$scratch/ref.json")
if ! jq -e '.private == true' "$scratch/repo.json" >/dev/null ||
   ! jq -e --arg ref "refs/heads/$branch" '.ref == $ref' "$scratch/ref.json" >/dev/null ||
   [[ ! "$SOURCE_SHA" =~ ^[a-f0-9]{40}$ || ( -n "$requested" && "$requested" != "$SOURCE_SHA" ) ]]; then
    echo "::error::The requested SHA is not the current tip of the selected private branch."
    exit 1
fi
if ! fetch "$api/tarball/$SOURCE_SHA" "$scratch/source.tar.gz"; then
    echo "::error::Could not download the pinned private snapshot."
    exit 1
fi
unset SOURCE_TOKEN
if ! python3 - "$scratch/source.tar.gz" "$scratch/extract" "$destination" >/dev/null 2>&1 <<'PY'
import shutil, sys, tarfile
from pathlib import Path
archive, root, dest = map(Path, sys.argv[1:])
root.mkdir(mode=0o700)
with tarfile.open(archive) as t:
    t.extractall(root, filter="data")
roots = list(root.iterdir())
if len(roots) != 1 or not roots[0].is_dir() or roots[0].is_symlink():
    raise ValueError("invalid archive root")
shutil.move(str(roots[0]), dest)
PY
then
    echo "::error::Could not extract the pinned private snapshot."
    exit 1
fi
printf '%s\n' "$SOURCE_SHA" > "$pin_file"
echo "Pinned private source fetched."
