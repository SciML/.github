import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml


WORKFLOW = Path(__file__).resolve().parents[1] / ".github/workflows/tests.yml"


class TestGroupEnv(unittest.TestCase):
    def test_group_reaches_a_fresh_julia_process_without_bash(self):
        workflow = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))
        steps = workflow["jobs"]["tests"]["steps"]
        step = next(step for step in steps if step.get("name", "").startswith("Set test group env"))
        self.assertEqual(step["shell"], "julia --startup-file=no {0}")
        self.assertEqual(
            step["env"],
            {
                "TEST_GROUP_NAME": "${{ inputs.group-env-name }}",
                "TEST_GROUP": "${{ inputs.group }}",
            },
        )
        julia = shutil.which("julia")
        self.assertIsNotNone(julia, "Julia must be installed like it is in the reusable workflow")

        with tempfile.TemporaryDirectory() as temp_dir:
            temp = Path(temp_dir)
            script = temp / "step.jl"
            script.write_text(step["run"], encoding="utf-8")
            exported = temp / "github.env"
            empty_path = temp / "empty-bin"
            empty_path.mkdir()
            for name, value in (("GROUP", ""), ("GROUP", "Core"), ("ODEDIFFEQ_TEST_GROUP", "Core 1")):
                with self.subTest(name=name, value=value):
                    exported.write_text("EXISTING=kept\n", encoding="utf-8")
                    env = dict(os.environ, PATH=str(empty_path))
                    env.update(GITHUB_ENV=str(exported), TEST_GROUP_NAME=name, TEST_GROUP=value)
                    self.assertIsNone(shutil.which("bash", path=env["PATH"]))
                    subprocess.run([julia, "--startup-file=no", str(script)], env=env, check=True)
                    lines = exported.read_text(encoding="utf-8").splitlines()
                    self.assertEqual(lines, ["EXISTING=kept", f"{name}={value}"])
                    next_env = env | dict(line.split("=", 1) for line in lines)
                    result = subprocess.run(
                        [julia, "--startup-file=no", "-e", 'print(get(ENV, ARGS[1], ""))', name],
                        env=next_env,
                        text=True,
                        capture_output=True,
                        check=True,
                    )
                    self.assertEqual(result.stdout, value)


if __name__ == "__main__":
    unittest.main()
