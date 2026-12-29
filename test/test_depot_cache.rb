require "date"
require "minitest/autorun"
require "open3"
require "tempfile"
require "time"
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
    # The key step drops the fallback to older weeks on exactly the runs that save.
    saves_env = step("Compute the depot cache key")["env"]["CACHE_SAVES"].squeeze(" ")
    refute_includes saves_env, "||"
    assert_includes condition.squeeze(" "), saves_env.delete_prefix("${{ ").delete_suffix(" }}")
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

  def test_julia_actions_cache_only_runs_on_github_hosted_runners
    found = Dir[File.join(__dir__, "../.github/workflows/*.yml")].flat_map do |path|
      YAML.safe_load(File.read(path), aliases: true).fetch("jobs").values.flat_map { |job| Array(job["steps"]) }
        .select { |s| s["uses"]&.start_with?("julia-actions/cache@") }
        .map { |s| [File.basename(path), s["if"].to_s] }
    end
    refute_empty found
    found.each do |file, condition|
      assert_includes condition, "runner.environment == 'github-hosted'", "#{file} would cache over the WAN"
      refute_includes condition, "||", file
    end
  end

  GITHUB_CACHE = "https://results-receiver.actions.githubusercontent.com/"

  # Runs the key step's script; returns its GITHUB_OUTPUT, or nil without a cache key.
  def key_outputs(environment, results_url, repository, saves: false)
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
            "CACHE_JOB" => "x", "CACHE_SAVES" => saves.to_s, "GITHUB_OUTPUT" => output.path, "GITHUB_ENV" => env_file.path
          }
          out, status = Open3.capture2e(env, julia, "--startup-file=no", script.path)
          assert status.success?, out
          keyed = File.read(output.path).include?("key=sciml-depot-v1;")
          assert_equal !keyed, out.include?("::notice"), "a skipped cache must say so"
          # Entries are per CPU, so Julia's default target (the CPU it runs on) must stand.
          assert_empty File.read(env_file.path)
          return keyed ? File.read(output.path) : nil
        end
      end
    end
  end

  def caches?(*args)
    !key_outputs(*args).nil?
  end

  def restore_keys(outputs)
    outputs[/^restore-keys<<EOF\n(.*?)^EOF$/m, 1].lines(chomp: true)
  end

  def test_saving_runs_start_empty_each_week
    before = Time.now.utc.to_date
    saving = key_outputs("github-hosted", GITHUB_CACHE, "SciML/A.jl", saves: true)
    other = key_outputs("github-hosted", GITHUB_CACHE, "SciML/A.jl")
    mondays = [before, Time.now.utc.to_date].map { |d| (d - (d.cwday - 1)).iso8601 }

    key = saving[/^key=(.*)$/, 1]
    week = key.delete_suffix("abc")
    assert(mondays.any? { |monday| week.end_with?(";x;#{monday};") }, key)
    assert_equal [week], restore_keys(saving), "a saving run must not carry over an older week"

    assert_equal 2, restore_keys(other).size
    current, fallback = restore_keys(other)
    assert(mondays.any? { |monday| current == "#{fallback}#{monday};" })
    assert fallback.end_with?(";x;")
  end

  def test_entries_are_separate_per_cpu
    outputs = key_outputs("github-hosted", GITHUB_CACHE, "SciML/A.jl")
    cpu, status = Open3.capture2("julia", "--startup-file=no", "-e", "print(Sys.CPU_NAME)")
    assert status.success?
    [outputs[/^key=(.*)$/, 1], *restore_keys(outputs)].each do |key|
      assert_includes key.split(";"), cpu, "#{key} could restore precompile files built for another CPU"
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
