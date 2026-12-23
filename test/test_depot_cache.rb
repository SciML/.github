require "minitest/autorun"
require "open3"
require "tempfile"
require "yaml"

class DepotCacheTest < Minitest::Test
  PATH = File.join(__dir__, "../.github/workflows/tests.yml")
  WORKFLOW = YAML.safe_load(File.read(PATH))
  STEPS = WORKFLOW.fetch("jobs").fetch("tests").fetch("steps")

  def step(name)
    STEPS.find { |s| s["name"] == name } || flunk("No step named #{name}")
  end

  def test_caching_is_opt_in
    # Psych reads the bare `on:` key as true.
    inputs = (WORKFLOW["on"] || WORKFLOW[true]).fetch("workflow_call").fetch("inputs")
    assert_equal false, inputs.dig("cache", "default")
    assert_includes step("Compute the depot cache key")["if"], "inputs.cache &&"
  end

  def test_only_default_branch_pushes_save
    uses = STEPS.map { |s| s["uses"] }.compact
    refute uses.any? { |u| u.start_with?("julia-actions/cache@", "actions/cache@") },
      "these actions save from pull requests too"
    saves = STEPS.select { |s| s["uses"]&.start_with?("actions/cache/save@") }
    assert_equal ["Save the Julia depot"], saves.map { |s| s["name"] }
    condition = saves.first["if"]
    assert_includes condition, "github.event_name == 'push'"
    assert_includes condition, "github.ref == format('refs/heads/{0}', github.event.repository.default_branch)"
    refute_includes condition, "||"
  end

  def test_restore_and_save_use_the_same_paths_and_key
    restore = step("Restore the Julia depot")["with"]
    save = step("Save the Julia depot")["with"]
    assert_equal restore["path"], save["path"]
    assert_equal restore["key"], save["key"]
    assert_operator STEPS.index(step("Restore the Julia depot")), :<,
      STEPS.index { |s| s["uses"]&.start_with?("julia-actions/julia-buildpkg@") }
    assert_equal STEPS.last, step("Save the Julia depot")
  end
end
