## What

## Why

## Verification

<!-- The reviewer reads this before the diff. The marker line is checked by `verification/ready`
     (bin/verification-marker-check): it names what you ran and what you saw, pinned to the head
     commit so any later push asks for it again. Documentation- and agent-skill-only diffs may
     write `Verification: exempt (<reason>) @ <head-sha>` instead. -->

Verification: verified @ <head-sha> (ran: <command or flow>; saw: <what it printed or showed>)

- ran:
- saw:
- surface (user-visible changes): <!-- video or stills, desktop + mobile, light + dark, published as a pull request artifact: gh pr-artifact publish <number> evidence.md --attach <file> -->
- not covered:

## Risk

- class: <!-- low = mergeable on green CI; high = a human merges -->
- flag / rollback:

## Stage

- [ ] Scope
- [ ] Design
- [ ] Build
- [ ] QA

<!-- The list ends at QA. Do not add Shipped, Market or Sell: the growth issue that gumclaw opens
     after the merge tracks the release and what follows it. -->

<!-- AI provenance (CONTRIBUTING.md): keep this block as the LAST lines of the description, with no
     blank lines inside it. It becomes the squash commit's trailers on main. One AI-Prompt line per
     prompt, in order; keep each line within 72 characters and continue a long prompt on lines
     that start with a space. Prompts are public: write [redacted] for names, emails, phone numbers,
     customer or financial detail and secrets. No model involved: `AI-Model: none`, nothing else. -->

AI-Model: <exact model id>
AI-Provider: <who served it>
AI-Prompt: <the prompt, as given>
