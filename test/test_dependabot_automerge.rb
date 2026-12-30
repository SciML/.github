require "json"
require "open3"
require "tmpdir"
require "yaml"

Encoding.default_external = Encoding::UTF_8

WORKFLOW = ARGV.fetch(0) { File.join(__dir__, "../.github/workflows/dependabot-automerge.yml") }
PUBLIC_WORKFLOW = YAML.safe_load(File.read(WORKFLOW), aliases: true)
PUBLIC_INPUTS = PUBLIC_WORKFLOW.fetch(true).fetch("workflow_call").fetch("inputs")
public_jobs = PUBLIC_WORKFLOW.fetch("jobs")
call = public_jobs.values.first
unless public_jobs.size == 1 && call["uses"]&.start_with?("./.github/workflows/") &&
       call["if"] == "github.actor == 'dependabot[bot]'"
  abort "FAILED: ordinary pull requests must see one actor-gated call, found jobs: #{public_jobs.keys.join(', ')}"
end
puts "ok: ordinary pull requests see one actor-gated call and no continuation jobs"

forwarded_inputs = PUBLIC_INPUTS.keys.to_h { |name| [name, "${{ inputs.#{name} }}"] }
abort "FAILED: Dependabot call must forward the public inputs" unless call.fetch("with") == forwarded_inputs

# For a Dependabot actor, run the called jobs in order against a stand-in `gh`
# and a simulated clock on which every poll takes five minutes. Like GitHub,
# the stand-in `sleep` ends a job that has run for six hours.
chain_path = File.join(File.dirname(WORKFLOW), File.basename(call.fetch("uses")))
JOBS = YAML.safe_load(File.read(chain_path), aliases: true).fetch("jobs")

STAND_INS = <<~'BASH'
  date() { cat "$DIR/clock"; }
  sleep() {
    local now=$(( $(cat "$DIR/clock") + 300 ))
    echo "$now" > "$DIR/clock"
    if (( now - JOB_STARTED >= 360 * 60 )); then echo "cancelled after 6 hours"; exit 143; fi
  }
  gh() {
    local minute=$(( $(cat "$DIR/clock") / 60 - 1000000 ))
    case "$1 $2" in
      "pr view") echo abc123 ;;
      "pr merge" | "pr comment") echo "$minute $*" >> "$DIR/actions" ;;
      "api "*/status) if [[ "$4" == .state ]]; then echo pending; else echo 0; fi ;;
      "api "*/check-runs*)
        if (( minute == LOOKUP_FAILS_AT )); then return 1; fi
        if (( minute >= FINISH_AT )); then cat "$DIR/finished"; else cat "$DIR/running"; fi | jq -r "$5" ;;
      *) echo "unexpected: gh $*" >&2; return 1 ;;
    esac
  }
BASH

def check(status, conclusion, run)
  { status: status, conclusion: conclusion, details_url: "https://github.com/o/r/actions/runs/#{run}/job/1" }
end

def simulate(finish_at:, conclusion: "success", timeout: nil, lookup_fails_at: -1)
  Dir.mktmpdir do |dir|
    own = check("in_progress", nil, 42)
    File.write("#{dir}/clock", 60 * 1_000_000)
    File.write("#{dir}/running", JSON.dump(check_runs: [own, check("completed", "success", 7), check("queued", nil, 8)]))
    File.write("#{dir}/finished", JSON.dump(check_runs: [own, check("completed", "success", 7), check("completed", conclusion, 8)]))
    timeout ||= PUBLIC_INPUTS.fetch("wait-timeout-minutes").fetch("default")
    waiting_since = ""
    log = []
    JOBS.each_with_index do |(name, job), index|
      if index > 0
        previous = JOBS.keys[index - 1]
        output = "needs.#{previous}.outputs.waiting-since"
        unless job["needs"] == previous && job["if"] == "#{output} != ''" &&
               job.dig("env", "WAITING_SINCE") == "${{ #{output} }}"
          raise "#{name} does not continue #{previous}"
        end
        next if waiting_since.empty?
      end
      File.write("#{dir}/output", "")
      env = {
        "DIR" => dir, "GITHUB_OUTPUT" => "#{dir}/output", "JOB_STARTED" => File.read("#{dir}/clock").strip,
        "FINISH_AT" => finish_at.to_s, "LOOKUP_FAILS_AT" => lookup_fails_at.to_s,
        "PR_URL" => "https://github.com/o/r/pull/1", "REPO" => "o/r", "RUN_ID" => "42", "SHA" => "abc123",
        "MERGE_METHOD" => "squash", "TIMEOUT_MIN" => timeout.to_s, "WAITING_SINCE" => waiting_since,
      }
      out, status = Open3.capture2e(env, "bash", "-c", STAND_INS + job.fetch("steps").last.fetch("run"))
      log << "#{name}: #{out.lines.last.strip}"
      return log, [] unless status.success?
      waiting_since = File.read("#{dir}/output")[/^waiting-since=(.*)$/, 1].to_s
    end
    [log, File.exist?("#{dir}/actions") ? File.readlines("#{dir}/actions", chomp: true) : []]
  end
end

merge = "pr merge --squash --match-head-commit abc123 https://github.com/o/r/pull/1"
cases = {
  "checks pass after 10 minutes" => [{ finish_at: 10 }, 1, /\A10 #{merge}\z/],
  "checks pass after 20.7 hours" => [{ finish_at: 1240 }, 4, /\A1240 #{merge}\z/],
  "a check fails after 7 hours" => [{ finish_at: 420, conclusion: "failure" }, 2, /\A420 pr comment .* 1 check\(s\) did not pass/],
  "checks never finish" => [{ finish_at: 99_999 }, 5, /\A1440 pr comment .* timed out after 1440m/],
  "timeout longer than the chain" => [{ finish_at: 99_999, timeout: 5000 }, 5, /\A1650 pr comment .* timed out after 1650m/],
  "a lookup fails while waiting" => [{ finish_at: 420, lookup_fails_at: 200 }, 2, /\A420 #{merge}\z/],
}
failed = cases.reject do |name, (options, jobs, expected)|
  log, actions = simulate(**options)
  ok = log.size == jobs && actions.size == 1 && actions.first.match?(expected)
  puts "#{ok ? "ok" : "FAILED"}: #{name}", log.map { |line| "    #{line}" }, actions.map { |line| "    -> minute #{line}" }
  ok
end
abort "#{failed.size} of #{cases.size} cases failed" unless failed.empty?
