"""Tests of 'release-versions.sh stale-releases'. They run the script as a release does, in a
small repository with POMs, against Git repositories in a directory which stand for the other
VanillaBP repositories, a local server which answers like Maven Central, and bundles of a train
in a directory.

Run them with: python3 .github/scripts/test_stale_releases.py
"""
import json
import os
import subprocess
import tempfile
import threading
import unittest
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "release-versions.sh")
PLATFORM = "vanillabp/adapter-platform-integration"
SPI = "vanillabp/spi-for-java"


class Central(BaseHTTPRequestHandler):
    def do_GET(self):
        content = self.server.test.central.get(self.path.removeprefix("/"))
        if content is None:
            self.send_response(404)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    do_HEAD = do_GET

    def log_message(self, *_):
        pass


def published_pom(group, artifact, version, repository=None, parent=None):
    scm = f"<scm><url>https://github.com/{repository}/tree/main</url></scm>" if repository else ""
    parent = ("<parent><groupId>{}</groupId><artifactId>{}</artifactId><version>{}</version></parent>"
              .format(*parent)) if parent else ""
    return (f"<project>{parent}<groupId>{group}</groupId><artifactId>{artifact}</artifactId>"
            f"<version>{version}</version>{scm}</project>").encode()


def path_of(group, artifact, version):
    return f"{group.replace('.', '/')}/{artifact}/{version}/{artifact}-{version}.pom"


class StaleReleases(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = directory.name
        self.repository = os.path.join(self.root, "example")
        self.servers = os.path.join(self.root, "github")
        self.temp = os.path.join(self.root, "runner-temp")
        self.work = os.path.join(self.temp, "release-train-work")
        os.makedirs(self.repository)
        os.makedirs(self.work)
        self.summary = os.path.join(self.root, "summary.md")
        # the platform publishes its modules with a parent which names the repository
        self.central = {
            path_of("io.vanillabp", "adapter-platform-integration", "2.0.0"):
                published_pom("io.vanillabp", "adapter-platform-integration", "2.0.0", PLATFORM),
            path_of("io.vanillabp", "vanillabp-spring-boot-support", "2.0.0"):
                published_pom("io.vanillabp", "vanillabp-spring-boot-support", "2.0.0",
                              parent=("io.vanillabp", "adapter-platform-integration", "2.0.0")),
            path_of("io.vanillabp", "spi-for-java", "2.0.0"):
                published_pom("io.vanillabp", "spi-for-java", "2.0.0", SPI),
        }
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Central)
        self.server.test = self
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        # tag 2.0.0 of the platform, then two commits on main
        self.upstream(PLATFORM, "2.0.0", ["Fix the start of a workflow", "Read a new key"])
        self.upstream(SPI, "2.0.0", [])

    def git(self, directory, *arguments):
        return subprocess.run(
            ["git", "-c", "user.name=test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
             *arguments], cwd=directory, check=True, capture_output=True, text=True).stdout.strip()

    def upstream(self, repository, tag, later, tag_name=None):
        """A repository with a commit tagged as the release and later commits on main."""
        directory = os.path.join(self.root, "work-" + repository.replace("/", "-"))
        os.makedirs(directory)
        self.git(directory, "init", "-q", "-b", "main")
        self.git(directory, "commit", "-q", "--allow-empty", "-m", f"Prepare release v{tag}")
        self.git(directory, "tag", "-a", tag_name or tag, "-m", f"Release {tag}")
        for message in later:
            self.git(directory, "commit", "-q", "--allow-empty", "-m", message)
        bare = os.path.join(self.servers, repository)
        os.makedirs(os.path.dirname(bare), exist_ok=True)
        self.git(self.root, "clone", "-q", "--bare", directory, bare)

    def release_parent(self, later):
        """The repository of the release parent. later: (message, file it changes) after 2.0.0."""
        repository = "vanillabp/maven-release-parent"
        self.central[path_of("io.vanillabp", "release-parent", "2.0.0")] = published_pom(
            "io.vanillabp", "release-parent", "2.0.0", repository)
        directory = os.path.join(self.root, "work-release-parent")
        os.makedirs(directory)
        self.git(directory, "init", "-q", "-b", "main")
        self.git(directory, "commit", "-q", "--allow-empty", "-m", "Prepare release v2.0.0")
        self.git(directory, "tag", "-a", "2.0.0", "-m", "Release 2.0.0")
        for message, name in later:
            with open(os.path.join(directory, name), "a", encoding="utf-8") as f:
                f.write(message)
            self.git(directory, "add", name)
            self.git(directory, "commit", "-q", "-m", message)
        self.git(self.root, "clone", "-q", "--bare", directory, os.path.join(self.servers, repository))

    def pom(self, properties="", dependencies="", path="pom.xml"):
        full = os.path.join(self.repository, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8") as f:
            f.write(f"""<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>io.vanillabp</groupId>
  <artifactId>camunda8-adapter</artifactId>
  <version>${{revision}}</version>
  <properties>
    <revision>2.0.1-SNAPSHOT</revision>
{properties}
  </properties>
  <dependencies>
    <dependency>
      <groupId>io.vanillabp</groupId>
      <artifactId>vanillabp-spring-boot-support</artifactId>
      <version>${{adapter-platform.version}}</version>
    </dependency>
{dependencies}
  </dependencies>
</project>
""")

    def bundle(self, repository, *published):
        """The bundle of a slot of the train, holding the given (group, artifact, version)."""
        slot = os.path.join(self.work, f"{repository.split('/')[1]}-main")
        os.makedirs(slot)
        with zipfile.ZipFile(os.path.join(slot, "central-bundle.zip"), "w") as archive:
            for group, artifact, version in published:
                archive.writestr(path_of(group, artifact, version), published_pom(group, artifact, version))
        with open(os.path.join(slot, "train.json"), "w", encoding="utf-8") as f:
            json.dump({"repository": repository.split("/")[1], "line": "main", "version": "2.0.1"}, f)

    def check(self, *arguments):
        return subprocess.run(
            ["bash", SCRIPT, "stale-releases", *arguments], cwd=self.repository, capture_output=True,
            text=True, timeout=120,
            env={"PATH": os.environ["PATH"], "HOME": self.root, "RUNNER_TEMP": self.temp,
                 "CENTRAL_URL": f"http://127.0.0.1:{self.server.server_port}",
                 "GITHUB_SERVER_URL": f"file://{self.servers}", "GITHUB_REPOSITORY": "vanillabp/camunda8-adapter",
                 "GITHUB_STEP_SUMMARY": self.summary})

    def passes(self, *arguments):
        result = self.check(*arguments)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def fails(self, *arguments):
        result = self.check(*arguments)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def summary_text(self):
        with open(self.summary, encoding="utf-8") as f:
            return f.read()

    # --- the cases of the story

    def test_an_older_release_of_a_repository_of_the_train_is_an_error(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>")
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.1"))
        output = self.fails("2.0")
        self.assertIn("::error::pom.xml: property adapter-platform.version = 2.0.0 names "
                      "io.vanillabp:vanillabp-spring-boot-support, built by vanillabp/adapter-platform-integration, "
                      "which is part of the train '2.0': its default branch has 2 commits after the tag 2.0.0", output)
        self.assertIn("Read a new key", output)
        self.assertIn("Fix the start of a workflow", output)
        self.assertIn("- **Error:** pom.xml: property adapter-platform.version", self.summary_text())

    def test_the_same_reference_in_a_single_release_is_listed(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>")
        output = self.passes()
        self.assertIn("built by vanillabp/adapter-platform-integration, which is not part of this release: "
                      "its default branch has 2 commits after the tag 2.0.0", output)
        self.assertIn("- **Listed:**", self.summary_text())

    def test_the_same_reference_in_a_train_without_the_platform_is_listed(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>")
        self.bundle(SPI, ("io.vanillabp", "spi-for-java", "2.0.1"))
        output = self.passes("2.0")
        self.assertIn("which is not part of the train '2.0': its default branch has 2 commits", output)

    def test_an_accepted_reference_is_listed_and_passes(self):
        self.pom("    <!-- stale-release: accepted, the fixes after 2.0.0 do not touch this adapter -->\n"
                 "    <adapter-platform.version>2.0.0</adapter-platform.version>")
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.1"))
        output = self.passes("2.0")
        self.assertIn("2 commits after the tag 2.0.0. Accepted: the fixes after 2.0.0 do not touch this adapter",
                      output)
        self.assertIn("- **Listed:**", self.summary_text())

    def test_an_accepted_comment_behind_the_property_on_the_same_line_counts(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>"
                 " <!-- stale-release: accepted, tested -->")
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.1"))
        self.assertIn("Accepted: tested", self.passes("2.0"))

    def test_a_comment_on_the_next_line_belongs_to_the_next_property(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>\n"
                 "    <!-- stale-release: accepted, for something else -->\n"
                 "    <other>1</other>")
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.1"))
        self.fails("2.0")

    def test_a_release_without_newer_commits_passes_silently(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>",
                 "    <dependency>\n      <groupId>io.vanillabp</groupId>\n      <artifactId>spi-for-java</artifactId>\n"
                 "      <version>2.0.0</version>\n    </dependency>")
        self.bundle(SPI, ("io.vanillabp", "spi-for-java", "2.0.1"))
        output = self.passes("2.0")
        self.assertNotIn("spi-for-java, built by", output)

    def test_a_snapshot_is_left_to_raise(self):
        self.pom("    <adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>")
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.1"))
        output = self.passes("2.0")
        self.assertIn("0 references to released io.vanillabp* versions read", output)
        self.assertFalse(os.path.exists(self.summary))

    # --- more of how it works

    def test_a_literal_version_is_found_as_well(self):
        self.pom("    <adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>",
                 "    <dependency>\n      <groupId>io.vanillabp</groupId>\n"
                 "      <artifactId>adapter-platform-integration</artifactId>\n"
                 "      <version>2.0.0</version>\n    </dependency>")
        self.bundle(PLATFORM, ("io.vanillabp", "adapter-platform-integration", "2.0.1"))
        self.assertIn("pom.xml: version of io.vanillabp:adapter-platform-integration = 2.0.0", self.fails("2.0"))

    def test_an_accepted_comment_before_a_dependency_counts(self):
        self.pom("    <adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>",
                 "    <!-- stale-release: accepted, on purpose -->\n"
                 "    <dependency>\n      <groupId>io.vanillabp</groupId>\n"
                 "      <artifactId>adapter-platform-integration</artifactId>\n"
                 "      <version>2.0.0</version>\n    </dependency>")
        self.bundle(PLATFORM, ("io.vanillabp", "adapter-platform-integration", "2.0.1"))
        self.assertIn("Accepted: on purpose", self.passes("2.0"))

    def test_a_repository_named_for_the_train_without_a_bundle_counts_as_part_of_it(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>")
        self.assertIn("which is part of the train '2.0'", self.fails("2.0", "adapter-platform-integration"))

    def test_the_version_the_train_releases_is_no_error(self):
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>")
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.0"))
        self.assertIn("released by the train '2.0': its default branch has 2 commits", self.passes("2.0"))

    def test_a_module_in_a_directory_below_is_read(self):
        self.pom("    <adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>")
        self.pom("    <adapter-platform.version>2.0.0</adapter-platform.version>", path="spring-boot/pom.xml")
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.1"))
        self.assertIn("spring-boot/pom.xml: property adapter-platform.version = 2.0.0", self.fails("2.0"))

    def test_the_tag_of_a_release_line_is_found(self):
        # a line of the Camunda 8 adapter is released as 2.0.0-8.8 under the tag 2.0.0. The
        # published POM names no repository, the table in the script does.
        self.upstream("vanillabp/camunda8-adapter", "2.0.0", ["Support a new client"])
        self.pom("    <adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>",
                 "    <dependency>\n      <groupId>io.vanillabp</groupId>\n"
                 "      <artifactId>camunda8-adapter-spring-boot</artifactId>\n"
                 "      <version>2.0.0-8.8</version>\n    </dependency>")
        result = subprocess.run(
            ["bash", SCRIPT, "stale-releases"], cwd=self.repository, capture_output=True, text=True, timeout=120,
            env={"PATH": os.environ["PATH"], "HOME": self.root, "RUNNER_TEMP": self.temp,
                 "CENTRAL_URL": f"http://127.0.0.1:{self.server.server_port}",
                 "GITHUB_SERVER_URL": f"file://{self.servers}",
                 "GITHUB_REPOSITORY": "vanillabp/business-cockpit-camunda8-adapter"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("built by vanillabp/camunda8-adapter, which is not part of this release: "
                      "its default branch has 1 commit after the tag 2.0.0", result.stdout)

    def test_an_artifact_of_the_repository_itself_is_not_reported(self):
        self.upstream("vanillabp/camunda8-adapter", "2.0.0", ["Support a new client"])
        self.pom("    <adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>",
                 "    <dependency>\n      <groupId>io.vanillabp</groupId>\n"
                 "      <artifactId>camunda8-adapter-test-support</artifactId>\n"
                 "      <version>2.0.0-8.8</version>\n    </dependency>")
        self.assertNotIn("built by vanillabp/camunda8-adapter", self.passes())

    def test_a_reference_which_cannot_be_checked_is_a_warning(self):
        self.pom("    <adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>",
                 "    <dependency>\n      <groupId>io.vanillabp</groupId>\n      <artifactId>unknown</artifactId>\n"
                 "      <version>1.0.0</version>\n    </dependency>")
        self.assertIn("::warning::Not checked: pom.xml: version of io.vanillabp:unknown = 1.0.0", self.passes())

    def test_a_missing_tag_of_a_repository_of_the_train_is_an_error(self):
        self.pom("    <adapter-platform.version>1.9.0</adapter-platform.version>")
        self.central[path_of("io.vanillabp", "vanillabp-spring-boot-support", "1.9.0")] = published_pom(
            "io.vanillabp", "vanillabp-spring-boot-support", "1.9.0", PLATFORM)
        self.bundle(PLATFORM, ("io.vanillabp", "vanillabp-spring-boot-support", "2.0.1"))
        self.assertIn("it has no tag 1.9.0", self.fails("2.0"))


    PARENT_REFERENCE = """    <dependency>
      <groupId>io.vanillabp</groupId>
      <artifactId>release-parent</artifactId>
      <version>2.0.0</version>
    </dependency>"""

    def test_a_script_of_the_release_parent_makes_no_release_older(self):
        self.release_parent([("Fix a script", "check.sh")])
        self.pom("<adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>", self.PARENT_REFERENCE)
        result = self.check()
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertNotIn("release-parent", result.stdout)

    def test_a_change_of_the_pom_of_the_release_parent_is_listed(self):
        self.release_parent([("Fix a script", "check.sh"), ("Raise a plugin", "pom.xml")])
        self.pom("<adapter-platform.version>2.0.1-SNAPSHOT</adapter-platform.version>", self.PARENT_REFERENCE)
        result = self.check()
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertIn("its default branch has 1 commit after the tag 2.0.0", result.stdout)
        self.assertIn("Raise a plugin", result.stdout)
        self.assertNotIn("Fix a script", result.stdout)


if __name__ == "__main__":
    unittest.main()
