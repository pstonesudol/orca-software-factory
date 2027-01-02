#!/bin/bash
# bin/validate-policy.sh [POLICY_JSON] [--offline]
# Structural check of intake-policy.json (default: ~/.orca/software-factory/intake-policy.json). Read only: it writes nothing and
# needs only bash and jq; when merge.batch is enabled it also asks gh about the base branch rule, read only, unless --offline is
# given, which skips that probe and says in one WARN line per checked repository that the rule was not checked because of offline
# mode. Prints one PASS, WARN or FAIL line per check and a summary.
# Exit 0 = no FAIL (WARN is allowed), 1 = at least one FAIL, 2 = the file cannot be read or is not JSON.
# WARN is used for things that are normal before you have filled the policy in (unfilled <placeholders>), FAIL for settings that would
# make the factory misbehave (wrong types, a project with no repository entry, onlyIssues as a string, and so on).
OFFLINE=0; P=""
for arg in "$@"; do
  case "$arg" in
    --offline) OFFLINE=1;;
    *) P="$arg";;
  esac
done
P="${P:-$HOME/.orca/software-factory/intake-policy.json}"
VDIR="$(cd "$(dirname "$0")" && pwd)"
command -v jq >/dev/null 2>&1 || { echo "validate-policy: jq not found in PATH" >&2; exit 2; }
[ -r "$P" ] || { echo "validate-policy: cannot read $P" >&2; exit 2; }
jq -e . "$P" >/dev/null 2>&1 || { echo "FAIL  not valid JSON: $P"; exit 2; }
pass=0; warn=0; fail=0
# chk LEVEL MESSAGE JQ_EXPRESSION : PASS when the expression is true, otherwise LEVEL (WARN or FAIL)
chk() {
  if jq -e "$3" "$P" >/dev/null 2>&1; then echo "PASS  $2"; pass=$((pass+1))
  else echo "$1  $2"; if [ "$1" = FAIL ]; then fail=$((fail+1)); else warn=$((warn+1)); fi; fi
}
PH='(type=="string" and startswith("<"))'          # a string that is still a template placeholder
STRS='(type=="array" and length>0 and all(.[]; type=="string" and length>0 and ('"$PH"'|not)))'
SKIP_OK='(type=="array" and all(.[]; .=="triage" or .=="spec"))'

echo "validate-policy: $P"
chk FAIL "version is 1" '.version==1'
chk FAIL "enabled is true or false" '.enabled|type=="boolean"'
chk FAIL "dashboard, when present, is an object" '(has("dashboard")|not) or (.dashboard|type=="object")'
chk FAIL "dashboard.actions, when present, is an object" 'if (has("dashboard")|not) or (.dashboard|type!="object") or (.dashboard|has("actions")|not) then true else (.dashboard.actions|type=="object") end'
chk FAIL "dashboard.actions.settings, when present, is true or false" 'if (has("dashboard")|not) or (.dashboard|type!="object") or (.dashboard|has("actions")|not) or (.dashboard.actions|type!="object") or (.dashboard.actions|has("settings")|not) then true else (.dashboard.actions.settings|type=="boolean") end'
chk FAIL "dashboard.actions.approve, when present, is true or false" 'if (has("dashboard")|not) or (.dashboard|type!="object") or (.dashboard|has("actions")|not) or (.dashboard.actions|type!="object") or (.dashboard.actions|has("approve")|not) then true else (.dashboard.actions.approve|type=="boolean") end'
chk FAIL "dashboard.actions.release, when present, is true or false" 'if (has("dashboard")|not) or (.dashboard|type!="object") or (.dashboard|has("actions")|not) or (.dashboard.actions|type!="object") or (.dashboard.actions|has("release")|not) then true else (.dashboard.actions.release|type=="boolean") end'
chk FAIL "linear.teams: a non-empty list of real team keys" '.linear.teams|'"$STRS"
chk FAIL "linear.projects: a non-empty list of real project names" '.linear.projects|'"$STRS"
chk FAIL "linear.eligibleStates: a non-empty list" '.linear.eligibleStates|'"$STRS"
chk FAIL "linear.claimState is set" '.linear.claimState|(type=="string" and length>0)'
chk FAIL "linear.onlyIssues is a JSON list (a string such as \"ENG-1\" breaks the intake precheck)" '.linear.onlyIssues|type=="array"'
chk WARN "linear.excludedLabels contains needs-human" '.linear.excludedLabels|(type=="array" and index("needs-human")!=null)'
chk WARN "linear.excludedLabels contains plan-approval-required" '.linear.excludedLabels|(type=="array" and index("plan-approval-required")!=null)'
chk FAIL "every linear project has a repositories entry" '[.linear.projects[] as $p | .repositories[$p]] | (length>0 and all(.[]; .!=null))'
# GH='forge is "github" (default) or unset: identity is .github as owner/repo. GL='forge is "gitlab": identity is .host (a
# bare hostname, gitlab.com by default) and .project (a path, nested groups allowed, never a full URL), both validated
# strictly because they end up in glab commands and URLs. An unrecognised forge value is caught by its own check below.
GH='(.forge//"github")=="github"'
GL='(.forge//"github")=="gitlab"'
HOSTRE='^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'; PROJECTRE='^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$'
chk FAIL "every repository's forge is github or gitlab" '.repositories|all(.[]; (.forge//"github") as $f | $f=="github" or $f=="gitlab")'
chk FAIL "every github repository has github as owner/repo" '.repositories|all(.[]; ('"$GH"'|not) or (.github|(type=="string" and test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"))))'
chk WARN "repository github is not a placeholder" '.repositories|all(.[]; ('"$GH"'|not) or (.github|('"$PH"'|not)))'
chk FAIL "every gitlab repository has a valid host" '.repositories|all(.[]; ('"$GL"'|not) or ((.host//"gitlab.com")|(type=="string" and test("'"$HOSTRE"'"))))'
chk FAIL "every gitlab repository has a valid project path (nested groups allowed, never a full URL)" '.repositories|all(.[]; ('"$GL"'|not) or (.project|(type=="string" and test("'"$PROJECTRE"'"))))'
chk WARN "repository host or project is not a placeholder" '.repositories|all(.[]; ('"$GL"'|not) or ((.host//""|('"$PH"'|not)) and (.project|('"$PH"'|not))))'
chk FAIL "every repository has a path and a baseBranch" '.repositories|all(.[]; (.path|(type=="string" and length>0)) and (.baseBranch|(type=="string" and length>0)))'
chk WARN "repository path is not a placeholder" '.repositories|all(.[]; .path|('"$PH"'|not) and (contains("<")|not))'
chk FAIL "repository projects match linear.projects" '(.repositories|keys)==(.linear.projects|sort)'
chk FAIL "project names have no control characters" '.repositories|keys|all(.[]; test("[[:cntrl:]]")|not)'
chk FAIL "unique repository slugs and identities" '
  [.repositories[] | .slug // (if (.forge//"github")=="gitlab" then (.project|split("/")[-1]|ascii_downcase) else (.github|split("/")[-1]|ascii_downcase) end)] as $s |
  ($s|all(.[]; test("^[a-z0-9_][a-z0-9_.-]*$"))) and ($s|unique|length)==($s|length)
  and ([.repositories[] | if (.forge//"github")=="gitlab" then ((.host//"gitlab.com")+"/"+.project|ascii_downcase) else (.github|ascii_downcase) end]|unique|length)==($s|length)'
chk FAIL "optional merge.approval.commandByForge, if present, maps github/gitlab to non-empty strings" '
  (.merge.approval.commandByForge // {}) | to_entries | all(.[]; .value|type=="string" and length>0)'
chk FAIL "optional per-repository approval.command, if present, is a non-empty string" '
  .repositories | all(.[]; (has("approval")|not) or (.approval.command|type=="string" and length>0))'
# Resolves the same repo override > per-forge override > global command precedence as bin/lib.sh's approval_cmd(), and
# FAILs if any gitlab repository's effective command would still be a quick action (a line starting with "/"): a
# repository override or a stale global command can reintroduce "/merge" even though the plain defaults never would.
chk FAIL "no gitlab repository's effective approval command is a GitLab quick action (a line starting with /)" '
  . as $top | $top.repositories | to_entries | all(.[]; (.value.forge//"github")!="gitlab" or
    ((.value.approval.command // $top.merge.approval.commandByForge.gitlab // $top.merge.approval.command // "factory-approve") as $cmd |
      ($cmd|type=="string" and (startswith("/")|not))))'
while IFS= read -r project; do
  prefix=". as \$root | .repositories[$project] | "
  chk FAIL "$project: valid team" "$prefix"'(.team // $root.linear.teams[0]) as $t | ($t|test("^[A-Za-z0-9]+$")) and ($root.linear.teams|index($t)!=null)'
  chk FAIL "$project: checksRe is a non-empty regex" "$prefix"'.checksRe as $re | ($re|type=="string" and length>0 and (startswith("<")|not)) and (""|test($re)|type=="boolean")'
  chk FAIL "$project: requiredCheckCount is a positive integer" "$prefix"'.requiredCheckCount | type=="number" and .>=1 and .==floor'
  chk FAIL "$project: optional mergeMode is auto or onApproval" "$prefix"'(has("mergeMode")|not) or .mergeMode=="auto" or .mergeMode=="onApproval"'
  chk FAIL "$project: optional allowBotMerge is true or false" "$prefix"'(has("allowBotMerge")|not) or (.allowBotMerge|type=="boolean")'
  chk FAIL "$project: optional draftDuringQa is true or false" "$prefix"'(has("draftDuringQa")|not) or (.draftDuringQa|type=="boolean")'
  chk FAIL "$project: optional allowBotMergeLocked is true or false" "$prefix"'((has("allowBotMergeLocked")|not) or (.allowBotMergeLocked|type=="boolean"))'
  chk FAIL "$project: allowBotMergeLocked true needs an explicit allowBotMerge false" "$prefix"'if (has("allowBotMergeLocked") and .allowBotMergeLocked == true) then (has("allowBotMerge") and .allowBotMerge == false) else true end'
  chk FAIL "$project: optional testCommands is a list of strings" "$prefix"'(has("testCommands")|not) or (.testCommands|type=="array" and all(.[]; type=="string" and length>0))'
  chk FAIL "$project: optional prTitleRule is a string" "$prefix"'(has("prTitleRule")|not) or (.prTitleRule|type=="string" and length>0)'
  chk FAIL "$project: optional prScreenshots is off, ui-only or always" "$prefix"'(has("prScreenshots")|not) or (.prScreenshots|(.=="off" or .=="ui-only" or .=="always"))'
  chk FAIL "$project: optional reviewWait has checks, bots and a positive integer maxMinutes" "$prefix"'((has("reviewWait")|not) or ((.reviewWait|type=="object") and (.reviewWait.checks|'"$STRS"') and (.reviewWait.bots|'"$STRS"') and (.reviewWait.maxMinutes|(type=="number" and .>=1 and .==floor))))'
  chk FAIL "$project: optional preMergeStatus is a string" "$prefix"'(has("preMergeStatus")|not) or (.preMergeStatus|type=="string")'
  chk FAIL "$project: optional preMergeStatusLabel is a string" "$prefix"'(has("preMergeStatusLabel")|not) or (.preMergeStatusLabel|type=="string")'
  chk FAIL "$project: optional preMergeStatusWaitMinutes is a positive integer" "$prefix"'(has("preMergeStatusWaitMinutes")|not) or (.preMergeStatusWaitMinutes|(type=="number" and .>=1 and .==floor))'
  chk FAIL "$project: stages.skip is a list of only triage and spec" "$prefix"'(((.stages // {})|has("skip")|not) or (.stages.skip|'"$SKIP_OK"'))'
  chk FAIL "$project: stages.skip names no protected stage" "$prefix"'(((.stages // {})|has("skip")|not) or (.stages.skip|all(.[]; (.=="architect" or .=="dev" or .=="qa" or .=="review" or .=="fix")|not)))'
  chk FAIL "$project: optional overlap is an object" "$prefix"'(has("overlap")|not) or (.overlap|type=="object")'
  chk FAIL "$project: optional batch has boolean enabled, integer maxSize at least 2, optional checksRe and requiredCheckCount" "$prefix"'((has("batch")|not) or (((.batch|type)=="object") and (.batch.enabled|type=="boolean") and (.batch.maxSize|(type=="number" and .>=2 and .==floor)) and ((.batch|has("checksRe")|not) or (.batch.checksRe|(type=="string" and length>0))) and ((.batch|has("requiredCheckCount")|not) or (.batch.requiredCheckCount|(type=="number" and .>=1 and .==floor)))))'
  chk FAIL "$project: optional overlap.enabled is true or false" "$prefix"'(.overlap|type)!="object" or ((.overlap|has("enabled")|not) or (.overlap.enabled|type=="boolean"))'
done < <(jq -c '.repositories|keys_unsorted[]' "$P" 2>/dev/null)
chk FAIL "stages.skip, when present, is a list of only triage and spec" '((.stages // {})|has("skip")|not) or (.stages.skip|'"$SKIP_OK"')'
chk FAIL "stages.skip names no protected stage (architect, dev, qa, review, fix)" '((.stages // {})|has("skip")|not) or (.stages.skip|all(.[]; (.=="architect" or .=="dev" or .=="qa" or .=="review" or .=="fix")|not))'
chk FAIL "stages.docsOnlyLabel, when present, is a string" '((.stages // {})|has("docsOnlyLabel")|not) or (.stages.docsOnlyLabel|type=="string")'
chk FAIL "stages.shortPlanLabel, when present, is empty or a label name with no comma or control character" '((.stages // {})|has("shortPlanLabel")|not) or (.stages.shortPlanLabel|type=="string" and (length==0 or (test("[^[:space:]]") and (test(",")|not) and (test("[[:cntrl:]]")|not))))'
chk FAIL "stages.normalPlanLabel, when present, is empty or a label name with no comma or control character" '((.stages // {})|has("normalPlanLabel")|not) or (.stages.normalPlanLabel|type=="string" and (length==0 or (test("[^[:space:]]") and (test(",")|not) and (test("[[:cntrl:]]")|not))))'
chk FAIL "optional overlap, when present, is an object" '(has("overlap")|not) or (.overlap|type=="object")'
chk FAIL "optional overlap.enabled, when present, is true or false" '(.overlap|type)!="object" or ((.overlap|has("enabled")|not) or (.overlap.enabled|type=="boolean"))'
chk FAIL "optional overlap.ignore, when present, is a list of non-empty strings" '(.overlap|type)!="object" or ((.overlap|has("ignore")|not) or (.overlap.ignore|(type=="array" and all(.[]; type=="string" and length>0))))'
chk WARN "overlap.ignore is global only; a per-repository overlap.ignore is not read" '.repositories|all(.[]; (.overlap|type)!="object" or (.overlap|has("ignore")|not))'
chk FAIL "prScreenshots, when present, is off, ui-only or always" '(has("prScreenshots")|not) or (.prScreenshots|(.=="off" or .=="ui-only" or .=="always"))'
chk FAIL "merge.mode is auto or onApproval" '.merge.mode|(.=="auto" or .=="onApproval")'
chk FAIL "merge.allowBotMerge is true or false" '.merge.allowBotMerge|type=="boolean"'
chk FAIL "merge.method is squash (the only supported method)" '.merge.method=="squash"'
chk FAIL "merge.requiredCheckCount is a whole number of at least 1" '.merge.requiredCheckCount|(type=="number" and .>=1 and .==floor)'
chk FAIL "ideas.labels.needsRevision, when present, is a non-empty label name with no comma or control character" '
  (((.ideas // {}) | .labels // {}) | (has("needsRevision")|not) or (.needsRevision|type=="string" and length>0 and test("[^[:space:]]") and (test(",")|not) and (test("[[:cntrl:]]")|not)))'
chk FAIL "ideas.maxRevisions, when present, is a whole number of at least 1" '((.ideas // {})|has("maxRevisions")|not) or (.ideas.maxRevisions|(type=="number" and .>=1 and .==floor))'
chk FAIL "optional merge.reviewWait, if present, has checks, bots and a positive integer maxMinutes" '
  (((.merge // {})|has("reviewWait")|not) or ((.merge.reviewWait|type=="object") and (.merge.reviewWait.checks|'"$STRS"') and (.merge.reviewWait.bots|'"$STRS"') and (.merge.reviewWait.maxMinutes|(type=="number" and .>=1 and .==floor))))'
chk FAIL "optional merge.queue, if present, has a positive integer maxPassOvers" '
  (((.merge // {})|has("queue")|not) or (((.merge.queue|type)=="object") and (.merge.queue.maxPassOvers|(type=="number" and .>=1 and .==floor))))'
chk FAIL "optional merge.batch, if present, is an object with boolean enabled, integer maxSize at least 2, optional checksRe and requiredCheckCount" '
  (((.merge // {})|has("batch")|not) or (((.merge.batch|type)=="object") and (.merge.batch.enabled|type=="boolean") and (.merge.batch.maxSize|(type=="number" and .>=2 and .==floor)) and ((.merge.batch|has("checksRe")|not) or (.merge.batch.checksRe|(type=="string" and length>0))) and ((.merge.batch|has("requiredCheckCount")|not) or (.merge.batch.requiredCheckCount|(type=="number" and .>=1 and .==floor)))))'
chk FAIL "merge.requires is a non-empty list" '.merge.requires|(type=="array" and length>0)'
chk FAIL "watch, when present, has enabled true or false" '(has("watch")|not) or ((.watch|type=="object") and ((.watch|has("enabled")|not) or (.watch.enabled|type=="boolean")))'
chk FAIL "watch.label, when present, is a non-empty label name with no comma or control character" '(.watch|type)!="object" or ((.watch|has("label")|not) or (.watch.label|type=="string" and length>0 and test("[^[:space:]]") and (test(",")|not) and (test("[[:cntrl:]]")|not)))'
chk FAIL "watch.stateDir, when present, is a relative path inside the factory folder (no leading / and no ..)" '(.watch|type)!="object" or ((.watch|has("stateDir")|not) or (.watch.stateDir|type=="string" and length>0 and (startswith("/")|not) and (contains("..")|not)))'
chk WARN "safe default: bots do not merge (merge.allowBotMerge false)" '.merge.allowBotMerge==false'
chk WARN "safe default: merge.mode is onApproval" '.merge.mode=="onApproval"'
chk WARN "no repository overrides approval with auto" '.repositories|all(.[]; .mergeMode!="auto")'
chk WARN "if bots may merge, merge.approvedByUser holds a date, not a placeholder" '(.merge.allowBotMerge|not) or (.merge.approvedByUser|('"$PH"'|not))'
chk FAIL "limits are whole numbers of at least 1" '[.limits.maxConcurrentImplementations,.limits.maxRemediationAttempts,.limits.stageTimeoutMinutes]|all(.[]; type=="number" and .>=1 and .==floor)'
chk FAIL "limits.ciWaitMaxMinutes, when present, is a whole number of at least 1" '(.limits|has("ciWaitMaxMinutes")|not) or (.limits.ciWaitMaxMinutes|(type=="number" and .>=1 and .==floor))'
chk FAIL "limits.maxClashRounds, when present, is a whole number of at least 1" '(.limits|has("maxClashRounds")|not) or (.limits.maxClashRounds|(type=="number" and .>=1 and .==floor))'
chk FAIL "limits.maxConcurrentChecks, when present, is a whole number of at least 1" '(.limits|has("maxConcurrentChecks")|not) or (.limits.maxConcurrentChecks|(type=="number" and .>=1 and .==floor))'
chk FAIL "limits.maxContextTokens, when present, is a whole number of at least 1" '(.limits|has("maxContextTokens")|not) or (.limits.maxContextTokens|(type=="number" and .>=1 and .==floor))'
chk WARN "limits.maxContextTokens, when present, is at least 100000" '(.limits|has("maxContextTokens")|not) or (((.limits.maxContextTokens|type)=="number" and .limits.maxContextTokens>=1 and .limits.maxContextTokens==(.limits.maxContextTokens|floor)) | not) or ((.limits.maxContextTokens|type)=="number" and .limits.maxContextTokens>=100000)'
chk WARN "limits.autoExtraReviewRounds, when present, is a whole number of at least 0; any other value is read as 0" '(.limits|has("autoExtraReviewRounds")|not) or (.limits.autoExtraReviewRounds|(type=="number" and .>=0 and .==floor))'
chk FAIL "review, when present, is an object" '(has("review")|not) or (.review|type=="object")'
chk FAIL "review.shortReview, when present, is an object" 'if (has("review")|not) or (.review|type!="object") then true else ((.review|has("shortReview")|not) or (.review.shortReview|type=="object")) end'
chk FAIL "review.shortReview.enabled, when present, is true or false" 'if (has("review")|not) or (.review|type!="object") or (.review|has("shortReview")|not) or (.review.shortReview|type!="object") then true else ((.review.shortReview|has("enabled")|not) or (.review.shortReview.enabled|type=="boolean")) end'
chk FAIL "review.shortReview.maxChangedLines, when present, is a whole number of at least 1" 'if (has("review")|not) or (.review|type!="object") or (.review|has("shortReview")|not) or (.review.shortReview|type!="object") then true else ((.review.shortReview|has("maxChangedLines")|not) or (.review.shortReview.maxChangedLines|(type=="number" and .>=1 and .==floor))) end'
chk FAIL "review.shortReview.trialCount, when present, is a whole number of at least 0" 'if (has("review")|not) or (.review|type!="object") or (.review|has("shortReview")|not) or (.review.shortReview|type!="object") then true else ((.review.shortReview|has("trialCount")|not) or (.review.shortReview.trialCount|(type=="number" and .>=0 and .==floor))) end'
chk FAIL "merge.ciTotalWaitMaxMinutes, when present, is a whole number of at least 1" '(((.merge // {})|has("ciTotalWaitMaxMinutes")|not) or (.merge.ciTotalWaitMaxMinutes|(type=="number" and .>=1 and .==floor)))'
chk WARN "merge.ciTotalWaitMaxMinutes should not exceed limits.ciWaitMaxMinutes" '(((.merge // {})|has("ciTotalWaitMaxMinutes")|not) or (((.merge.ciTotalWaitMaxMinutes|type)=="number") and (.merge.ciTotalWaitMaxMinutes <= (((.limits // {})|.ciWaitMaxMinutes // 60) | if type=="number" and .>=1 and .==floor then . else 60 end))))'
chk FAIL "limits.maxHeldClaims, when present, is a whole number of at least 1" '(.limits|has("maxHeldClaims")|not) or (.limits.maxHeldClaims|(type=="number" and .>=1 and .==floor))'
chk FAIL "limits.workerSilenceMinutes, when present, is a whole number of at least 1" '(.limits|has("workerSilenceMinutes")|not) or (.limits.workerSilenceMinutes|(type=="number" and .>=1 and .==floor))'
chk FAIL "limits.workerHardCapMinutes, when present, is a whole number of at least 1" '(.limits|has("workerHardCapMinutes")|not) or (.limits.workerHardCapMinutes|(type=="number" and .>=1 and .==floor))'
chk WARN "limits.workerHardCapMinutes should be greater than limits.stageTimeoutMinutes" '(.limits|has("workerHardCapMinutes")|not) or (.limits.workerHardCapMinutes > .limits.stageTimeoutMinutes)'
chk FAIL "optional stageRouting.botReplyTimeoutMinutes is a whole number from 3 to 30" '((.stageRouting // {})|has("botReplyTimeoutMinutes")|not) or (.stageRouting.botReplyTimeoutMinutes|(type=="number" and .>=3 and .<=30 and .==floor))'
chk WARN "start small: limits.maxConcurrentImplementations is 2 or less while you test" '.limits.maxConcurrentImplementations<=2'
# models: every role needs a list of real model ids once the factory is enabled
for role in factory-lead architect spec-validator developer qa-validator code-reviewer pr-maintenance triage escalation; do
  if [ "$(jq -r '.enabled' "$P")" = "true" ]; then L=FAIL; else L=WARN; fi
  chk $L "models.$role: a non-empty list of real model ids" '.models["'"$role"'"]|'"$STRS"
done
chk FAIL "models: every entry is <provider>/<model-id>, and claude/<model> runs the worker in Claude Code" '
  (.models // {}) | to_entries | all(.[]; (.value|type)=="array" and all(.value[];
    (type=="string" and startswith("<")) or (type=="string" and test("^[A-Za-z0-9][A-Za-z0-9._@+-]*(/[A-Za-z0-9][A-Za-z0-9._:@+-]*)+$"))))'
chk WARN "ideas.models: no entry starts with claude/ (idea workers and the scorer stay on OpenCode)" '
  [(.ideas.models // {}) | to_entries[] | .value | if type=="array" then .[] else . end] |
  all(.[]; (type=="string" and startswith("claude/"))|not)'
# promptCache: a switchable prompt cache time per chosen role, global only. Later checks pass
# quietly when an earlier type check has already failed, so one wrong shape gives one FAIL.
chk FAIL "promptCache, when present, is an object" '(has("promptCache")|not) or (.promptCache|type=="object")'
chk FAIL "promptCache.ttl, when present, is an object" 'if (has("promptCache")|not) or (.promptCache|type!="object") then true else ((.promptCache|has("ttl")|not) or (.promptCache.ttl|type=="object")) end'
chk FAIL "promptCache.ttl names only architect, idea-design, spec-validator, idea-criteria, scoring-judge, code-reviewer-bot and architect-bot" 'if (has("promptCache")|not) or (.promptCache|type!="object") or (.promptCache|has("ttl")|not) or (.promptCache.ttl|type!="object") then true else (.promptCache.ttl|keys|all(.[]; .=="architect" or .=="idea-design" or .=="spec-validator" or .=="idea-criteria" or .=="scoring-judge" or .=="code-reviewer-bot" or .=="architect-bot")) end'
chk FAIL "every promptCache.ttl value is 5m or 1h" 'if (has("promptCache")|not) or (.promptCache|type!="object") or (.promptCache|has("ttl")|not) or (.promptCache.ttl|type!="object") then true else (.promptCache.ttl|all(.[]; .=="5m" or .=="1h")) end'
chk WARN "promptCache is global only; a per-repository promptCache is not read" '.repositories|all(.[]; has("promptCache")|not)'
chk WARN "no promptCache.ttl value is 5m yet, because nothing passes the setting to a worker; every worker stays on 1h" 'if (has("promptCache")|not) or (.promptCache|type!="object") or (.promptCache|has("ttl")|not) or (.promptCache.ttl|type!="object") then true else (.promptCache.ttl|[.[]|select(.=="5m")]|length)==0 end'
chk WARN "approvedByUser is a date, not a placeholder" '.approvedByUser|('"$PH"'|not)'
chk WARN "forbiddenProviders is filled in" '.forbiddenProviders|(type=="array" and all(.[]; ('"$PH"'|not)))'
chk WARN "linear.excludedProjects has no placeholder" '.linear.excludedProjects|(type=="array" and all(.[]; ('"$PH"'|not)))'
chk WARN "linear.excludedTitlePrefixes has no placeholder" '.linear.excludedTitlePrefixes|(type=="array" and all(.[]; (startswith("[TEST] or")|not)))'
# Warn when batching is enabled for a repository whose base branch still requires up to date branches.
batch_warn_strict() { # REPO BRANCH -> prints strict, loose or unknown (read only best effort, through the forge layer)
  local repo=$1 branch=$2 out
  out=$( ( # shellcheck disable=SC2034 # read by the sourced forge layer
    FORGE=github; . "$VDIR/forge.sh" >/dev/null 2>&1 || exit 1; cr_base_strict "$repo" "$branch" 2>/dev/null ) ) || out=""
  case "$out" in strict|loose|unknown) printf '%s\n' "$out";; *) echo unknown;; esac
}
while IFS= read -r PROJ; do
  BATCH_ON=$(jq -r --arg p "$PROJ" 'if ((.repositories[$p].batch // .merge.batch // null) | type) == "object" and ((.repositories[$p].batch // .merge.batch // null) | .enabled) == true then "yes" else "no" end' "$P" 2>/dev/null)
  [ "$BATCH_ON" = yes ] || continue
  B_FORGE=$(jq -r --arg p "$PROJ" '.repositories[$p].forge // "github"' "$P" 2>/dev/null)
  B_REPO=$(jq -r --arg p "$PROJ" '.repositories[$p].github // empty' "$P" 2>/dev/null)
  B_BASE=$(jq -r --arg p "$PROJ" '.repositories[$p].baseBranch // "main"' "$P" 2>/dev/null)
  B_STRICT=unknown
  if [ "$OFFLINE" = 1 ]; then
    echo "WARN  $PROJ: base branch $B_BASE rule was not checked because of offline mode"
    warn=$((warn+1))
  elif [ "$B_FORGE" = github ] && [ -n "$B_REPO" ] && command -v gh >/dev/null 2>&1; then
    B_STRICT=$(batch_warn_strict "$B_REPO" "$B_BASE")
  fi
  if [ "$B_STRICT" = strict ]; then
    echo "WARN  $PROJ: batching is enabled but base branch $B_BASE still requires branches to be up to date"
    warn=$((warn+1))
  fi
done < <(jq -r '.repositories|keys_unsorted[]' "$P" 2>/dev/null)
chk FAIL "heldAnswers, when present, is an object" '(has("heldAnswers")|not) or (.heldAnswers|type=="object")'
chk FAIL "heldAnswers.ownerOnlyTopics, when present, is a non-empty list of plain lowercase words" '(has("heldAnswers")|not) or ((.heldAnswers|type)=="object" and ((.heldAnswers|has("ownerOnlyTopics")|not) or (.heldAnswers.ownerOnlyTopics|type=="array" and length>0 and all(.[]; type=="string" and test("^[a-z][a-z-]*$")))))'
chk FAIL "scoring.enabled, when present, is true or false" '(.scoring // {}) | (has("enabled")|not) or (.enabled|type=="boolean")'
chk FAIL "scoring.combineSessions, when present, is true or false" '(.scoring // {}) | (has("combineSessions")|not) or (.combineSessions|type=="boolean")'
chk FAIL "scoring.repositories, when present, is a list of known repository names" '. as $root | ((.scoring // {}).repositories // []) as $rs | ($rs|type=="array") and ($rs|all(.[]; . as $name | (type=="string") and ($root.repositories|has($name))))'
chk FAIL "scoring.judgeModels, when present, is a non-empty list of real model ids" '(.scoring|type)!="object" or ((.scoring|has("judgeModels")|not) or (.scoring.judgeModels|'"$STRS"'))'
chk WARN "every scoring.judgeFor value is listed in scoring.judgeModels when judgeModels is present" '(.scoring|type)!="object" or ((.scoring|has("judgeModels")|not) or (((.scoring.judgeModels|type)=="array") and ((([(.scoring.judgeFor // {})[]] - .scoring.judgeModels) | length) == 0)))'
# any placeholder left anywhere except the optional scoring block
LEFT=$(jq -r 'del(.scoring)|[paths(type=="string" and startswith("<") and (startswith("<yyyy")|not)) as $p | ($p|map(tostring)|join("."))]|unique|join(", ")' "$P")
if [ -z "$LEFT" ]; then echo "PASS  no unfilled <placeholder> values (outside the optional scoring block)"; pass=$((pass+1))
else echo "WARN  unfilled <placeholder> values at: $LEFT"; warn=$((warn+1)); fi
echo "validate-policy: $pass passed, $warn warnings, $fail failed"
[ $fail = 0 ]
