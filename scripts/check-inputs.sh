#!/usr/bin/env bash
# Refuses inputs the message cannot be built or sent with. The inputs come as
# the environment variables announce.yml sets.
set -e

# A monorepo tags each package with its own prefix; the version is
# what follows it. The prefix is matched literally (quoted), and
# limited to what a tag name can hold, so it cannot widen the check.
if ! [[ "$TAG_PREFIX" =~ ^[A-Za-z0-9._/@-]*$ ]]; then
  echo "::error::tag_prefix may only hold letters, digits and . _ / @ -"
  exit 1
fi
if [[ "$TAG" != "$TAG_PREFIX"* ]] || ! [[ "${TAG#"$TAG_PREFIX"}" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::'$TAG' is not a release tag (${TAG_PREFIX}vX.Y.Z or ${TAG_PREFIX}X.Y.Z)"
  exit 1
fi
case "$NOTES_SOURCE" in tag | changelog) ;; *)
  echo "::error::notes_source must be 'tag' or 'changelog', not '$NOTES_SOURCE'"
  exit 1 ;;
esac
case "$CHAT" in announcements | test) ;; *)
  echo "::error::chat must be 'announcements' or 'test', not '$CHAT'"
  exit 1 ;;
esac
# A button is a link (http, https or tg) or a copy-to-clipboard button
# of 1-256 characters, checked with its placeholders filled in as the
# message will have them. Telegram takes 1-8 buttons in a row; a row
# given as a nested array must fit. --argjson takes exactly one JSON
# value, so anything else is refused too.
version="${TAG#"$TAG_PREFIX"}"
version="${version#v}"
if ! jq -en --argjson buttons "$BUTTONS" \
    --arg version "$version" --arg minor "$(cut -d. -f1,2 <<< "$version")" \
    --arg tag "$TAG" --arg repo_url "$GITHUB_SERVER_URL/$GITHUB_REPOSITORY" '
    def subst:
      gsub("\\{version\\}"; $version) | gsub("\\{minor\\}"; $minor)
      | gsub("\\{tag\\}"; $tag) | gsub("\\{repo_url\\}"; $repo_url);
    def filled: type == "string" and (subst | length > 0);
    def ok_button:
      type == "object"
      and (keys - ["text", "url", "copy_text", "style"] | length == 0)
      and (.text | filled)
      and ([has("url"), has("copy_text")] | map(select(.)) | length == 1)
      and (if has("url") then (.url | filled) and (.url | subst | test("^(https?|tg)://\\S+$"))
           else (.copy_text | filled) and (.copy_text | subst | length <= 256) end)
      and ((has("style") | not) or (.style | IN("primary", "success", "danger")));
    $buttons | type == "array"
    and all(.[]; ok_button or (type == "array" and length >= 1 and length <= 8 and all(.[]; ok_button)))' > /dev/null; then
  echo "::error::buttons must be a JSON array of {text, url} or {text, copy_text}, each with an optional style (primary, success or danger); a row is an array of 1-8 of them. Texts may not be empty, a url must start with http://, https:// or tg://, and copy_text holds at most 256 characters"
  exit 1
fi
case "$FOLD" in always | auto | never) ;; *)
  echo "::error::fold must be 'always', 'auto' or 'never', not '$FOLD'"
  exit 1 ;;
esac
if ! [[ "$MESSAGE_THREAD_ID" =~ ^([1-9][0-9]{0,14})?$ ]]; then
  echo "::error::message_thread_id must be a topic's number"
  exit 1
fi
# Telegram downloads the banner itself; anything but https is refused
# here rather than turning into a send failure after the release.
if [ -n "$BANNER_URL" ] && ! [[ "$BANNER_URL" =~ ^https://[^[:space:]]+$ ]]; then
  echo "::error::banner_url must be an https:// URL"
  exit 1
fi
