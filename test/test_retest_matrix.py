import importlib.util
import pathlib
import tempfile
import unittest

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("retest_matrix", ROOT / "scripts" / "retest_matrix.py")
retest_matrix = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(retest_matrix)

GROUP = {"group": "Core", "version": "1", "runner": "ubuntu-latest", "arch": ""}


class RetestMatrixTests(unittest.TestCase):
    def entries(self, workflow):
        with tempfile.TemporaryDirectory() as directory:
            workflows = pathlib.Path(directory, ".github", "workflows")
            workflows.mkdir(parents=True)
            (workflows / "Tests.yml").write_text(workflow)
            return retest_matrix.retest_entries("Foo.jl", directory, [GROUP])

    def test_caller_options(self):
        uses = "jobs:\n  tests:\n    uses: SciML/.github/.github/workflows/grouped-tests.yml@v1\n"
        own = "jobs:\n  tests:\n    runs-on: ubuntu-latest\n    with:\n      apt-packages: ignored\n"
        defaults = retest_matrix.default_options()
        self.assertEqual((defaults["check-bounds"], defaults["allow-reresolve"]), ("yes", True))
        for workflow, options in (
            (uses, {}),
            (own, {}),
            (uses + "    with:\n      apt-packages: r-base-dev\n", {"apt-packages": "r-base-dev"}),
        ):
            with self.subTest(workflow=workflow):
                expected = {"repository": "Foo.jl", "options": {**defaults, **options}, **GROUP}
                self.assertEqual(self.entries(workflow), [expected])

    def test_rejects_names_outside_the_organization(self):
        for name in ("other/Foo.jl", "../Foo.jl", "-x", ""):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                retest_matrix.main([name])

    def test_tested_repository_defaults_to_the_caller(self):
        workflows = ROOT / ".github" / "workflows"
        job = yaml.safe_load((workflows / "tests.yml").read_text())["jobs"]["tests"]
        self.assertEqual(job["steps"][0]["with"]["repository"], "${{ inputs.repository || github.repository }}")
        retest = yaml.safe_load((workflows / "retest.yml").read_text())["jobs"]["test"]
        self.assertEqual(retest["with"]["repository"], "SciML/${{ matrix.repository }}")


if __name__ == "__main__":
    unittest.main()
