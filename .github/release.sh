#!/usr/bin/env bash
# Releases the checked-out commit as v$VERSION: an annotated tag with the
# changelog's section, the major tag (v1) moved to it, and a GitHub release.
# With DRY_RUN=true it only checks, and prints the notes. Run by release.yml.
#
# Running it again for the same commit finishes what is missing, so a failure
# between the tags and the release needs no cleaning up.
set -euo pipefail

fail() { echo "::error::$1"; exit 1; }

[[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "'$VERSION' is not a version (X.Y.Z, without the v)"
tag="v$VERSION"
major="v${VERSION%%.*}"
commit="$(git rev-parse HEAD)"

# The remote's tags, not the checkout's: they are what callers get.
remote_tags="$(git ls-remote --tags origin)"
# at <tag>: the commit it points to on the remote, or nothing. An annotated tag
# is listed twice, the second time (^{}) with its commit.
at() { awk -v ref="refs/tags/$1" '$2 == ref || $2 == ref "^{}" { sha = $1 } END { print sha }' <<< "$remote_tags"; }

released="$(at "$tag")"
if [ -n "$released" ] && [ "$released" != "$commit" ]; then
  fail "$tag already exists, at another commit ($released)"
fi
# v1 only ever moves forward: releasing 1.5.3 after 1.6.0 would take callers back.
newest="$(sed -nE "s#.*refs/tags/(${major}\.[0-9]+\.[0-9]+)\$#\1#p" <<< "$remote_tags" | sort -V | tail -n 1)"
if [ -n "$newest" ] && [ "$(printf '%s\n' "$newest" "$tag" | sort -V | tail -n 1)" != "$tag" ]; then
  fail "$tag is older than $newest"
fi

# The section between "## [X.Y.Z] - date" and the next version, or the link
# definitions at the foot, without the blank lines around it.
notes="$(awk -v heading="## [$VERSION] - " '
  index($0, heading) == 1 { inside = 1; next }
  inside && (/^## / || /^\[[^]]+\]: /) { exit }
  inside { print }' CHANGELOG.md | sed '/./,$!d')"
[ -n "$notes" ] || fail "CHANGELOG.md has no notes under '## [$VERSION] - date'"

echo "$tag and $major at $commit, with these notes:"
printf '\n%s\n\n' "$notes"
if [ "${DRY_RUN:-false}" = true ]; then echo "Dry run: nothing created"; exit 0; fi

major_at="$(at "$major")"
if [ -z "$released" ] || [ "$major_at" != "$commit" ]; then
  refs=("+$commit:refs/tags/$major")
  if [ -z "$released" ]; then
    # Verbatim, or git would take the "### Fixed" headings for comments.
    printf 'release-announce %s\n\n%s\n' "$VERSION" "$notes" | git tag -a "$tag" "$commit" --cleanup=verbatim -F -
    refs+=("refs/tags/$tag")
  fi
  # Both tags or neither, and only if nobody moved the major one meanwhile.
  git push --atomic --force-with-lease="refs/tags/$major:$major_at" origin "${refs[@]}"
fi

if gh release view "$tag" > /dev/null 2>&1; then
  echo "The GitHub release already exists"
else
  printf '%s\n' "$notes" | gh release create "$tag" --verify-tag --title "$tag" --notes-file -
fi
