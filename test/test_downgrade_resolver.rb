require "minitest/autorun"
require "open3"
require "yaml"

class DowngradeResolverTest < Minitest::Test
  def test_resolver_clone_uses_current_repository
    workflow = YAML.safe_load_file(File.join(__dir__, "../.github/workflows/downgrade.yml"))
    steps = workflow.fetch("jobs").fetch("downgrade").fetch("steps")
    action = steps.find { |step| step.fetch("uses", "").start_with?("julia-actions/julia-downgrade-compat@") }
    env = action.fetch("env", {})
    old_url = "https://github.com/StefanKarpinski/Resolver.jl.git"
    new_url = "https://github.com/JuliaLang/Resolver.jl.git"
    actual, status = Open3.capture2e(env, "git", "ls-remote", "--get-url", old_url)
    assert status.success?, actual
    assert_equal new_url, actual.strip
    other = "https://github.com/JuliaLang/Example.jl.git"
    actual, status = Open3.capture2e(env, "git", "ls-remote", "--get-url", other)
    assert status.success?, actual
    assert_equal other, actual.strip
  end
end
