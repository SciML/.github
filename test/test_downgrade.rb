require "minitest/autorun"
require "yaml"

class DowngradeWorkflowTest < Minitest::Test
  %w[downgrade.yml sublibrary-downgrade.yml].each do |file|
    define_method("test_#{file.tr(".-", "_")}_disables_force_latest_compatible_version") do
      path = File.join(__dir__, "../.github/workflows", file)
      workflow = YAML.safe_load(File.read(path))
      runtest_steps = workflow.fetch("jobs").values.flat_map do |job|
        Array(job["steps"]).select { |step| step["uses"]&.start_with?("julia-actions/julia-runtest@") }
      end
      refute_empty runtest_steps, "Expected julia-runtest step in #{file}"
      runtest_steps.each do |step|
        assert_equal false, step.dig("with", "allow_reresolve"), "#{file} must set allow_reresolve: false"
        assert_equal false, step.dig("with", "force_latest_compatible_version"),
          "#{file} must set force_latest_compatible_version: false"
      end
    end
  end
end
