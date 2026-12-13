Entered when the owner added approve-split to a spec-ready ticket (a "SPLIT <KEY>" line from bin/idea-list.sh). Run bin/idea-split.sh <KEY>.

It creates the children from the checklist as sub-issues in Todo, assigned to the owner, with the label plan-approval-required and never agent-ready. A child whose description starts with "[ops only]" also gets needs-human. It removes approve-split and comments the list.

The gate plan_approval is the owner's release: per child, remove plan-approval-required AND add agent-ready. Then the normal pipeline can claim it.
