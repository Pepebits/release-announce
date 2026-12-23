#!/usr/bin/env bash
# Posts the message build-message.sh left in $RUNNER_TEMP, falling back to a
# plainer one when Telegram refuses it.
set -e

# send <method> <payload file>: true when Telegram accepted it.
# The token lives in the URL, so the URL goes to curl on stdin rather
# than on its command line: it never appears in `ps`, in a `set -x`
# trace or in a curl error message. Secrets are masked in the log
# anyway; this keeps it out of everything else.
#
# It tries again only when Telegram cannot have posted the message: no
# connection was made (curl's 5, 6, 7 and 35), or it asked to wait (429).
# After a timeout or a 5xx the message may be in the chat already, and
# curl's own --retry would post it again.
send() {
  local try code wait
  for try in 1 2 3 4; do
    rm -f "$RUNNER_TEMP/response.json"
    code=0
    printf 'url = "https://api.telegram.org/bot%s/%s"\n' "$TELEGRAM_BOT_TOKEN" "$1" \
      | curl --config - --silent --show-error --max-time 30 \
          --header 'Content-Type: application/json' \
          --data-binary "@$2" \
          --output "$RUNNER_TEMP/response.json" \
      || code=$?
    case "$code" in
      0) wait="$(jq -r 'select(.error_code == 429) | .parameters.retry_after // 5' "$RUNNER_TEMP/response.json" 2>/dev/null)" || wait="" ;;
      5 | 6 | 7 | 35) wait=5 ;;
      *) wait="" ;;
    esac
    # A wait of over a minute does not fit in the job's five.
    if [ -z "$wait" ] || [ "$wait" -gt 60 ] || [ "$try" = 4 ]; then break; fi
    sleep "$wait"
  done
  [ "$(jq -r '.ok' "$RUNNER_TEMP/response.json" 2>/dev/null)" = true ]
}
# An empty body, an HTML error page or no file at all is "no response".
reason() {
  local r
  r="$(jq -r 'select(type == "object") | "\(.error_code) \(.description)"' "$RUNNER_TEMP/response.json" 2>/dev/null)" || r=""
  echo "${r:-no response}"
}
sent() { echo "Sent as message $(jq -r '.result.message_id' "$RUNNER_TEMP/response.json")"; }

refused() { [ "$(jq -r '.error_code' "$RUNNER_TEMP/response.json" 2>/dev/null)" = 400 ]; }

if send sendRichMessage "$RUNNER_TEMP/message.json"; then sent; exit 0; fi
first="$(reason)"
# Only a 400 is Telegram refusing this message. Anything else (an
# outage, a revoked token, a bot removed from the chat) would fail the
# same way again, and with no answer at all the message may even have
# arrived.
if ! refused; then
  echo "::warning::Telegram announcement not sent: $first"
  exit 1
fi
# attempt <method> <payload file> <what it is>: the next, plainer
# message. Each one only follows a refusal, so a message that may have
# arrived is never followed by another.
attempt() {
  if send "$1" "$2"; then
    echo "::warning::Telegram refused the announcement ($first); sent $3 instead"
    sent; exit 0
  fi
  if ! refused; then
    echo "::warning::Telegram announcement not sent: $first; then $(reason)"
    exit 1
  fi
}
# First without the banner, the one part fetched from elsewhere; then,
# whatever else Telegram disliked, as plain text, and last without the
# buttons, which the plain text shares with the rich message.
if jq -e 'any(.rich_message.blocks[]; .type == "photo")' "$RUNNER_TEMP/message.json" > /dev/null; then
  attempt sendRichMessage "$RUNNER_TEMP/no-banner.json" "it without the banner"
fi
attempt sendMessage "$RUNNER_TEMP/fallback.json" "a plain-text one"
if jq -e 'has("reply_markup")' "$RUNNER_TEMP/fallback.json" > /dev/null; then
  jq 'del(.reply_markup)' "$RUNNER_TEMP/fallback.json" > "$RUNNER_TEMP/fallback-bare.json"
  attempt sendMessage "$RUNNER_TEMP/fallback-bare.json" "a plain-text one without buttons"
fi
echo "::warning::Telegram announcement not sent: $first; every fallback was refused too: $(reason)"
exit 1
