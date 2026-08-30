#!/usr/bin/env bash
# Shared Slack helper: post a plain message, or a fallback failure alert, to the
# team channel. Used by GHA workflow failure steps and reused unmodified inside
# the PM's Fly image. Reads SLACK_BOT_TOKEN + SLACK_CHANNEL_ID from the
# environment only - never accepts them as arguments, never echoes them.
#
# Usage:
#   slack-post.sh "plain text message"
#   slack-post.sh --blocks-file path/to/blocks.json   # Block Kit payload (PM briefings)
set -euo pipefail

if [ -z "${SLACK_BOT_TOKEN:-}" ] || [ -z "${SLACK_CHANNEL_ID:-}" ]; then
  echo "slack-post.sh: SLACK_BOT_TOKEN and SLACK_CHANNEL_ID must be set" >&2
  exit 1
fi

if [ "${1:-}" = "--blocks-file" ]; then
  blocks_file="${2:?--blocks-file requires a path}"
  payload=$(jq -n --arg channel "$SLACK_CHANNEL_ID" --slurpfile blocks "$blocks_file" \
    '{channel: $channel, blocks: $blocks[0], text: "Circuit team update"}')
else
  text="${1:?usage: slack-post.sh \"message\" | --blocks-file path}"
  payload=$(jq -n --arg channel "$SLACK_CHANNEL_ID" --arg text "$text" '{channel: $channel, text: $text}')
fi

response=$(curl -sS -X POST https://slack.com/api/chat.postMessage \
  -H "Authorization: Bearer ${SLACK_BOT_TOKEN}" \
  -H 'Content-Type: application/json; charset=utf-8' \
  -d "$payload")

ok=$(echo "$response" | jq -r '.ok')
if [ "$ok" != "true" ]; then
  echo "slack-post.sh: Slack API rejected the post: $(echo "$response" | jq -r '.error')" >&2
  exit 1
fi

echo "$response" | jq -r '.ts'
