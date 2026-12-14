#!/bin/bash
# idea-plan-check.sh PLAN.json   validate one project plan, ticket fields and blocker graph.
jq -es '
  def text: type=="string" and test("\\S");
  def name: text and (test("[[:cntrl:]]")|not);
  def unique_items: length==(unique|length);
  def acyclic:
    if length==0 then true
    else [.[].ref] as $left
      | map(select(any(.blockedBy[]; . as $b | $left|index($b))))
      | if length==($left|length) then error("ticket \($left|join(", ")): blockedBy cycle") else acyclic end
    end;
  if length!=1 then error("expected one plan") else .[0] end
  | if (.project.name|name) and (.project.summary|text and length<=255) then .
    else error("invalid project name or summary") end
  | if (.milestones|type=="array" and length>=2 and length<=5 and
        all(.[]; (.name|name) and (.goal|text) and (.exitCriteria|text)) and (map(.name)|unique_items))
    then . else error("expected 2 to 5 unique milestones with goals and exit criteria") end
  | [.milestones[].name] as $names
  | .tickets
  | if type=="array" and length>0 and all(.[];type=="object")
    then . else error("expected ticket objects") end
  | map(.ref) as $refs
  | map(.title) as $titles
  | def check(field; valid): if valid then . else error("ticket \(.ref // "(missing ref)"): invalid \(field)") end;
  map(
    check("ref"; .ref as $r | ($r|name and test("^[A-Za-z0-9_-]+$")) and ($refs|indices($r)|length==1)) |
    check("title"; .title as $t | ($t|name) and ($titles|indices($t)|length==1)) |
    check("milestone"; .milestone as $m | ($m|name) and ($names|index($m)!=null)) |
    check("size"; .size|IN("XS","S","M","L")) |
    check("opsOnly"; .opsOnly|type=="boolean") |
    check("summary"; .summary|text) | check("scope"; .scope|text) | check("outOfScope"; .outOfScope|text) |
    check("acceptanceCriteria"; .acceptanceCriteria|type=="array" and length>0 and all(.[];text)) |
    check("likelyFiles"; .likelyFiles|type=="array" and all(.[];text)) |
    check("blockedBy"; .blockedBy|type=="array" and unique_items and all(.[];name) and (. - $refs == []))
  ) | acyclic
' "${1:?usage: idea-plan-check.sh PLAN.json}" >/dev/null
