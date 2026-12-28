"""Runs main-build-issue.sh against a made-up GitHub: a 'gh' which reads and writes a JSON file.

Run it with: python3 .github/scripts/test_main_build_issue.py
"""

import json
import os
import pathlib
import subprocess
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

SCRIPT = pathlib.Path(__file__).with_name("main-build-issue.sh")

FAKE_GH = '''#!/usr/bin/env python3
import json, os, sys
path = os.environ["FAKE_GITHUB"]
data = json.load(open(path))
args = sys.argv[1:]
now = os.environ["FAKE_NOW"]

def option(name):
    return args[args.index(name) + 1] if name in args else None

def body():
    return open(option("--body-file")).read() if "--body-file" in args else option("--comment")

if args[:2] == ["issue", "list"]:
    label = option("--label")
    print(json.dumps([
        {"number": i["number"], "title": i["title"], "labels": [{"name": l} for l in i["labels"]]}
        for i in data["issues"]
        if i["open"] and (label is None or label in i["labels"])]))
elif args[:2] == ["issue", "view"]:
    issue = next(i for i in data["issues"] if i["number"] == int(args[2]))
    print(json.dumps({"body": issue["texts"][0]["body"], "createdAt": issue["texts"][0]["createdAt"],
                      "comments": issue["texts"][1:]}))
elif args[:2] == ["issue", "comment"]:
    issue = next(i for i in data["issues"] if i["number"] == int(args[2]))
    issue["texts"].append({"body": body(), "createdAt": now})
elif args[:2] == ["issue", "create"]:
    number = max([i["number"] for i in data["issues"]] + [0]) + 1
    data["issues"].append({"number": number, "title": option("--title"), "open": True,
                           "labels": [option("--label")],
                           "texts": [{"body": body(), "createdAt": now}]})
    print("https://github.com/vanillabp/demo/issues/%d" % number)
elif args[:2] == ["issue", "close"]:
    next(i for i in data["issues"] if i["number"] == int(args[2]))["open"] = False
elif args[0] == "api" and args[-1].endswith("/logs"):
    print("[ERROR] the reason")
    print("2026-12-28T17:11:08.2556675Z ##[error][ERROR]   ATest.aCase:316 expected: <1> but was: <2>")
    print("2026-12-28T17:11:09.0000000Z ##[error]Process completed with exit code 1.")
elif args[0] == "api":
    print("7\\tpublish\\thttps://github.com/vanillabp/demo/actions/runs/1/job/7")
json.dump(data, open(path, "w"))
'''


def hours_ago(hours):
    return (datetime.now(timezone.utc) - timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%SZ")


class MainBuildIssue(unittest.TestCase):

    def setUp(self):
        self.issues = []

    def night(self, number, hours, label="nightly-build", more_labels=()):
        self.issues.append({
            "number": number, "title": "The night is red", "open": True, "labels": [label, *more_labels],
            "texts": [{"body": f"red\n<!-- {label}-state: red -->", "createdAt": hours_ago(hours)}]})

    def run_ends(self, conclusion, night_label="nightly-build", workflow="Publish"):
        with tempfile.TemporaryDirectory() as directory:
            home = pathlib.Path(directory)
            (home / "gh").write_text(FAKE_GH)
            (home / "gh").chmod(0o755)
            (home / "excerpt").write_text("#!/bin/bash\ngrep -v '##\\[error\\]' \"$1\"\n")
            (home / "excerpt").chmod(0o755)
            github = home / "github.json"
            github.write_text(json.dumps({"issues": self.issues}))
            result = subprocess.run(
                ["bash", str(SCRIPT)], capture_output=True, text=True,
                env={**os.environ, "PATH": f"{home}:{os.environ['PATH']}",
                     "FAKE_GITHUB": str(github), "FAKE_NOW": hours_ago(0),
                     "GH_REPO": "vanillabp/demo", "WORKFLOW_NAME": workflow, "RUN_ID": "1",
                     "RUN_URL": "https://github.com/vanillabp/demo/actions/runs/1",
                     "RUN_CONCLUSION": conclusion, "HEAD_SHA": "abc",
                     "COMMIT_MESSAGE": "Merge pull request #5\n\nText",
                     "SERVER_URL": "https://github.com",
                     "JOB_LOG_EXCERPT": str(home / "excerpt"), "NIGHT_LABEL": night_label})
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)
            self.issues = json.loads(github.read_text())["issues"]

    def test_a_red_push_opens_an_issue_with_the_run_the_commit_and_the_reason(self):
        self.run_ends("failure")
        self.assertEqual(1, len(self.issues))
        text = self.issues[0]["texts"][0]["body"]
        self.assertEqual('Build of main: "Publish" is red after a push', self.issues[0]["title"])
        self.assertIn("actions/runs/1", text)
        self.assertIn("commit message: Merge pull request #5\n", text)
        self.assertIn("[ERROR] the reason", text)

    def test_the_reason_names_a_red_test_which_the_action_use_maven_marked(self):
        self.run_ends("failure")
        text = self.issues[0]["texts"][0]["body"]
        self.assertIn("[ERROR]   ATest.aCase:316 expected: <1> but was: <2>", text)
        self.assertNotIn("##[error]", text)

    def test_the_next_red_push_comments_on_the_open_issue(self):
        self.run_ends("failure")
        self.run_ends("failure")
        self.assertEqual(1, len(self.issues))
        self.assertEqual(2, len(self.issues[0]["texts"]))

    def test_a_green_push_comments_once_after_a_red_one_and_leaves_the_issue_open(self):
        self.run_ends("failure")
        self.run_ends("success")
        self.run_ends("success")
        self.assertEqual(2, len(self.issues[0]["texts"]))
        self.assertIn("green on main again", self.issues[0]["texts"][-1]["body"])
        self.assertTrue(self.issues[0]["open"])

    def test_a_green_push_without_an_issue_says_nothing(self):
        self.run_ends("success")
        self.assertEqual([], self.issues)

    def test_a_green_run_of_another_workflow_says_nothing(self):
        self.run_ends("failure")
        self.run_ends("success", workflow="Something else")
        self.assertEqual(1, len(self.issues[0]["texts"]))

    def test_a_cancelled_run_says_nothing(self):
        self.run_ends("cancelled")
        self.assertEqual([], self.issues)

    def test_a_red_push_joins_the_issue_of_a_night_of_the_last_24_hours(self):
        self.night(3, hours=5)
        self.run_ends("failure")
        self.assertEqual(1, len(self.issues))
        self.assertEqual(2, len(self.issues[0]["texts"]))

    def test_a_red_push_does_not_join_the_issue_of_an_older_night(self):
        self.night(3, hours=30)
        self.run_ends("failure")
        self.assertEqual(2, len(self.issues))

    def test_the_label_of_the_night_is_the_one_the_repository_names(self):
        self.night(3, hours=5, label="nightly-platform-snapshot")
        self.run_ends("failure", night_label="nightly-platform-snapshot")
        self.assertEqual(1, len(self.issues))
        self.assertEqual(2, len(self.issues[0]["texts"]))

    def test_a_red_push_does_not_join_the_issue_of_a_preview_line(self):
        self.night(3, hours=5, label="release-lines", more_labels=["preview-line"])
        self.run_ends("failure", night_label="release-lines")
        self.assertEqual(2, len(self.issues))
        self.assertEqual(1, len(self.issues[0]["texts"]))


if __name__ == "__main__":
    unittest.main()
