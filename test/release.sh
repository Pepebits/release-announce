#!/usr/bin/env bash
# Runs .github/release.sh against a local remote and a stand-in gh.
# Run from anywhere: test/release.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
fails=0
# expect <description> <command…>: the command must succeed
expect() {
  local what="$1"; shift
  if "$@" > /dev/null 2>&1; then echo "ok   release: $what"; else echo "FAIL release: $what"; fails=$((fails + 1)); fi
}

mkdir "$out/bin"
cat > "$out/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$2" in
  view) [ -e "$RELEASES/$3" ] ;;
  create) [ -z "${GH_DOWN:-}" ] && cat > "$RELEASES/$3" ;;
esac
GH
chmod +x "$out/bin/gh"
export PATH="$out/bin:$PATH" RELEASES="$out/releases"
mkdir "$RELEASES"

git init -q --bare "$out/remote.git"
git init -q "$out/repo"; cd "$out/repo"
git config user.name t; git config user.email t@example.com
git config commit.gpgsign false; git config tag.gpgsign false
git remote add origin "$out/remote.git"
cat > CHANGELOG.md <<'MD'
# Changelog

## [Unreleased]

## [1.10.0] - 2026-01-02

### Fixed

- ten

## [1.9.0] - 2026-01-01

### Added

- nine

## [1.8.0] - 2025-12-01

[1.9.0]: https://example.com
MD
git add .; git commit -qm one; first="$(git rev-parse HEAD)"

release() { VERSION="$1" "$root/.github/release.sh"; }
refused() { ! release "$1"; }
remote() { git --git-dir="$out/remote.git" "$@"; }
points() { [ "$(remote rev-parse "$1^{commit}")" = "$2" ]; }

for bad in v1.9.0 1.9 1.09.0 1.9.0-rc.1 '1.9.0;id' ''; do expect "'$bad' is refused" refused "$bad"; done
expect 'a version without a section is refused' refused 1.7.0
expect 'a version with an empty section is refused' refused 1.8.0
expect 'a dry run passes' env DRY_RUN=true VERSION=1.9.0 "$root/.github/release.sh"
expect 'and creates nothing' test -z "$(remote tag)$(ls "$RELEASES")"

expect '1.9.0 is released' release 1.9.0
expect 'v1.9.0 is annotated' test "$(remote cat-file -t v1.9.0)" = tag
expect 'its message keeps the headings' test "$(remote tag -l v1.9.0 --format='%(contents)')" = $'release-announce 1.9.0\n\n### Added\n\n- nine'
expect 'v1 points at it' points v1 "$first"
expect 'the release has the notes' test "$(cat "$RELEASES/v1.9.0")" = $'### Added\n\n- nine'
expect 'releasing it again changes nothing' release 1.9.0

git commit -q --allow-empty -m two; second="$(git rev-parse HEAD)"
expect 'the same version at another commit is refused' refused 1.9.0
expect 'v1 stays' points v1 "$first"
expect 'a failed GitHub release is an error' env GH_DOWN=1 bash -c "! VERSION=1.10.0 '$root/.github/release.sh'"
expect 'and running it again finishes it' release 1.10.0
expect '1.10.0 comes after 1.9.0' points v1 "$second"
expect 'with its release' test -s "$RELEASES/v1.10.0"

git commit -q --allow-empty -m three
sed 's/1\.9\.0\] -/1.9.1] -/' CHANGELOG.md > c; mv c CHANGELOG.md
expect 'an older version is refused' refused 1.9.1
expect 'v1 never goes back' points v1 "$second"

if [ "$fails" -gt 0 ]; then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
