require "json"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class SublibraryShardsTest < Minitest::Test
  WORKFLOW = YAML.safe_load(File.read(File.join(__dir__, "../.github/workflows/sublibrary-project-tests.yml")))
  DETECT = WORKFLOW.fetch("jobs").fetch("detect")

  def test_only_one_matrix_consumes_the_detector_outputs
    callers = WORKFLOW.fetch("jobs").values.select { |job| job["needs"] == "detect" }
    assert_equal 1, callers.size
    job = callers.first
    assert_equal "needs.detect.outputs.shards != '[]'", job.fetch("if")
    assert_equal "${{ fromJSON(needs.detect.outputs.shards) }}", job.dig("strategy", "matrix", "shard")
    assert_equal "${{ needs.detect.outputs[matrix.shard] }}", job.dig("with", "cells")
    shard_file = File.expand_path(job.fetch("uses"), File.join(__dir__, ".."))
    leaf = YAML.safe_load(File.read(shard_file)).fetch("jobs").fetch("test")
    assert_equal "${{ fromJSON(inputs.cells) }}", leaf.dig("strategy", "matrix", "include")
    [job, leaf].each { |call| assert_equal false, call.dig("strategy", "fail-fast") }
  end

  def test_nonempty_shards_preserve_the_complete_matrix
    compute = DETECT.fetch("steps").find { |step| step["id"] == "compute" }.fetch("run")
    shell = compute.sub('${{ inputs.test-all }}', "true")
    Dir.mktmpdir do |dir|
      fixture = File.join(dir, "matrix.json")
      output = File.join(dir, "output")
      julia = File.join(dir, "julia")
      File.write(julia, "#!/bin/sh\ncat >/dev/null\ncat \"$MATRIX_FIXTURE\"\n")
      File.chmod(0o755, julia)
      env = {"PATH" => "#{dir}:#{ENV.fetch("PATH")}", "MATRIX_FIXTURE" => fixture, "GITHUB_OUTPUT" => output}
      [0, 1, 200, 201, 601, 800, 801].each do |size|
        cells = Array.new(size) do |i|
          { "project" => "lib/P#{i}", "group" => "Core", "version" => "1", "timeout" => 120,
            "runner" => i.even? ? "ubuntu-latest" : ["self-hosted", "gpu"], "num_threads" => 2 }
        end
        File.write(fixture, JSON.generate(cells))
        File.write(output, "")
        log, status = Open3.capture2e(env, "bash", "-euo", "pipefail", "-c", shell)
        if size > 800
          refute status.success?
          assert_includes log, "::error::Affected-sublibrary matrix has 801 cells"
          assert_empty File.read(output)
        else
          assert status.success?, log
          outputs = File.readlines(output, chomp: true).to_h { |line| line.split("=", 2) }
          batches = JSON.parse(outputs.fetch("shards")).map do |key|
            assert_equal "${{ steps.compute.outputs.#{key} }}", DETECT.fetch("outputs").fetch(key)
            JSON.parse(outputs.fetch(key))
          end
          assert_equal cells.each_slice(200).to_a, batches
        end
      end
    end
  end
end
