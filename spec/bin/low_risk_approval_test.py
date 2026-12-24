#!/usr/bin/env python3
"""Tests for bin/low-risk-approval, which may approve a pull request without a person.

    python3 spec/bin/low_risk_approval_test.py

low_risk_approval_pulls.json holds the file lists of real merged pull requests by gumclaw: the ones
that must be eligible and the ones that must not. GitHub is never called."""
import copy
import importlib.machinery
import importlib.util
import json
import os
import re
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
loader = importlib.machinery.SourceFileLoader("low_risk_approval", os.path.join(ROOT, "bin", "low-risk-approval"))
lra = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(lra)

POLICY = lra.load_policy()
with open(os.path.join(HERE, "low_risk_approval_pulls.json")) as handle:
    PULLS = json.load(handle)
REPO, HEAD, OLD = "antiwork/gumroad", "a" * 40, "b" * 40
AGENT = {"login": "gumclaw", "id": 265388744, "type": "User"}
PERSON = {"login": "someone", "id": 7, "type": "User"}
CLAUDE = {"login": "claude[bot]", "id": 8, "type": "Bot"}
ARTICLE = "app/views/help_center/articles/contents/_130-pdf-stamping.html.erb"
OTHER = "app/views/help_center/articles/contents/_81-custom-product-urls.html.erb"


def sides(entry):
    """The text before and after, as far as the patch shows it."""
    lines = [l for l in entry.get("patch", "").splitlines() if not l.startswith("@@")]
    return ["\n".join(l[1:] for l in lines if l[:1] in (" ", sign)) for sign in "-+"]


def facts(files=None):
    files = copy.deepcopy(files or PULLS["eligible"]["9726"]["files"])
    contents = {}
    for f in files:
        base, head = sides(f)
        contents[f["filename"]] = {"mode": 0o100644, "base_mode": 0o100644, "base": base, "head": head}
    return {
        "repo": REPO, "files": files, "contents": contents, "commenters": [CLAUDE], "pushers": [AGENT, AGENT],
        "commits": [{"sha": HEAD, "author": AGENT, "committer": AGENT, "commit": {"message": "Explain stamping"}}],
        "statuses": [{"context": "ci/green", "state": "success", "creator": {"login": "github-actions[bot]"}}],
        "pr": {"user": AGENT, "state": "open", "draft": False, "labels": [], "assignees": [AGENT],
               "requested_reviewers": [], "requested_teams": [], "commits": 1, "changed_files": len(files),
               "additions": sum(f["additions"] for f in files), "deletions": sum(f["deletions"] for f in files),
               "base": {"ref": "main", "sha": OLD, "repo": {"full_name": REPO}},
               "head": {"sha": HEAD, "ref": "gumclaw/x", "repo": {"full_name": REPO}},
               "body": f"Why.\n\nPremerge review: clean @ {HEAD}\n"}}


def edit(path=ARTICLE, status="modified", add=1, delete=1, patch="-old\n+new", **more):
    return {"filename": path, "status": status, "additions": add, "deletions": delete, "patch": patch, **more}


class RealPullRequests(unittest.TestCase):
    def test_none_went_missing(self):
        self.assertEqual((len(PULLS["eligible"]), len(PULLS["needs_a_person"])), (7, 32))

    def test_eligible(self):
        for number, pull in PULLS["eligible"].items():
            with self.subTest(number=number, title=pull["title"]):
                self.assertIsNone(lra.decide(facts(pull["files"]), POLICY))

    def test_needs_a_person(self):
        for number, pull in PULLS["needs_a_person"].items():
            with self.subTest(number=number, title=pull["title"]):
                self.assertIsNotNone(lra.file_problem(pull["files"], POLICY))

    def test_9734_help_article_with_a_commit_pushed_by_a_person(self):
        seen = facts()
        seen["commits"].append({**seen["commits"][0], "author": PERSON, "committer": PERSON})
        seen["pr"]["commits"] = 2
        self.assertIn("is not by gumclaw", lra.decide(seen, POLICY))


class Paths(unittest.TestCase):
    def test_nothing_that_runs_or_rules_is_listed(self):
        for path in ("app/models/user.rb", "app/models/help_center/articles.yml", "app/javascript/data/copy.ts",
                     "app/mailers/contacting_creator_mailer.rb", "app/controllers/api/v2/links_controller.rb",
                     "app/business/payments/payouts/payouts.rb", "db/migrate/20260101000000_x.rb", "db/schema.rb",
                     "config/routes.rb", "Gemfile", "Gemfile.lock", "package-lock.json", "Dockerfile", ".buildkite/x.sh",
                     ".github/low-risk-approval.json", ".github/workflows/low-risk-approval.yml", ".github/CODEOWNERS",
                     "CODEOWNERS", "docs/CODEOWNERS", "bin/low-risk-approval", "spec/bin/low_risk_approval_test.py",
                     ".claude/approvals.yml", ".agents/skills/verify-pr/SKILL.md", "AGENTS.md", "CONTRIBUTING.md",
                     "docs/AGENTS.md/x.rb", "docs/runbooks/non-us-refund-fee-write-offs.md", "docs/prompts/tailwindcss.md",
                     "spec/config/migration_rules_spec.rb", "spec/support/factories/users.rb", "spec/spec_helper.rb",
                     "docs/../app/x.md", "docs/a b.md", "docs/\u0430.md", "xdocs/a.md", "docs/a.md.rb",
                     "spec/controllers/logins_controller_spec.rb", "spec/services/payouts/x_spec.rb",
                     "spec/models/page_spec.rb", "docs/users.md", "docs/taxes.md", "docs/testing.md",
                     *(f"{lra.ARTICLES}/_{name}.html.erb" for name in (
                         "15-1099s", "336-singaporean-gst", "160-suspension", "196-contact-gumroad", "249-affiliate-faq",
                         "333-affiliates-on-gumroad", "66-gumroads-fees", "999-new-article",
                         "280-create-application-api"))):
            with self.subTest(path=path):
                self.assertFalse(lra.is_listed(path, POLICY))

    def test_every_listed_article_exists(self):
        self.assertEqual([n for n in POLICY["help_articles"] if not os.path.isfile(os.path.join(ROOT, lra.ARTICLES, f"_{n}.html.erb"))], [])

    def test_only_the_listed_articles_themselves(self):
        self.assertTrue(lra.is_listed(ARTICLE, POLICY))
        for path in (ARTICLE.replace("contents/", "contents/../contents/"), ARTICLE + ".rb", "x/" + ARTICLE, ARTICLE.upper(),
                     ARTICLE.replace("_130", "130"), ARTICLE.replace("stamping", "st\u0430mping")):
            with self.subTest(path=path):
                self.assertFalse(lra.is_listed(path, POLICY))


class Files(unittest.TestCase):
    def needs_person(self, *files):
        self.assertIsNotNone(lra.file_problem(list(files), POLICY), files)

    def test_plain_edit(self):
        self.assertIsNone(lra.file_problem([edit()], POLICY))

    def test_one_other_file_spoils_the_rest(self):
        self.needs_person(edit(), edit("app/models/user.rb"))

    def test_rename_into_the_list_even_with_no_lines(self):
        self.needs_person(edit(ARTICLE, "renamed", 0, 0, patch=None, previous_filename="app/models/user.rb"))
        self.needs_person(edit(ARTICLE, "renamed", 1, 1, previous_filename="app/models/user.rb"))

    def test_move_shown_as_delete_and_add(self):
        self.needs_person(edit(status="added", add=1, delete=0, patch="+a"), edit(OTHER, "removed", 0, 1, "-a"))

    def test_status_that_hides_a_mode_change_or_a_copy(self):
        for status in ("changed", "copied", "unchanged", "removed"):
            self.needs_person(edit(status=status))

    def test_change_without_a_patch(self):
        self.needs_person(edit(add=0, delete=0, patch=None))
        self.needs_person(edit(add=3000, patch=None))

    def test_size(self):
        self.assertIsNone(lra.file_problem([edit(add=200, delete=200)], POLICY))
        self.needs_person(edit(add=201, delete=200))
        self.needs_person(*[edit()] * 21)
        self.needs_person()

    def test_new_article_needs_a_person(self):
        self.needs_person(edit(status="added"))

    def test_more_removed_than_added(self):
        self.needs_person(edit(add=1, delete=2))


class Contents(unittest.TestCase):
    def problem(self, base, head):
        return lra.article_problem("x", base, head)

    def test_text_and_plain_markup(self):
        self.assertIsNone(self.problem("<p>a</p>", '<p>b <strong>c</strong> <a href="128-discount-codes">d</a></p>'))
        self.assertIsNone(self.problem("<p>a</p>", '<p>a</p><%= image_tag "help_center/a.png", alt: "A", width: 10 %>'))
        self.assertIsNone(self.problem("<p><%= link_to 'a', b %></p>", "<p>now <%= link_to 'a', b %></p>"))

    def test_code_in_the_template(self):
        for head in ("<%= User.first.email %>", "<% system('x') %>", '<%= image_tag "help_center/#{x}.png" %>',
                     '<%= image_tag "help_center/a.png", alt: "#{x}" %>', '<<%= image_tag "help_center/a.png" %>%= x %>',
                     '<%= image_tag "help_center/a.png" + x %>', "<%= x", "x %>", '<%= image_tag("https://e.com/a.png") %>'):
            with self.subTest(head=head):
                self.assertIsNotNone(self.problem("<p>a</p>", head))
        self.assertIsNotNone(self.problem("<%= a %><%= b %>", "<%= b %><%= a %>"))

    def test_markup_that_acts_or_leaves(self):
        for head in ("<script>x</script>", '<p onclick="x">a</p>', "<iframe src=x></iframe>", "<svg/onload=x>",
                     '<a href="javascript:x">a</a>', '<a href="&#106;avascript:x">a</a>', '<a href="https://evil.example">a</a>',
                     '<a href="//evil.example">a</a>', '<a href="https://gumroad.com.evil.example">a</a>',
                     '<a href="https://seller.gumroad.com/x">a</a>', '<a href="https://gumroad.com@evil.example">a</a>',
                     '<a href="/\\evil.example">a</a>', '<a href="https://gumroad.com/l/x">a</a>',
                     '<a href="https://gumroad.com/oauth/authorize?client_id=x">a</a>', '<a href="/logout">a</a>',
                     '<a href="/help/article/../../logout">a</a>', '<p style="x">a</p>', "<form action=x>", "<!-- x -->", "<!--> <script>x</script>",
                     "<![CDATA[x]]>", "<img src=x>", "<p"):
            with self.subTest(head=head):
                self.assertIsNotNone(self.problem("<p>a</p>", "<p>a</p>" + head))

    def test_contact_in_plain_text(self):
        for text in ("evil.example", "https://evil.example/x", "http://10.0.0.1", "help@evil.example", "help@evil<b>.example</b>",
                     "help&#64;evil&#46;example", "+1 (555) 010-0199", "gumroad.com.evil.example", "seller.gumroad.com"):
            with self.subTest(text=text):
                self.assertIn("contact", self.problem("<p>a</p>", f"<p>a {text}</p>") or "eligible")
        self.assertIsNone(self.problem("<p>evil.example</p>", "<p>Now evil.example</p>"))
        self.assertIsNone(self.problem("<p>a</p>", "<p>Write to support@gumroad.com. It takes 1.5 days.</p><p>Next</p>"))

    def test_code_inside_a_script_the_article_already_has(self):
        self.assertIsNotNone(self.problem("<script>a()</script>", "<script>b()</script>"))
        self.assertIsNone(self.problem("<script>a()</script>", "<p>b</p><script>a()</script>"))

    def test_symlink_submodule_and_executable(self):
        for mode in (0o120000, 0o160000, 0o100755, None):
            seen = facts()
            seen["contents"][ARTICLE]["mode"] = mode
            self.assertIn("not a plain file", lra.decide(seen, POLICY))

    def test_unreadable_file(self):
        for side in ("base", "head"):
            seen = facts()
            seen["contents"][ARTICLE][side] = None
            self.assertIn("could not be read", lra.decide(seen, POLICY))


class PeopleAndEvidence(unittest.TestCase):
    def refused(self, change, reason):
        seen = facts()
        change(seen)
        self.assertIn(reason, lra.decide(seen, POLICY) or "eligible")

    def test_clean_case(self):
        self.assertIsNone(lra.decide(facts(), POLICY))

    def test_pull_request(self):
        fork = {"full_name": "gumclaw/gumroad"}
        self.refused(lambda s: s["pr"].update(user=PERSON), "not opened by")
        self.refused(lambda s: s["pr"].update(user={**AGENT, "id": 9}), "not opened by")
        self.refused(lambda s: s["pr"].update(draft=True), "not open")
        self.refused(lambda s: s["pr"].update(state="closed"), "not open")
        self.refused(lambda s: s["pr"]["head"].update(repo=fork), "fork")
        self.refused(lambda s: s["pr"]["head"].update(repo=None), "fork")
        self.refused(lambda s: s["pr"]["base"].update(ref="other"), "does not target main")
        self.refused(lambda s: s["pr"].update(changed_files=2), "file list is incomplete")
        self.refused(lambda s: s["pr"].update(additions=999), "file list is incomplete")

    def test_a_person_has_it(self):
        self.refused(lambda s: s["pr"].update(assignees=[AGENT, PERSON]), "asked to look")
        self.refused(lambda s: s["pr"].update(requested_reviewers=[PERSON]), "asked to look")
        self.refused(lambda s: s["pr"].update(requested_teams=[{"slug": "x"}]), "asked to look")
        self.refused(lambda s: s["pr"].update(labels=[{"name": "awaiting-human"}]), "waiting for a person")
        self.refused(lambda s: s["commenters"].append(PERSON), "commented")

    def test_someone_elses_work(self):
        self.refused(lambda s: s["commits"][0].update(author=PERSON), "is not by gumclaw")
        self.refused(lambda s: s["commits"][0].update(author=None), "is not by gumclaw")
        self.refused(lambda s: s["commits"][0].update(committer=PERSON), "is not by gumclaw")
        self.refused(lambda s: s["commits"][0]["commit"].update(message="x\n\nCo-authored-by: A <a@example.com>"), "credits")
        self.refused(lambda s: s["pr"].update(commits=2), "could not all be read")
        self.refused(lambda s: s["pr"].update(body=s["pr"]["body"] + "Co-Authored-By: A <a@example.com>"), "credits")
        # A commit can carry gumclaw's name and email whoever pushed it.
        self.refused(lambda s: s["pushers"].append(PERSON), "someone else pushed")
        self.refused(lambda s: s.update(pushers=[]), "someone else pushed")

    def test_ci(self):
        self.refused(lambda s: s.update(statuses=[]), "ci/green")
        self.refused(lambda s: s["statuses"].insert(0, {**s["statuses"][0], "state": "failure"}), "ci/green")
        self.refused(lambda s: s["statuses"][0].update(creator={"login": "gumclaw"}), "ci/green")

    def test_review_line(self):
        for body in ("", None, f"Premerge review: clean @ {OLD}", "Premerge review: clean", "Premerge review: exempt (docs)",
                     f"Premerge review: blocked @ {HEAD}", f"Premerge review: clean @ {HEAD}\nPremerge review: blocked @ {HEAD}"):
            with self.subTest(body=body):
                self.refused(lambda s, b=body: s["pr"].update(body=b), "Premerge review")


class Acting(unittest.TestCase):
    def run_command(self, command, problem=None, given=(), moved=False, enabled=True, reviews=()):
        calls = []

        def gh(*args, data=None, token=None):
            calls.append((args, data, token))
            return {"head": {"sha": OLD if moved else HEAD}}

        with mock.patch.multiple(lra, gh=gh, gather=lambda *a: (facts(), problem), pages=lambda *a: list(reviews),
                                 approvals=lambda *a: list(given)), \
                mock.patch.dict(os.environ, {"APPROVER_TOKEN": "app"}), mock.patch("builtins.print"):
            os.environ.pop("GITHUB_OUTPUT", None)
            command(REPO, 1, POLICY, enabled)
        self.approved = [c for c in calls if (c[1] or {}).get("event") == "APPROVE"]
        self.dismissed = [c for c in calls if any("dismissals" in str(a) for a in c[0])]
        self.statuses = [c[1] for c in calls if (c[1] or {}).get("context") == lra.CONTEXT]

    def test_approval_names_the_commit_and_uses_the_app(self):
        self.run_command(lra.approve)
        (_, data, token), = self.approved
        self.assertEqual((data["commit_id"], token), (HEAD, "app"))
        self.assertIn("help article changes, 10 lines", data["body"])
        self.assertNotIn("\n", data["body"])

    def test_nothing_is_approved_when_off_or_refused(self):
        self.run_command(lra.approve, enabled=False)
        self.assertEqual(self.approved, [])
        self.run_command(lra.approve, problem="x")
        self.assertEqual(self.approved, [])
        self.assertIn("Needs a person: x", self.statuses[0]["description"])

    def test_daily_limit(self):
        other = {"number": 2, "review": {"state": "APPROVED", "commit": {"oid": OLD}}}
        self.run_command(lra.approve, given=[other] * 9)
        self.assertEqual(len(self.approved), 1)
        self.run_command(lra.approve, given=[other] * 10)
        self.assertEqual(self.approved, [])

    def test_already_approved(self):
        self.run_command(lra.approve, given=[{"number": 1, "review": {"state": "APPROVED", "commit": {"oid": HEAD}}}])
        self.assertEqual(self.approved, [])

    def test_push_during_the_approval_withdraws_it(self):
        ours = {"id": 5, "state": "APPROVED", "body": f"Approved {lra.REVIEW_MARK}", "user": {"type": "Bot"}}
        self.run_command(lra.approve, moved=True, reviews=[ours])
        self.assertEqual(len(self.dismissed), 1)

    def test_check_withdraws_only_its_own_approval(self):
        ours = {"id": 5, "state": "APPROVED", "body": f"Approved {lra.REVIEW_MARK}", "user": {"type": "Bot"}}
        person = {"id": 6, "state": "APPROVED", "body": lra.REVIEW_MARK, "user": {"type": "User"}}
        for case in ({"problem": "x"}, {"enabled": False}):
            self.run_command(lra.check, reviews=[ours, person], **case)
            self.assertEqual([c[0][2].split("/")[-2] for c in self.dismissed], ["5"])
        self.run_command(lra.check, reviews=[ours, person])
        self.assertEqual(self.dismissed, [])

    def test_status_never_looks_like_a_failure(self):
        for case in ({"problem": "x" * 300}, {"enabled": False}, {}):
            self.run_command(lra.check, **case)
            self.assertEqual({s["state"] for s in self.statuses}, {"success"})
            self.assertLessEqual(len(self.statuses[0]["description"]), 140)


class Workflow(unittest.TestCase):
    """The safety of the workflow is in what it does not do."""

    def setUp(self):
        with open(os.path.join(ROOT, ".github", "workflows", "low-risk-approval.yml")) as handle:
            self.text = "\n".join(l for l in handle.read().splitlines() if not l.lstrip().startswith("#"))

    def test_only_main_is_checked_out(self):
        self.assertEqual(self.text.count("actions/checkout@"), 3)
        self.assertEqual(re.findall(r"\n\s+ref: (.*)", self.text), ["main"] * 3)

    def test_it_waits_for_no_review_app(self):
        with open(os.path.join(ROOT, "bin", "low-risk-approval")) as handle:
            self.assertNotRegex(self.text + handle.read(), r"(?i)check_run|check-runs|claude")

    def test_no_pull_request_text_reaches_a_shell(self):
        for block in re.findall(r"run: (.*(?:\n {10,}.*)*)", self.text):
            self.assertNotIn("${{", block)

    def test_the_key_is_only_in_the_protected_environment_and_behind_the_switch(self):
        approve = self.text.split("\n  approve:")[1].split("\n  daily:")[0]
        self.assertEqual(self.text.count("secrets."), approve.count("secrets."))
        self.assertIn("name: low-risk-approval", approve)
        self.assertIn("vars.LOW_RISK_APPROVAL == 'on'", approve)


if __name__ == "__main__":
    unittest.main()
