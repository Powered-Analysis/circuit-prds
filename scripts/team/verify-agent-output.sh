#!/usr/bin/env bash
# Post-run outcome verification for the circuit-prds agent workflows: the
# pm-revise revise + triage jobs, and prd-propagation.
#
# THE GAP THIS CLOSES: claude-code-action exits 0 whenever the agent process
# finishes, regardless of whether it produced its expected artifact - a pushed
# revision, an issue reply, or the daily propagation PR. A "green but empty"
# run is otherwise invisible: no PR/reply appears and the failure-alert step
# never fires (it only runs on failure()). This is the same DevOps pattern the
# circuit repo carries in scripts/team/verify-agent-output.sh; the modes differ
# because circuit-prds's agents differ.
#
# Runs after a *successful* agent step and, per MODE, decides whether the
# expected output materialized. On a no-op it raises a Slack alert and EXITS
# NON-ZERO so the run shows red - a green run that produced nothing is a
# failure disguised as a success (circuit's operating-agreement.md
# § Escalation). A productive run is silent (its output is visible in the run
# itself). Unlike circuit's eng-cycle, no circuit-prds agent claims an issue,
# so there is no in-progress label to un-strand - detect, alert, fail is the
# whole job.
#
# The agent's own reasoning is NOT reconstructed here: the agent steps set
# `display_report: true`, so the agent's report lands in the run's GitHub Step
# Summary (the true source); the alert links there.
#
# Read-only: uses the default GITHUB_TOKEN (pull-requests:read + issues:read) -
# it never writes any GitHub surface.
#
# Required env:
#   MODE                revise | triage | propagation
#   GH_TOKEN            pull-requests:read + issues:read
#   GITHUB_REPOSITORY   owner/repo
#   GITHUB_SERVER_URL   e.g. https://github.com
#   GITHUB_RUN_ID       for the run permalink
# Optional env:
#   SLACK_BOT_TOKEN, SLACK_CHANNEL_ID   anomaly alert (skipped if unset)
#   AGENT_RAN           when not "true", the agent step didn't run; no-op silently.
#   BRANCH_PREFIX       PR head-branch prefix the agents use (default "pm/");
#                       triage checks for a linked PR under it.
# Mode-specific env:
#   revise:  PR_NUMBER  HEAD_SHA_BEFORE  ACTIVITY_BEFORE
#   triage:  ISSUE_NUMBER  ACTIVITY_BEFORE
#   propagation: (none) - detects the prd-propagation-labeled PR
#
# Requires: gh (authenticated via GH_TOKEN), jq.
set -euo pipefail

REPO="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY not set}"
MODE="${MODE:?MODE not set (revise|triage|propagation)}"
RUN_URL="${GITHUB_SERVER_URL:-https://github.com}/${REPO}/actions/runs/${GITHUB_RUN_ID:-0}"
BRANCH_PREFIX="${BRANCH_PREFIX:-pm/}"
PROP_LABEL="prd-propagation"

# The agent step never ran (a gate/guard skipped it) - nothing to verify.
if [ "${AGENT_RAN:-}" != "true" ]; then
  echo "verify-agent-output.sh: AGENT_RAN != true - agent did not run, nothing to verify."
  exit 0
fi

alert() { # $1 = message
  if [ -n "${SLACK_BOT_TOKEN:-}" ] && [ -n "${SLACK_CHANNEL_ID:-}" ]; then
    scripts/team/slack-post.sh "$1" || true
  fi
}

# NOOP=true means the agent produced nothing; DETAIL is human-readable.
NOOP=false
DETAIL=""

case "$MODE" in
  revise)
    # A revision responds with pushed commits (head SHA moves) or a posted
    # reply. No-op only when neither changed.
    PR_NUMBER="${PR_NUMBER:?revise mode requires PR_NUMBER}"
    pr_json=$(gh pr view "$PR_NUMBER" --repo "$REPO" --json headRefOid,comments,reviews 2>/dev/null || echo '{}')
    head_now=$(echo "$pr_json" | jq -r '.headRefOid // ""')
    activity_now=$(echo "$pr_json" | jq -r '((.comments|length) + (.reviews|length)) // 0')
    if [ -n "$head_now" ] && [ "$head_now" != "${HEAD_SHA_BEFORE:-}" ]; then
      DETAIL="pushed new commits to PR #$PR_NUMBER"
    elif [ "${activity_now:-0}" -gt "${ACTIVITY_BEFORE:-0}" ]; then
      DETAIL="replied on PR #$PR_NUMBER without a doc change"
    else
      NOOP=true
      DETAIL="no new commits and no reply on PR #$PR_NUMBER"
    fi
    LABEL="PR #$PR_NUMBER"
    WF="pm-revise"
    ;;

  triage)
    # A standalone-issue response must end by commenting on the issue, and may
    # also open a pm/* PR (or file a cross-repo issue, which the prompt still
    # requires be summarized in a comment here). No-op when neither happened.
    ISSUE_NUMBER="${ISSUE_NUMBER:?triage mode requires ISSUE_NUMBER}"
    activity_now=$(gh issue view "$ISSUE_NUMBER" --repo "$REPO" --json comments --jq '.comments|length' 2>/dev/null || echo 0)
    linked_pr=$(gh pr list --repo "$REPO" --state all --search "#$ISSUE_NUMBER in:body" --json headRefName \
                  --jq "[.[] | select(.headRefName | startswith(\"$BRANCH_PREFIX\"))] | length" 2>/dev/null || echo 0)
    if [ "${activity_now:-0}" -gt "${ACTIVITY_BEFORE:-0}" ]; then
      DETAIL="responded on issue #$ISSUE_NUMBER"
    elif [ "${linked_pr:-0}" -gt 0 ]; then
      DETAIL="opened a ${BRANCH_PREFIX}* PR for issue #$ISSUE_NUMBER"
    else
      NOOP=true
      DETAIL="no comment and no PR for issue #$ISSUE_NUMBER"
    fi
    LABEL="issue #$ISSUE_NUMBER"
    WF="pm-revise (triage)"
    ;;

  propagation)
    # A propagation run's product is one open PR labeled prd-propagation. The
    # gate closes any stale PR and only proceeds when there's something to
    # reconcile, so an open labeled PR now is this run's work.
    open_pr=$(gh pr list --repo "$REPO" --state open --label "$PROP_LABEL" --json number --jq 'length' 2>/dev/null || echo 0)
    if [ "${open_pr:-0}" -gt 0 ]; then
      DETAIL="opened a $PROP_LABEL PR"
    else
      NOOP=true
      DETAIL="no $PROP_LABEL PR opened"
    fi
    LABEL=""
    WF="prd-propagation"
    ;;

  *)
    echo "verify-agent-output.sh: unknown MODE '$MODE'" >&2
    exit 1
    ;;
esac

context=""
[ -n "$LABEL" ] && context=" · $LABEL"

if [ "$NOOP" = "true" ]; then
  alert ":warning: *$WF* produced no output$context — $DETAIL. Why: see the run's Step Summary → $RUN_URL"
  echo "verify-agent-output.sh: NO-OP detected for $WF$context — $DETAIL — failing the run" >&2
  exit 1
else
  echo "verify-agent-output.sh: OK - $WF$context ($DETAIL)"
fi
