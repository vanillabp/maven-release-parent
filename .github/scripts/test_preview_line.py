"""Tests that a release does not read the profile of a preview line: 'raise' and 'no-snapshots'
of release-versions.sh in a small repository with such a profile. No server is needed, because
nothing is left to ask for.

Run them with: python3 .github/scripts/test_preview_line.py
"""
import os
import subprocess
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "release-versions.sh")

POM = """<project xmlns="http://maven.apache.org/POM/4.0.0">
  <groupId>io.vanillabp.businesscockpit</groupId>
  <artifactId>businesscockpit-camunda8-adapter</artifactId>
  <version>${revision}</version>
  <properties>
    <revision>1.0.1</revision>
    <camunda8-adapter.version>2.0.1-8.10</camunda8-adapter.version>
  </properties>
  <dependencies>
    <dependency>
      <groupId>io.vanillabp</groupId>
      <artifactId>camunda8-adapter</artifactId>
      <version>${camunda8-adapter.version}</version>
    </dependency>
  </dependencies>
  <profiles>
    <profile>
      <id>line-8.11</id>
      <properties>
        <camunda8.line.preview>%s</camunda8.line.preview>
        <camunda8-adapter.version>2.0.2-8.11-SNAPSHOT</camunda8-adapter.version>
      </properties>
    </profile>
  </profiles>
</project>
"""


class PreviewLine(unittest.TestCase):
    def run_script(self, command, preview):
        with tempfile.TemporaryDirectory() as directory:
            pom = os.path.join(directory, "pom.xml")
            with open(pom, "w", encoding="utf-8") as f:
                f.write(POM % preview)
            result = subprocess.run(
                ["bash", SCRIPT, command], cwd=directory, capture_output=True, text=True, timeout=60,
                # a server nobody answers at: a question to it would fail the test
                env={"PATH": os.environ["PATH"], "HOME": directory, "RUNNER_TEMP": directory,
                     "CENTRAL_URL": "http://127.0.0.1:9", "SNAPSHOTS_URL": "http://127.0.0.1:9"})
            with open(pom, encoding="utf-8") as f:
                self.assertEqual(POM % preview, f.read())
            return result

    def test_raise_leaves_the_preview_line_alone(self):
        result = self.run_script("raise", "true")
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        self.assertIn("No version of an io.vanillabp* artifact", result.stdout)

    def test_the_snapshot_of_the_preview_line_does_not_stop_a_release(self):
        result = self.run_script("no-snapshots", "true")
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)

    def test_the_snapshot_of_a_line_which_is_released_still_does(self):
        result = self.run_script("no-snapshots", "false")
        self.assertEqual(1, result.returncode, result.stdout + result.stderr)
        self.assertIn("2.0.2-8.11-SNAPSHOT", result.stderr)


if __name__ == "__main__":
    unittest.main()
