#!/usr/bin/env bash
# Builds what send.sh posts: message.json, no-banner.json and fallback.json in
# $RUNNER_TEMP. Runs in a checkout of the announced repository, with its tag
# fetched; the inputs come as the environment variables announce.yml sets.
set -e

# Chosen here rather than with `cond && a || b` in the env block:
# that idiom falls through to the real channel whenever the test
# chat secret is empty.
if [ "$CHAT" = test ]; then chat_id="$TELEGRAM_TEST_CHAT_ID"; else chat_id="$TELEGRAM_CHAT_ID"; fi
if [ -z "$TELEGRAM_BOT_TOKEN" ] || [ -z "$chat_id" ]; then
  echo "::notice::No bot token or chat id secret for this target; the message is built but not sent"
elif [ "$DRY_RUN" != true ]; then
  echo "send=true" >> "$GITHUB_OUTPUT"
fi

version="${TAG#"$TAG_PREFIX"}"
version="${version#v}"
subject=""
repo_url="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY"
if [ "$NOTES_SOURCE" = changelog ]; then
  notes_url="$repo_url/blob/$TAG/$CHANGELOG_PATH"
else
  notes_url="$repo_url/releases/tag/$TAG"
fi
if [ "$NOTES_SOURCE" = changelog ]; then
  # Read at the tag, not from the checked-out branch: a manual run
  # may be on a later commit whose changelog has moved on.
  git show "$TAG:$CHANGELOG_PATH" > "$RUNNER_TEMP/notes.txt" \
    || { echo "::error::$CHANGELOG_PATH does not exist at $TAG"; exit 1; }
  if ! grep -Eq "^##[[:space:]]+\[?v?${version//./\\.}\]?([[:space:]]|$)" "$RUNNER_TEMP/notes.txt"; then
    echo "::warning::$CHANGELOG_PATH has no section for $version; announcing it without notes"
  fi
else
  # A lightweight tag has no message of its own: for-each-ref would
  # give the commit's, which are not release notes.
  if [ "$(git cat-file -t "refs/tags/$TAG")" != tag ]; then
    echo "::warning::$TAG is a lightweight tag; announcing it without notes"
    : > "$RUNNER_TEMP/notes.txt"
  else
    subject="$(git for-each-ref --format='%(contents:subject)' "refs/tags/$TAG")"
    git for-each-ref --format='%(contents:body)' "refs/tags/$TAG" > "$RUNNER_TEMP/notes.txt"
  fi
fi

# An external banner (a generated social card, say) wins over the
# repository's. Its placeholders are filled here, in bash, so the
# same value works as one organization variable for every repository.
# Otherwise Telegram fetches the repository's banner, linked at the
# tag rather than at main: a later redesign must not change an old
# post. Telegram keeps its own copy once sent, so an external image
# changing later does not touch old posts either.
banner_url=""
if [ -n "$BANNER_URL" ]; then
  banner_url="$BANNER_URL"
  banner_url="${banner_url//\{repo\}/${GITHUB_REPOSITORY#*/}}"
  banner_url="${banner_url//\{owner\}/${GITHUB_REPOSITORY%%/*}}"
  banner_url="${banner_url//\{version\}/$version}"
  banner_url="${banner_url//\{minor\}/$(cut -d. -f1,2 <<< "$version")}"
  banner_url="${banner_url//\{tag\}/$TAG}"
elif git cat-file -e "refs/tags/$TAG:$BANNER_PATH" 2>/dev/null; then
  banner_url="https://raw.githubusercontent.com/$GITHUB_REPOSITORY/$TAG/$BANNER_PATH"
fi

args=(
  --arg mode "$NOTES_SOURCE"
  --arg chat_id "$chat_id"
  --arg tag "$TAG"
  --arg version "$version"
  --arg minor "$(cut -d. -f1,2 <<< "$version")"
  --arg subject "${subject:-$TAG}"
  --arg repo_url "$repo_url"
  --arg notes_url "$notes_url"
  --arg changelog_path "$CHANGELOG_PATH"
  --arg project_name "$PROJECT_NAME"
  --arg install_title "$INSTALL_TITLE"
  --arg install_command "$INSTALL_COMMAND"
  --arg install_language "$INSTALL_LANGUAGE"
  --argjson buttons "$BUTTONS"
  --arg banner_url "$banner_url"
  --arg footer "$FOOTER"
  --arg fold "$FOLD"
  --arg message_thread_id "$MESSAGE_THREAD_ID"
  --arg disable_notification "$DISABLE_NOTIFICATION"
  --arg protect_content "$PROTECT_CONTENT"
)
# Rich messages take up to 32768 characters and 500 blocks; the jq program
# cuts the notes until both fit, so a runaway changelog cannot lose the
# announcement, and links the full notes. The head only stops jq from
# slurping something absurd.
render() {
  head -c 2000000 "$RUNNER_TEMP/notes.txt" \
    | jq -R -s -f "$(dirname "$0")/announce.jq" "${args[@]}" "$@"
}
render > "$RUNNER_TEMP/message.json"
# What Telegram is sent if it refuses the message as built: the same one
# without its banner, then plain text.
jq '.rich_message.blocks |= map(select(.type != "photo"))' "$RUNNER_TEMP/message.json" > "$RUNNER_TEMP/no-banner.json"
render --arg output plain > "$RUNNER_TEMP/fallback.json"
# chat_id is a secret, so it shows as *** here.
jq . "$RUNNER_TEMP/message.json"
