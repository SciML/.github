require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class DowngradeResolverTest < Minitest::Test
  LEGACY = "https://github.com/StefanKarpinski/Resolver.jl.git"
  CANONICAL = "https://github.com/JuliaLang/Resolver.jl.git"
  OTHER = "https://github.com/JuliaLang/Example.jl.git"

  def setup
    @root = Dir.mktmpdir
    @home, @temp, @workspace, @mirror = %w[home temp workspace mirror].map do |name|
      File.join(@root, name).tap { |dir| Dir.mkdir(dir) }
    end
    @runner = { "PATH" => ENV.fetch("PATH"), "HOME" => @home, "GIT_CONFIG_NOSYSTEM" => "1" }
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_resolver_clone_uses_current_repository
    each_downgrade_action do |workflow, steps, index|
      env = action_env(steps, index, @runner)
      assert_equal CANONICAL, git(env, "ls-remote", "--get-url", LEGACY), workflow
      assert_equal OTHER, git(env, "ls-remote", "--get-url", OTHER), workflow
    end
  end

  def test_global_config_mirror_keeps_serving_the_clone
    commit = create_mirror
    git(@runner, "config", "--global", "url.file://#{@mirror}/.insteadOf", "https://github.com/")
    assert_clones_from_mirror(@runner, commit)
  end

  def test_environment_config_mirror_keeps_serving_the_clone
    commit = create_mirror
    runner = @runner.merge(
      "GIT_CONFIG_COUNT" => "1",
      "GIT_CONFIG_KEY_0" => "url.file://#{@mirror}/.insteadOf",
      "GIT_CONFIG_VALUE_0" => "https://github.com/"
    )
    assert_clones_from_mirror(runner, commit)
  end

  def test_unrelated_environment_config_is_preserved
    runner = @runner.merge(
      "GIT_CONFIG_COUNT" => "1",
      "GIT_CONFIG_KEY_0" => "http.proxy",
      "GIT_CONFIG_VALUE_0" => "http://proxy.invalid:3128"
    )
    each_downgrade_action do |workflow, steps, index|
      env = action_env(steps, index, runner)
      assert_equal "http://proxy.invalid:3128", git(env, "config", "--get", "http.proxy"), workflow
      assert_equal CANONICAL, git(env, "ls-remote", "--get-url", LEGACY), workflow
    end
  end

  def test_checkout_local_rewrite_does_not_disable_the_route
    git(@runner, "init", "-q", @workspace)
    git(@runner, "-C", @workspace, "config", "url.file://#{@mirror}/.insteadOf", "https://github.com/")
    each_downgrade_action do |workflow, steps, index|
      env = action_env(steps, index, @runner)
      assert_equal CANONICAL, git(env, "ls-remote", "--get-url", LEGACY), workflow
    end
  end

  private

  def each_downgrade_action
    found = []
    Dir[File.join(__dir__, "../.github/workflows/*.yml")].sort.each do |path|
      YAML.safe_load_file(path, aliases: true).fetch("jobs").each_value do |job|
        steps = job.fetch("steps", [])
        steps.each_with_index do |step, index|
          next unless step.fetch("uses", "").start_with?("julia-actions/julia-downgrade-compat@")

          found << File.basename(path)
          yield found.last, steps, index
        end
      end
    end
    assert_equal ["downgrade.yml", "sublibrary-downgrade.yml"], found
  end

  # Environment the action sees: the runner's, plus what the routing step exports, plus its own `env`.
  def action_env(steps, index, runner)
    env = runner.dup
    route = steps[0...index].find { |step| step["name"] == "Route the Resolver.jl clone" }
    if route
      github_env = File.join(@temp, "github_env")
      File.write(github_env, "")
      output, status = Open3.capture2e(
        env.merge("GITHUB_ENV" => github_env, "RUNNER_TEMP" => @temp),
        "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", route.fetch("run"),
        unsetenv_others: true, chdir: @workspace
      )
      assert status.success?, output
      env.merge!(File.readlines(github_env, chomp: true).map { |line| line.split("=", 2) }.to_h)
    end
    env.merge(steps[index].fetch("env", {}))
  end

  def git(env, *args)
    output, error, status = Open3.capture3(env, "git", *args, unsetenv_others: true, chdir: @temp)
    assert status.success?, "git #{args.join(' ')}: #{error}"
    output.strip
  end

  def create_mirror
    repo = File.join(@mirror, "StefanKarpinski/Resolver.jl.git")
    git(@runner, "init", "-q", repo)
    git(@runner, "-C", repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
      "commit", "-q", "--allow-empty", "-m", "fixture")
    git(@runner, "-C", repo, "rev-parse", "HEAD")
  end

  def assert_clones_from_mirror(runner, commit)
    each_downgrade_action do |workflow, steps, index|
      env = action_env(steps, index, runner).merge("GIT_ALLOW_PROTOCOL" => "file")
      destination = File.join(@root, "clone-#{workflow}")
      git(env, "clone", "--quiet", LEGACY, destination)
      assert_equal commit, git(env, "-C", destination, "rev-parse", "HEAD"), workflow
    end
  end
end
