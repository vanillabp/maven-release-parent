"""Tests of 'release-versions.sh commit-is-green'. They run the script as a release does, in a
small Git repository and against a local server which answers like the GitHub API.

Run them with: python3 .github/scripts/test_commit_is_green.py
"""
import json
import os
import subprocess
import tempfile
import threading
import unittest
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "release-versions.sh")
RELEASE = ".github/workflows/release.yaml"
BUILD = ".github/workflows/publish-snapshots.yaml"
NIGHTLY = ".github/workflows/nightly.yaml"
OWN_RUN = 1
ALL_TESTS = ("publish-snapshots.yaml",)


class GitHub(BaseHTTPRequestHandler):
    def do_GET(self):
        test = self.server.test
        url = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(url.query)
        path = url.path.removeprefix("/repos/vanillabp/example/")
        test.asked.append(path)
        code = test.http_error.get(path)
        if code:
            return self.answer(code, {"message": "no"})
        if path == f"actions/runs/{OWN_RUN}":
            return self.answer(200, test.runs[0])
        if path == "actions/runs" and query["head_sha"] == [test.commit]:
            key, entries = "workflow_runs", test.runs
        elif path == f"commits/{test.commit}/check-runs" and query["filter"] == ["latest"]:
            key, entries = "check_runs", test.checks
        elif path == f"commits/{test.commit}/status":
            key, entries = "statuses", test.statuses
        else:
            return self.answer(404, {"message": "Not Found"})
        size, page = int(query["per_page"][0]), int(query["page"][0])
        # 'state' of the status answer is 'pending' when there is no status at all
        self.answer(200, {"total_count": len(entries) + test.lost, "state": "pending",
                          key: entries[(page - 1) * size:page * size]})

    def answer(self, code, body):
        content = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def log_message(self, *_):
        pass


class CommitIsGreen(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = directory.name
        self.git("init", "-q", "-b", "main")
        self.commit = self.new_commit()
        for workflow in (BUILD, NIGHTLY):
            self.workflow_file(os.path.basename(workflow))
        self.runs, self.checks, self.statuses = [], [], []
        self.asked, self.http_error, self.lost = [], {}, 0
        self.run_of(RELEASE, "workflow_dispatch", "in_progress", "")
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), GitHub)
        self.server.test = self
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def git(self, *arguments):
        return subprocess.run(
            ["git", "-c", "user.name=test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
             *arguments], cwd=self.directory, check=True, capture_output=True, text=True).stdout.strip()

    def new_commit(self):
        self.git("commit", "-q", "--allow-empty", "-m", "test")
        return self.git("rev-parse", "HEAD")

    def run_of(self, workflow, event, status="completed", conclusion="success", jobs=None, branch="main"):
        """A workflow run with one check run, or with the given ones: (name, status, conclusion)."""
        number = len(self.runs) + 1
        name = os.path.basename(workflow).removesuffix(".yaml")
        link = f"https://github.com/vanillabp/example/actions/runs/{number}"
        self.runs.append({
            "id": number, "name": name, "path": workflow, "event": event, "status": status,
            "conclusion": conclusion, "check_suite_id": 1000 + number, "head_branch": branch,
            "html_url": link, "run_started_at": f"2026-01-01T00:00:{number:02}Z"})
        for job, (job_name, job_status, job_conclusion) in enumerate(
                [("job", status, conclusion)] if jobs is None else jobs):
            self.checks.append({
                "name": job_name, "status": job_status, "conclusion": job_conclusion,
                "check_suite": {"id": 1000 + number}, "html_url": f"{link}/job/{job}"})

    def green_build(self):
        self.run_of(BUILD, "push")

    def ask(self, *arguments, **environment):
        return subprocess.run(
            ["bash", SCRIPT, "commit-is-green", *arguments], cwd=self.directory, capture_output=True,
            text=True, timeout=60,
            env={"PATH": os.environ["PATH"], "GITHUB_API_URL": f"http://127.0.0.1:{self.server.server_port}",
                 "GITHUB_REPOSITORY": "vanillabp/example", "GITHUB_SHA": self.commit,
                 "GITHUB_RUN_ID": str(OWN_RUN), "GITHUB_REF_NAME": "main", "GITHUB_REF_TYPE": "branch",
                 "GH_TOKEN": "token", **environment})

    def released(self, *arguments, **environment):
        result = self.ask(*(arguments or ALL_TESTS), **environment)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def refused(self, *messages, arguments=None, **environment):
        result = self.ask(*(ALL_TESTS if arguments is None else arguments), **environment)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        for message in messages:
            self.assertIn(message, result.stderr)

    def test_a_green_build_is_released(self):
        self.green_build()
        self.released()

    def test_skipped_and_neutral_jobs_count_as_passed(self):
        self.run_of(BUILD, "push", jobs=[("build", "completed", "success"), ("a", "completed", "skipped"),
                                         ("b", "completed", "neutral")])
        self.released()

    def test_a_red_build_is_refused_with_its_name_and_link(self):
        self.run_of(BUILD, "push", conclusion="failure")
        self.refused("publish-snapshots / job (failure)", "/actions/runs/2/job/0", "Fix the red build first")

    def test_every_other_end_of_a_build_is_red(self):
        for conclusion in ("cancelled", "timed_out", "action_required", "stale", "startup_failure", "", None):
            with self.subTest(conclusion):
                del self.runs[1:], self.checks[1:]
                self.run_of(BUILD, "push", conclusion=conclusion)
                self.refused("Fix the red build first")

    def test_a_running_build_is_refused_with_its_name_and_link(self):
        for conclusion in ("", None):
            with self.subTest(conclusion):
                del self.runs[1:], self.checks[1:]
                self.run_of(BUILD, "push", "in_progress", conclusion)
                self.refused("publish-snapshots / job (in_progress)", "/actions/runs/2/job/0", "Wait until it is green")

    def test_a_build_which_waits_for_its_turn_has_no_check_run_and_is_refused(self):
        self.run_of(".github/workflows/table.yaml", "push")
        self.run_of(BUILD, "push", "pending", "", jobs=[])
        self.refused("publish-snapshots (pending)", "/actions/runs/3", "Wait until it is green")

    def test_a_build_cancelled_while_it_waited_is_refused(self):
        self.run_of(".github/workflows/table.yaml", "push")
        self.run_of(BUILD, "push", conclusion="cancelled", jobs=[])
        self.refused("publish-snapshots (cancelled)", "/actions/runs/3")

    def test_a_red_job_which_may_fail_does_not_count(self):
        self.run_of(BUILD, "push", jobs=[("build", "completed", "success"), ("preview", "completed", "failure")])
        self.released()

    def test_a_red_run_names_its_red_jobs_only(self):
        self.run_of(BUILD, "push", conclusion="failure",
                    jobs=[("build", "completed", "success"), ("native", "completed", "failure")])
        self.refused("publish-snapshots / native (failure)")
        self.assertNotIn("publish-snapshots / build", self.ask(*ALL_TESTS).stderr)

    def test_a_red_run_without_a_red_job_is_refused_with_its_own_link(self):
        self.run_of(BUILD, "push", conclusion="startup_failure", jobs=[("build", "completed", "success")])
        self.refused("publish-snapshots (startup_failure)", "/actions/runs/2")

    def test_no_check_at_all_is_refused(self):
        self.runs[:], self.checks[:] = self.runs[:1], []
        self.refused("has not passed all tests", "wait until they are green")

    def test_the_run_of_the_release_itself_is_no_green_build(self):
        self.refused("has not passed all tests")
        self.run_of(RELEASE, "workflow_dispatch")
        self.refused("has not passed all tests")

    def test_a_job_which_only_reports_is_no_green_build(self):
        self.run_of(".github/workflows/nightly-issue.yaml", "workflow_run")
        self.refused("has not passed all tests")

    def test_a_skipped_build_is_no_green_build(self):
        self.run_of(BUILD, "push", conclusion="skipped")
        self.refused("has not passed all tests")

    def test_a_green_build_on_any_branch_is_released(self):
        self.run_of(BUILD, "push", branch="hotfix")
        self.released(GITHUB_REF_NAME="hotfix")

    def test_a_run_started_by_hand_or_by_a_schedule_is_a_green_build(self):
        for event in ("workflow_dispatch", "schedule"):
            with self.subTest(event):
                del self.runs[1:], self.checks[1:]
                self.run_of(BUILD, event, branch="hotfix")
                self.released(GITHUB_REF_NAME="hotfix")

    def test_the_run_of_a_pull_request_is_no_green_build(self):
        self.run_of(BUILD, "pull_request")
        self.refused("has not passed all tests")

    def test_another_green_workflow_is_no_green_build(self):
        self.run_of(NIGHTLY, "push")
        self.refused("has not passed all tests")

    def test_one_green_workflow_of_those_named_is_enough(self):
        self.run_of(NIGHTLY, "schedule")
        self.released("publish-snapshots.yaml", "nightly.yaml")

    def test_a_missing_build_tells_how_to_start_the_first_workflow_named(self):
        self.refused("gh workflow run nightly.yaml -R vanillabp/example --ref hotfix",
                     "nightly.yaml or publish-snapshots.yaml",
                     arguments=["nightly.yaml", "publish-snapshots.yaml"], GITHUB_REF_NAME="hotfix")

    def test_the_run_of_a_pull_request_which_is_red_is_refused(self):
        self.green_build()
        self.run_of(NIGHTLY, "pull_request", conclusion="failure")
        self.refused("nightly / job (failure)")

    def test_an_earlier_release_of_the_commit_which_failed_does_not_count(self):
        self.green_build()
        self.run_of(RELEASE, "workflow_dispatch", conclusion="failure")
        self.released()

    def test_a_red_nightly_is_refused(self):
        self.green_build()
        self.run_of(NIGHTLY, "schedule", conclusion="failure")
        self.refused("nightly / job (failure)")

    def test_a_red_nightly_does_not_count_after_a_green_one(self):
        self.green_build()
        self.run_of(NIGHTLY, "schedule", conclusion="failure")
        self.run_of(NIGHTLY, "workflow_dispatch")
        self.released()

    def test_a_green_nightly_does_not_cover_a_red_one_after_it(self):
        self.green_build()
        self.run_of(NIGHTLY, "schedule")
        self.run_of(NIGHTLY, "workflow_dispatch", conclusion="failure")
        self.refused("nightly / job (failure)")

    def test_a_run_started_by_hand_does_not_cover_a_red_push(self):
        self.run_of(BUILD, "push", conclusion="failure")
        self.run_of(BUILD, "workflow_dispatch")
        self.refused("publish-snapshots / job (failure)")

    def workflow_file(self, name):
        os.makedirs(os.path.join(self.directory, ".github/workflows"), exist_ok=True)
        with open(os.path.join(self.directory, ".github/workflows", name), "w"):
            pass

    def test_a_workflow_which_is_left_out_does_not_count(self):
        self.green_build()
        for status, conclusion in (("completed", "failure"), ("in_progress", "")):
            with self.subTest(status):
                del self.runs[2:], self.checks[2:]
                self.run_of(NIGHTLY, "schedule", status, conclusion)
                self.refused("nightly / job")
                self.released("--without", "nightly.yaml", *ALL_TESTS)

    def test_leaving_out_a_workflow_hides_no_other_one(self):
        self.run_of(BUILD, "push", conclusion="failure")
        self.refused("Fix the red build first", arguments=["--without", "nightly.yaml", *ALL_TESTS])

    def test_a_workflow_which_is_left_out_is_no_green_build(self):
        self.green_build()
        self.refused("has not passed all tests", arguments=["--without", "publish-snapshots.yaml", "nightly.yaml"])

    def test_naming_a_workflow_which_does_not_exist_is_refused(self):
        self.green_build()
        for arguments in (["other.yaml"], ["--without", "other.yaml", *ALL_TESTS]):
            with self.subTest(arguments):
                self.refused("other.yaml", "no such file", arguments=arguments)

    def test_naming_no_workflow_is_refused(self):
        self.green_build()
        for arguments in ([], ["--without", "nightly.yaml"], [*ALL_TESTS, "--without"], [*ALL_TESTS, "--other"]):
            with self.subTest(arguments):
                self.refused("usage", arguments=arguments)

    def test_commit_statuses_count(self):
        self.green_build()
        for state, message in (("failure", "Fix the red build"), ("error", "Fix the red build"),
                               ("pending", "Wait until it is green")):
            self.statuses[:] = [{"context": "external", "state": state, "target_url": "https://example.com/1"}]
            with self.subTest(state):
                self.refused(f"external ({state})", "https://example.com/1", message)
        self.statuses[0]["state"] = "success"
        self.released()

    def test_a_check_run_of_another_app_counts(self):
        self.green_build()
        self.checks.append({"name": "analysis", "status": "completed", "conclusion": "failure",
                            "check_suite": {"id": 5}, "html_url": "https://example.com/2"})
        self.refused("analysis (failure)", "https://example.com/2")

    def test_a_red_check_on_the_last_page_is_found(self):
        self.green_build()
        self.checks += [{"name": f"analysis {number}", "status": "completed", "conclusion": "success",
                         "check_suite": {"id": 5}, "html_url": "https://example.com/2"} for number in range(150)]
        self.checks[-1]["conclusion"] = "failure"
        self.refused("analysis 149 (failure)")

    def test_a_list_which_is_not_complete_is_refused(self):
        self.green_build()
        self.lost = 1
        self.refused("nobody knows")

    def test_a_checkout_of_another_commit_is_refused(self):
        self.green_build()
        self.new_commit()
        self.refused("the checkout is at")

    def test_a_start_on_a_tag_is_refused(self):
        self.green_build()
        self.refused("start it on a branch", GITHUB_REF_NAME="1.0.0", GITHUB_REF_TYPE="tag")

    def test_a_release_is_refused_when_github_does_not_answer(self):
        self.green_build()
        for path in (f"actions/runs/{OWN_RUN}", "actions/runs", f"commits/{self.commit}/check-runs",
                     f"commits/{self.commit}/status"):
            for code in (403, 500):
                with self.subTest(path=path, code=code):
                    self.http_error = {path: code}
                    self.refused(f"HTTP {code}", "Cannot read from GitHub")

    def test_a_server_error_is_asked_again_and_missing_permissions_are_not(self):
        for code, times in ((500, 3), (403, 1)):
            self.asked, self.http_error = [], {"actions/runs": code}
            self.refused(f"HTTP {code}")
            self.assertEqual(self.asked.count("actions/runs"), times)

    def test_a_release_is_refused_when_github_cannot_be_reached(self):
        self.refused("Cannot read from GitHub", GITHUB_API_URL="http://127.0.0.1:1")

    def test_a_missing_token_is_refused(self):
        self.green_build()
        self.refused("GH_TOKEN", GH_TOKEN="")


if __name__ == "__main__":
    unittest.main()
