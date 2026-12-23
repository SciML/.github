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

  GITHUB_CACHE = "https://results-receiver.actions.githubusercontent.com/"

  # Runs the key step's script; true if it produced a cache key.
  def caches?(environment, results_url, repository)
    julia = ENV.fetch("PATH").split(":").map { |d| File.join(d, "julia") }.find { |f| File.executable?(f) }
    skip "julia is not installed" unless julia
    Tempfile.create("script") do |script|
      Tempfile.create("output") do |output|
        Tempfile.create("env") do |env_file|
          script.write(step("Compute the depot cache key")["run"])
          script.flush
          env = {
            "RUNNER_ENVIRONMENT" => environment, "ACTIONS_RESULTS_URL" => results_url,
            "GITHUB_REPOSITORY" => repository, "RUNNER_OS" => "Linux", "GITHUB_SHA" => "abc",
            "CACHE_JOB" => "x", "GITHUB_OUTPUT" => output.path, "GITHUB_ENV" => env_file.path
          }
          out, status = Open3.capture2e(env, julia, "--startup-file=no", script.path)
          assert status.success?, out
          keyed = File.read(output.path).include?("key=sciml-depot-v1;")
          assert_equal !keyed, out.include?("::notice"), "a skipped cache must say so"
          assert_empty File.read(env_file.path) unless keyed
          return keyed
        end
      end
    end
  end

  def test_self_hosted_runners_do_not_restore_from_github
    refute caches?("self-hosted", GITHUB_CACHE, "SciML/OrdinaryDiffEq.jl")
    refute caches?("self-hosted", nil, "SciML/OrdinaryDiffEq.jl")
    refute caches?("self-hosted", "", "SciML/OrdinaryDiffEq.jl")
    assert caches?("self-hosted", "http://cache-server.example:3000/", "SciML/OrdinaryDiffEq.jl")
    assert caches?("self-hosted", GITHUB_CACHE, "SciML/SciMLOperators.jl")
    assert caches?("github-hosted", GITHUB_CACHE, "SciML/OrdinaryDiffEq.jl")
  end
end
