---
name: commit
description: Stage and commit changes with a clear, concise commit message.
argument-hint: [optional message hint]
allowed-tools: Bash(git *)
---

# Commit

Create a commit for the current changes.

## Steps

1. Run `git status` (without `-uall`) to see untracked and modified files.
2. Run `git diff` and `git diff --cached` to understand staged and unstaged changes.
3. Run `git log --oneline -5` to see recent commit style.
4. **Run the specs affected by your changes** (`bundle exec rspec spec/path/to/changed_spec.rb`) to verify they don't break anything. If any test fails, fix it first.
5. **Run linters on changed files before staging:**
   - Ruby files: `bundle exec rubocop --force-exclusion -a <files>`
   - JS/TS files: `npm run lint-fast -- --max-warnings 0 --fix --no-warn-ignored <files>`
   - TypeScript type check: `npx tsc --noEmit` (required, catches type errors that eslint skips)
   - CSS/SCSS/JSON/MD files: `npx prettier --write <files>`
   - SVG files: `npx svgo --multipass <files>`
   - Fix any lint errors or type errors before proceeding. Do not commit code that fails linting or type checking.
6. Stage the relevant files by name — avoid `git add -A` or `git add .`.
7. Write a commit message and commit.

If `$ARGUMENTS` is provided, use it as a hint for the message.

## Commit message rules

- Use the imperative mood ("Add", "Fix", "Remove", not "Added", "Fixes", "Removed").
- Be concise: one short sentence, ideally under 50 characters.
- Do NOT use conventional commit prefixes (no `feat:`, `fix:`, `chore:`, etc.).
- End the message with the AI provenance trailers from CONTRIBUTING.md ("AI provenance"), after a blank line: `AI-Model:` (your exact model id), `AI-Provider:` (who serves it), and one `AI-Prompt:` per prompt that led to this commit, in order and in the user's words.
- Prompts are published. Replace names, emails, phone numbers, customer or financial detail and secrets with `[redacted]`; if a prompt is mostly such detail, summarise it and start the line with `(summarised)`.
- Do NOT add a `Co-Authored-By` trailer for a model or a tool: `AI-Model` already names it. `Co-authored-by:` is for people, such as a fork contributor.
- Focus on **what** changed and **why**, not how.
- If a second line is needed for context, keep it brief.

## Example with trailers

```
Keep the receipt preview's styles inside an iframe

AI-Model: claude-opus-5-5
AI-Provider: Anthropic
AI-Prompt: Opening the Receipt tab restyles the whole editor, fix it.
```

## Examples of good subjects

- `Prevent discount code from being cleared on edit`
- `Add integration test for offer code persistence`
- `Remove unused legacy export helper`
- `Fix thumbnail missing in upsell insert`

$ARGUMENTS
