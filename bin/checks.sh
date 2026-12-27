#!/bin/bash
# Pure check selection and readiness helpers shared by bin/lib.sh (the merge gate) and bin/ticket-detail.sh
# (the read-only ready state), so both judge the same required check set with the same per-name rule.
# Defines functions only; it reads no file and changes nothing, so a read-only command can source it safely.
# Callers set CHECKS_RE (the policy checksRe regex) and REQUIRED_COUNT (the minimum number of required check names).
# shellcheck disable=SC2034 # CHECKS_RE and REQUIRED_COUNT are read by the functions below
# checks_by_name: reads cr_checks JSON on stdin and prints one line per distinct check name matching CHECKS_RE as
# "<state><TAB><name>", sorted by name. A name is pending while any run of that name is pending; otherwise the state
# of the newest started run by at. An older failure followed by a newer pass is a pass and an older pass that finished
# late cannot hide a newer failure. Runs without an ordering timestamp (null, absent, or the zero timestamp) cannot be
# ordered, so a mix of terminal states among them fails closed: fail when any run failed, otherwise other, never a pass
# picked by list position. Equal timestamped runs with conflicting states fail closed the same way, while runs that all
# agree keep that state. Printing the closed state first lets callers detect fail with an anchored grep even when a
# check name contains spaces, commas or "=".
checks_by_name() {
  jq -r --arg re "$CHECKS_RE" '
    def at_key: (.at // "") | if . == "0001-01-01T00:00:00Z" then "" else . end;
    def closed_state($runs):
      ($runs | map({state: .state, key: at_key})) as $r
      | ($r | map(.state) | unique) as $states
      | if ($states | length) == 1 then $states[0]
        elif ($r | any(.key == "")) then
          (if ($states | index("fail")) != null then "fail" else "other" end)
        else
          ($r | max_by(.key)) as $newest
          | if ($r | map(select(.key == $newest.key)) | map(.state) | unique | length) > 1 then
              (if ($states | index("fail")) != null then "fail" else "other" end)
            else $newest.state end
        end;
    [.[] | select(.name | test($re))]
    | sort_by(.name)
    | group_by(.name)[]
    | . as $runs
    | (if ($runs | any(.state == "pending" and (.queued != true))) then "pending"
       elif ($runs | any(.state == "pending")) then "queued"
       else closed_state($runs) end) as $state
    | "\($state)\t\(.[0].name)"'
}
# checks_ok LINES: green when every per-name line from checks_by_name is pass and at least requiredCheckCount names
# exist. FACTORY_ALLOW_NO_CHECKS=1 keeps its escape hatch for an empty list and for a shortfall; an empty list without
# it fails.
checks_ok() { # LINES
  local lines=$1 need=$REQUIRED_COUNT
  if [ -z "$lines" ]; then [ "${FACTORY_ALLOW_NO_CHECKS:-}" = 1 ]; return; fi
  [ "$(printf '%s\n' "$lines" | wc -l | tr -d ' ')" -ge "$need" ] || [ "${FACTORY_ALLOW_NO_CHECKS:-}" = 1 ] || return 1
  ! printf '%s\n' "$lines" | grep -qv $'^pass\t'
}
