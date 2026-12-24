#!/usr/bin/env ruby
# frozen_string_literal: true

# Tests for bin/verification-readiness, which publishes the `verification/ready` status, and for the
# two workflow jobs that call it.
#
# Plain ruby, no Rails and no bundle. `gh` is stubbed onto PATH and answers from files, so each case
# is one state of a pull request and the assertion is the status that was written.
#
#   ruby spec/bin/verification_readiness_test.rb

require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

SCRIPT = File.expand_path("../../bin/verification-readiness", __dir__)
WORKFLOWS = File.expand_path("../../.github/workflows", __dir__)
HEAD = "a" * 40
OLDER = "b" * 40
FOREIGN = "c" * 40

$failures = []
$count = 0

def assert(condition, message)
  $count += 1
  $failures << message unless condition
end

def marker(sha, saw: "12 examples, 0 failures")
  "Verification: verified @ #{sha} (ran: bin/rspec; saw: #{saw})"
end

def view(body, draft: false, files: ["app/models/user.rb"])
  { "body" => body, "headRefOid" => HEAD, "isDraft" => draft,
    "files" => files.map { { "path" => _1 } }, "commits" => [OLDER, HEAD].map { { "oid" => _1 } } }
end

Result = Struct.new(:exit_code, :writes, :output) do
  def states = writes.map { _1["state"] }
end

# `views` and `ci` are answered in turn, and the last one repeats, so a case can change the pull
# request between the script's read and its write.
def run_script(*args, views:, ci: [nil], current: nil, pulls: [], env: {}, fail_writes: false)
  Dir.mktmpdir do |dir|
    [views].flatten.each_with_index { |v, i| File.write(File.join(dir, "view.#{i}"), JSON.generate(v)) }
    ci.each_with_index do |state, i|
      statuses = []
      statuses << { "context" => "ci/green", "state" => state } if state
      statuses << { "context" => "verification/ready", "state" => current } if current
      File.write(File.join(dir, "status.#{i}"), JSON.generate("statuses" => statuses))
    end
    File.write(File.join(dir, "pulls"), JSON.generate(pulls))
    FileUtils.mkdir_p(File.join(dir, "bin"))
    File.write(File.join(dir, "bin", "gh"), <<~SH)
      #!/usr/bin/env bash
      next() {
        local n=0; [ -f "#{dir}/$1.count" ] && n=$(cat "#{dir}/$1.count")
        echo $((n + 1)) > "#{dir}/$1.count"
        while [ ! -f "#{dir}/$1.$n" ]; do n=$((n - 1)); [ "$n" -ge 0 ] || exit 1; done
        cat "#{dir}/$1.$n"
      }
      case "$*" in
        "pr view"*) next view ;;
        *"/statuses/"*)
          [ "#{fail_writes}" = true ] && { echo "HTTP 403" >&2; exit 1; }
          jq -c --arg path "$2" '. + {path: $path}' "$4" >> "#{dir}/writes" ;;
        *"/status?"*) next status ;;
        *"/pulls") cat "#{dir}/pulls" ;;
        *) echo "unexpected gh call: $*" >&2; exit 99 ;;
      esac
    SH
    FileUtils.chmod(0o755, File.join(dir, "bin", "gh"))
    full_env = { "PATH" => "#{dir}/bin:#{ENV["PATH"]}", "GITHUB_REPOSITORY" => "antiwork/gumroad",
                 "RUN_URL" => "https://example.invalid/run" }.merge(env)
    output, status = Open3.capture2e(full_env, SCRIPT, *args)
    writes = File.join(dir, "writes")
    Result.new(status.exitstatus, File.exist?(writes) ? File.readlines(writes).map { JSON.parse(_1) } : [], output)
  end
end

def check_state(name, expected, **options)
  result = run_script("--pr", "1", **options)
  assert(result.exit_code.zero? && result.states == [expected],
         "#{name}: expected #{expected}, got #{result.states} (exit #{result.exit_code})\n#{result.output}")
  result
end

# --- the state for each kind of description ---------------------------------

check_state("a marker at the head", "success", views: view(marker(HEAD)))
check_state("a marker at the head, after ci/green", "success", views: view(marker(HEAD)), ci: ["success"])

stale = check_state("a stale marker while ci/green is absent", "pending", views: view(marker(OLDER)))
write = stale.writes.first
assert(write["path"].end_with?("/statuses/#{HEAD}"), "the status goes on the head: #{write}")
assert(write["context"] == "verification/ready", "the context keeps its name: #{write}")
assert(write["description"].include?(OLDER[0, 12]) && write["description"].include?(HEAD[0, 12]),
       "the message names both commits: #{write}")
assert(write["description"].length <= 140 && write["description"].end_with?("before ci/green passes"),
       "the message fits and says when it is due: #{write}")

check_state("a stale marker while ci/green is pending", "pending", views: view(marker(OLDER)), ci: ["pending"])
check_state("a stale marker after ci/green failed", "pending", views: view(marker(OLDER)), ci: ["failure"])
check_state("a stale marker after ci/green passed", "failure", views: view(marker(OLDER)), ci: ["success"])
check_state("a marker for a commit outside the pull request", "failure", views: view(marker(FOREIGN)))
check_state("a hollow marker for an older commit", "failure", views: view(marker(OLDER, saw: "n/a")))
check_state("no marker", "failure", views: view("Just prose."))
check_state("an empty description", "failure", views: view(nil))
check_state("a stale exempt marker on a docs diff", "pending",
            views: view("Verification: exempt (docs) @ #{OLDER}", files: ["CONTRIBUTING.md"]))
check_state("a stale exempt marker on a code diff", "failure", views: view("Verification: exempt (docs) @ #{OLDER}"))
check_state("a draft without a marker", "success", views: view("Just prose.", draft: true))
check_state("a draft with a stale marker", "pending", views: view(marker(OLDER), draft: true), ci: ["success"])

# --- changes between the read and the write ----------------------------------

result = run_script("--pr", "1", views: view(marker(OLDER)), ci: [nil, "success"])
assert(result.exit_code.zero? && result.states == %w[pending failure],
       "ci/green landing during the run ends red: #{result.states}")

result = run_script("--pr", "1", views: [view(marker(OLDER)), view(marker(HEAD))], ci: ["success"])
assert(result.exit_code.zero? && result.states == %w[failure success],
       "a description fixed during the run ends green: #{result.states}")

# --- no verdict must never read as green -------------------------------------

result = run_script("--pr", "1", views: view(marker(HEAD)), fail_writes: true)
assert(!result.exit_code.zero? && result.writes.empty?, "a status that cannot be written fails the job")

result = run_script("--pr", "1", views: [])
assert(!result.exit_code.zero? && result.writes.empty?, "an unreadable pull request fails the job")

result = run_script("--pr", "1", views: view(marker(HEAD)).merge("files" => 5))
assert(!result.exit_code.zero? && result.writes.empty?, "a crashed checker fails the job: #{result.output}")

# --- forks: nothing is written and the exit code is the verdict ---------------

fork_env = { "PUBLISH" => "false" }
{ marker(HEAD) => true, marker(OLDER) => false, "Just prose." => false }.each do |body, clear|
  result = run_script("--pr", "1", views: view(body), env: fork_env)
  assert(result.writes.empty? && result.exit_code.zero? == clear, "fork, #{body.inspect}: exit #{result.exit_code}")
end

# --- ci-green.yml settles a pending marker -------------------------------------

open_pull = [{ "number" => 1, "state" => "open", "head" => { "sha" => HEAD } }]
settle = ["--commit", HEAD]

result = run_script(*settle, views: view(marker(OLDER)), ci: ["success"], current: "pending", pulls: open_pull)
assert(result.exit_code.zero? && result.states == ["failure"], "a pending stale marker turns red: #{result.states}")

result = run_script(*settle, views: view(marker(HEAD)), ci: ["success"], current: "pending", pulls: open_pull)
assert(result.states == ["success"], "a marker updated meanwhile turns green: #{result.states}")

[nil, "success", "failure"].each do |current|
  result = run_script(*settle, views: view(marker(OLDER)), ci: ["success"], current:, pulls: open_pull)
  assert(result.exit_code.zero? && result.writes.empty?, "a #{current.inspect} status is left alone")
end

moved = [{ "number" => 1, "state" => "open", "head" => { "sha" => FOREIGN } },
         { "number" => 2, "state" => "closed", "head" => { "sha" => HEAD } }]
result = run_script(*settle, views: view(marker(OLDER)), ci: ["success"], current: "pending", pulls: moved)
assert(result.exit_code.zero? && result.writes.empty?, "a commit that is no open head is left alone")

# --- the workflows call it the way these cases assume ---------------------------

verification = YAML.load_file(File.join(WORKFLOWS, "verification-readiness.yml")).dig("jobs", "verification")
assert(verification["name"].include?("&& 'verification/ready' || 'verification marker'"),
       "only a fork's job may carry the status's name, or a green job would hide a pending status")
assert(verification["steps"].last["run"].start_with?("bin/verification-readiness --pr"), "the job publishes")

jobs = YAML.load_file(File.join(WORKFLOWS, "ci-green.yml"))["jobs"]
settle_job = jobs["settle_verification_marker"]
assert(settle_job["needs"] == "report", "the marker settles after ci/green is written")
assert(!jobs["report"].key?("needs"), "and ci/green does not wait for it")
assert(settle_job["steps"].last["run"].start_with?("bin/verification-readiness --commit"), "the settle job re-checks")

if $failures.empty?
  puts "verification-readiness: #{$count} assertions OK"
else
  warn "FAILED #{$failures.size}/#{$count}"
  $failures.each { |failure| warn "  - #{failure}" }
  exit 1
end
