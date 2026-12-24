#!/usr/bin/env python3
"""python3 spec/bin/review_policy_test.py"""
import importlib.machinery
import importlib.util
import os
import unittest

PATH = os.path.join(os.path.dirname(__file__), "..", "..", "bin", "review-policy")
loader = importlib.machinery.SourceFileLoader("review_policy", PATH)
policy = importlib.util.module_from_spec(importlib.util.spec_from_loader("review_policy", loader))
loader.exec_module(policy)

HEAD = "a" * 40
WRITERS = {"gumclaw", "gianfrancopiana", "ershad"}


def decide(author="gumclaw", paths=("app/models/link.rb",), lines=10, reviews=(), body=None,
           commit_authors=None, renamed_from=None):
    files = [{"filename": p, "additions": lines, "deletions": 0} for p in paths]
    if renamed_from:
        files[0]["previous_filename"] = renamed_from
    commits = [{"author": {"login": who}} for who in (commit_authors or [author])]
    pr = {"head": {"sha": HEAD}, "user": {"login": author}, "changed_files": len(files), "commits": len(commits),
          "body": f"Premerge review: clean @ {HEAD}" if body is None else body}
    reviews = [{"user": {"login": who}, "state": state, "commit_id": sha} for who, state, sha in reviews]
    return policy.decide(pr, files, commits, reviews, WRITERS)


def approved(who, sha=HEAD):
    return (who, "APPROVED", sha)


class AgentPulls(unittest.TestCase):
    def test_small_plain_change_needs_nobody(self):
        self.assertEqual(decide()[0], "success")

    def test_needs_the_premerge_line_for_this_commit(self):
        for body in ("", "Premerge review: clean @ bbbbbbb", f"Premerge review: blocked @ {HEAD}"):
            self.assertEqual(decide(body=body)[0], "pending")

    def test_areas_that_need_the_reviewer(self):
        for path in ("app/javascript/components/Nav.tsx", "app/views/layouts/email.html.erb", "app/mailers/creator_mailer.rb",
                     "app/services/payouts_service.rb", "app/models/purchase.rb", "app/models/user.rb",
                     "app/models/user/two_factor.rb", "app/controllers/api/v2/links_controller.rb", "app/policies/link_policy.rb",
                     "app/sidekiq/post_to_webhook_worker.rb", "db/migrate/1_add.rb", "config/routes.rb",
                     ".github/workflows/tests.yml", "bin/review-policy", "Gemfile.lock", ".buildkite/pipeline.yml",
                     ".buildkite/scripts/build.sh", ".claude/settings.json", ".agents/skills/x/SKILL.md", ".npmrc",
                     "ci_scripts/install_nomad.sh", "scripts/x.sh", "patches/x.patch", "vendor/assets/x.js", "config.ru",
                     "vite.config.widget.ts"):
            state, text, ask = decide(paths=(path,))
            self.assertEqual((state, ask), ("pending", True), path)

    def test_tests_and_docs_need_nobody(self):
        for path in ("spec/models/purchase_spec.rb", "docs/payouts.md", "app/javascript/utils/price.test.ts", "README.md"):
            self.assertEqual(decide(paths=(path,), lines=900)[0], "success", path)

    def test_a_rename_out_of_a_sensitive_path_counts(self):
        self.assertEqual(decide(renamed_from="app/models/purchase.rb")[0], "pending")

    def test_large_change(self):
        self.assertEqual(decide(lines=301)[0], "pending")
        self.assertEqual(decide(paths=[f"app/models/a{i}.rb" for i in range(16)], lines=1)[0], "pending")

    def test_only_the_reviewer_on_the_head_commit_passes_a_sensitive_change(self):
        paths = ("app/models/purchase.rb",)
        self.assertEqual(decide(paths=paths, reviews=[approved("gianfrancopiana")])[0], "success")
        self.assertEqual(decide(paths=paths, reviews=[approved("ershad")])[0], "pending")
        self.assertEqual(decide(paths=paths, reviews=[approved("gianfrancopiana", "b" * 40)])[0], "pending")

    def test_changes_requested_holds(self):
        self.assertEqual(decide(reviews=[("ershad", "CHANGES_REQUESTED", "b" * 40)])[0], "pending")


class PeoplePulls(unittest.TestCase):
    def test_needs_one_approval_from_another_person(self):
        self.assertEqual(decide(author="ershad")[0], "pending")
        self.assertEqual(decide(author="ershad", reviews=[approved("ershad")])[0], "pending")
        self.assertEqual(decide(author="ershad", reviews=[approved("stranger")])[0], "pending")
        self.assertEqual(decide(author="ershad", reviews=[approved("gumclaw")])[0], "success")

    def test_agent_commits_on_a_person_branch_follow_the_agent_rule(self):
        args = dict(author="ershad", paths=("app/models/purchase.rb",), commit_authors=["ershad", "gumclaw"])
        self.assertEqual(decide(**args, reviews=[approved("gumclaw")])[0], "pending")
        self.assertEqual(decide(**args, reviews=[approved("gianfrancopiana")])[0], "success")

    def test_reviewer_cannot_approve_his_own(self):
        args = dict(author="gianfrancopiana", paths=("app/models/purchase.rb",), commit_authors=["gumclaw"])
        self.assertEqual(decide(**args)[0], "pending")
        self.assertEqual(decide(**args, reviews=[approved("ershad")])[0], "success")


if __name__ == "__main__":
    unittest.main()
