@CONTRIBUTING.md

## AI provenance: every commit and every pull request

Some tools read only this file, so this rule is here in full. Before your first commit in a clone, turn the hooks on. The `commit-msg` hook then refuses a commit without the block:

```bash
git config --local core.hooksPath .githooks
```

End each commit message, and each pull request description, with this block as the very last paragraph:

```
AI-Model: <the exact model id your tool reports, such as claude-opus-5-6>
AI-Provider: <who served the model, such as Anthropic or OpenAI>
AI-Prompt: <one line per prompt, in the words that were used>
```

- Use `AI-Model: none`, and nothing else, only when no model wrote any part of the change.
- Keep each line within 72 characters. Continue a long prompt on a line that starts with a space.
- This repository is public. Replace names, emails and customer, money or legal detail in a prompt with `[redacted]`.

`provenance/ready` checks the description, and a pull request cannot merge while that check fails. The full rule is in CONTRIBUTING.md, "AI provenance".

## Mobile app

The iOS and Android app (Expo) is in `mobile/`, with its own `package.json`, lint and tests. Run its commands from `mobile/` and read `mobile/AGENTS.md`. The web lint, typecheck, tests and Docker image leave it out.

## Agent Skills

Project skills live in `.agents/skills/<name>/SKILL.md`. The `.claude/skills/<name>` entries are symlinks for Claude Code compatibility. When adding or updating a project skill, edit `.agents/skills` and keep the matching Claude symlink in place.

## Code comments

Write comments for a reader who already knows this codebase. They are a colleague, not a
student — so say the one thing the code cannot say, and stop.

Keep: the non-obvious _why_, ordering constraints, and traps that will bite the next person
to edit this. Cut: vendor or company history, anything restating the line below it, narration
of how the bug was found, and re-explanations of a named constant the reader can click
through to. If a comment runs past about three lines, ask what you would delete.

A good test: would a maintainer who knows this file find this line worth reading? If not, it
is noise — and noise is what teaches people to skip the comments that matter.

## Tax jurisdictions

Before adding a country to a tax collection list, enabling a `collect_tax_<code>` flag, or building
tax reporting for a country, read "Where Gumroad Does Not Register" in `docs/taxes.md`. Some
countries are left out on purpose, and that section says which and why.
