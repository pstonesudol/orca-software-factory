#!/bin/bash
# Shared helpers for the Software Factory scripts. Source this file.
SF="$HOME/.orca/software-factory"
POL="${FACTORY_POLICY:-$SF/intake-policy.json}"
# gh and orca run through shims that rewrite em dashes and en dashes in posted text (comments, PRs, tickets, bot messages).
case ":$PATH:" in *":$SF/shim:"*) ;; *) export PATH="$SF/shim:$PATH";; esac
CLAIMS="$SF/state/claims"
LOCKS="$SF/state/locks"
TMP="$SF/tmp"
# Test hooks (never set in production): FACTORY_REPO_GH, FACTORY_CHECKS_RE, FACTORY_ALLOW_NO_CHECKS, DRY_MERGE, FACTORY_POLICY.
REPO_GH="${FACTORY_REPO_GH:-$(jq -r '.repositories["<Project Name>"].github' "$POL")}"
CHECKS_RE="${FACTORY_CHECKS_RE:-<CHECKS_RE>}"
# State an issue returns to when a claim is reset or released (first eligible state, Todo).
RESET_STATE="$(jq -r '.linear.eligibleStates[0] // "Todo"' "$POL")"
mkdir -p "$CLAIMS" "$LOCKS" "$TMP" "$SF/logs"

log() { # log ISSUE STAGE RESULT
  jq -nc --arg t "$(date -u +%FT%TZ)" --arg i "$1" --arg s "$2" --arg r "$3" \
    '{time:$t,issue:(if $i=="" then null else $i end),stage:$s,result:$r}' >> "$SF/logs/factory.jsonl"
}
now_epoch() { date -u +%s; }
iso_to_epoch() { date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null; }
policy() { jq -r "$1" "$POL"; }
# Retry a command a few times, for transient GitHub or Linear network errors.
retry() { local n=0; until "$@"; do n=$((n+1)); [ $n -ge 4 ] && return 1; sleep 5; done; }
worktree_of() { ls -d "$HOME"/orca/workspaces/<repo>/"$(echo "$1" | tr A-Z a-z)"-* 2>/dev/null | head -1; }

# Merge mode for one ticket: policy merge.mode (auto or onApproval, default auto), overridden per ticket by the Linear
# labels merge.approval.ticketLabels.forceApproval (wins on conflict) and .forceAuto. If the labels cannot be read, fail safe to onApproval.
effective_mode() { # KEY
  local labels fa fo
  fa=$(jq -r '.merge.approval.ticketLabels.forceApproval // "merge-approval-required"' "$POL"); fo=$(jq -r '.merge.approval.ticketLabels.forceAuto // "auto-merge-ok"' "$POL")
  local out; out=$(retry orca linear issue "$1" --json 2>/dev/null)
  echo "$out" | jq -e '.result.issue.identifier' >/dev/null 2>&1 || { echo onApproval; return; }   # unreadable: fail safe
  labels=$(echo "$out" | jq -r '[.result.issue.labels[].name]|join(",")')
  case ",$labels," in *",$fa,"*) echo onApproval; return;; esac
  case ",$labels," in *",$fo,"*) echo auto; return;; esac
  jq -r '.merge.mode // "auto"' "$POL"
}
ensure_label() { # REPO NAME COLOR DESCRIPTION
  gh label list -R "$1" --limit 200 --json name --jq '.[].name' 2>/dev/null | grep -qx "$2" || gh label create "$2" -R "$1" --color "$3" --description "$4" >/dev/null 2>&1
}
approval_label() { jq -r '.merge.approval.approvedLabel // "merge-approved"' "$POL"; }
awaiting_label() { jq -r '.merge.approval.awaitingLabel // "awaiting-merge-approval"' "$POL"; }
approval_cmd() { jq -r '.merge.approval.command // "/merge"' "$POL"; }
