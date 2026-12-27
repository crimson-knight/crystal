#!/usr/bin/env ruby
# A positive decision applies to this one run before its first Mac job.
# Read only public Fork CI metadata. An unverifiable answer keeps the suite.
require "json"
require "net/http"
require "openssl"
require "time"
require "timeout"

class MacPush
  REPO = "crimson-knight/crystal"
  BRANCH = "incremental-compilation"
  WORKFLOW = ".github/workflows/fork-ci.yml"
  RUNS = "actions/workflows/fork-ci.yml/runs?branch=#{BRANCH}&per_page=100"
  WINDOW = 12 * 60 * 60
  ACTIVE = %w[pending queued in_progress].freeze
  SHA = /\A[0-9a-f]{40}\z/
  # Keep in step with the independent, tag-only release gate. The fixture
  # compares both rosters with the actual matrix in fork-ci.yml.
  MAC = [
    "macOS arm64 (build)", "macOS arm64 (std)", "macOS arm64 (incremental)",
    "macOS arm64 (release-0of2)", "macOS arm64 (release-1of2)",
    "macOS arm64 compiler slices (compiler-0of4)", "macOS arm64 compiler slices (compiler-1of4)",
    "macOS arm64 compiler slices (compiler-2of4)", "macOS arm64 compiler slices (compiler-3of4)"
  ].sort.freeze

  def self.request(path, client = Net::HTTP)
    uri = URI("https://api.github.com/repos/#{REPO}/#{path}")
    response = client.get_response(uri)
    raise IOError, "GitHub returned #{response.code}" unless response.is_a?(Net::HTTPOK)
    JSON.parse(response.body)
  end

  def initialize(env, fetch = MacPush.method(:request), clock = Time.method(:now))
    @env, @fetch, @clock = env, fetch, clock
  end

  def perform
    return unless @env["GITHUB_REPOSITORY"] == REPO && @env["GITHUB_EVENT_NAME"] == "push" &&
                  @env["GITHUB_REF"] == "refs/heads/#{BRANCH}" && @env["GITHUB_RUN_ATTEMPT"] == "1"
    sha = @env.fetch("GITHUB_SHA")
    return unless SHA.match?(sha)
    pending, proof = Timeout.timeout(30) { evidence(sha) }
    return unless pending && proof
    run, started = proof
    age = @clock.call - started
    return unless age >= 0 && age < WINDOW

    text = "If this step publishes a skip for #{sha}, the newer Fork CI push #{pending.fetch('head_sha')} " \
           "(run #{pending.fetch('id')}) carries the Mac checks. Branch run #{run.fetch('id')} started Mac work " \
           "at #{started.utc.iso8601}. Linux coverage is still required. A skipped run supplies no Mac release proof."
    # Secure the output destination first. Publish only after the summary closes.
    File.open(@env.fetch("GITHUB_OUTPUT"), "a") do |output|
      File.open(@env.fetch("GITHUB_STEP_SUMMARY"), "a") { |f| f.puts text }
      output.puts "superseded=1"
    end
    puts text
  rescue StandardError => error
    # A transport, schema or reporting error supplies no skip signal.
    warn "Incomplete Mac scheduling evidence (#{error.class}). Keeping the full Mac suite."
  end

  private

  def timestamp(value)
    time = Time.iso8601(value)
    raise ArgumentError unless time.utc.iso8601 == value
    time
  end

  def runs
    result = @fetch.call(RUNS).fetch("workflow_runs")
    raise TypeError unless result.is_a?(Array) && result.all? { |row| row.is_a?(Hash) }
    result
  end

  def same_branch?(r)
    r["path"] == WORKFLOW && r["head_branch"] == BRANCH &&
      r.dig("repository","full_name") == REPO && r.dig("head_repository","full_name") == REPO &&
      r["id"].is_a?(Integer) && r["id"] > 0 && r["run_number"].is_a?(Integer) &&
      r["run_number"] > 0 && r["head_sha"].is_a?(String) && SHA.match?(r["head_sha"])
  end

  def replacement(rows, sha)
    pushes = rows.select { |r| r["event"] == "push" }
    current = pushes.select { |r| r["id"].to_s == @env["GITHUB_RUN_ID"] }
    return unless current.size == 1
    current = current.first
    return unless same_branch?(current) && current["head_sha"] == sha && current["run_attempt"] == 1 &&
                  current["run_number"].to_s == @env["GITHUB_RUN_NUMBER"] &&
                  current["status"] == "in_progress" && current.fetch("conclusion").nil?
    newer = pushes.max_by { |r| Integer(r.fetch("run_number")) }
    return unless same_branch?(newer) && newer["run_number"] > current["run_number"] &&
                  newer["head_sha"] != sha && newer["run_attempt"] == 1 &&
                  ACTIVE.include?(newer["status"]) && newer.fetch("conclusion").nil?
    return unless pushes.count { |r| r["run_number"] == newer["run_number"] } == 1
    newer
  end

  def evidence(sha)
    rows = runs
    candidate = replacement(rows, sha)
    return unless candidate
    # Scan past previously superseded green runs. Their skipped jobs can
    # never refresh the clock. Use actual Mac assignment, not queue entry.
    proof = rows.select do |r|
      same_branch?(r) && r["id"].to_s != @env["GITHUB_RUN_ID"] &&
        %w[push workflow_dispatch].include?(r["event"]) &&
        ((r["status"] == "completed" && r["conclusion"] == "success") ||
         (r["status"] == "in_progress" && r.fetch("conclusion").nil?)) &&
        recent_update?(r)
    end.map { |r| full_mac(r) }.compact.max_by(&:last)
    return unless proof

    compare = @fetch.call("compare/#{sha}...#{BRANCH}")
    return unless compare["status"] == "ahead" && compare["behind_by"] == 0 &&
                  compare["ahead_by"].is_a?(Integer) && compare["ahead_by"] > 0 &&
                  compare.dig("base_commit","sha") == sha && compare.dig("merge_base_commit","sha") == sha &&
                  compare.dig("commits",-1,"sha") == candidate["head_sha"]
    # A concurrent arrival or cancellation keeps this run's Mac work.
    last = runs
    final = replacement(last, sha)
    return unless final && final["id"] == candidate["id"] && final["head_sha"] == candidate["head_sha"]
    witness = proof.first
    still = last.select { |r| r["id"] == witness["id"] }
    return unless still.size == 1 && still.first == witness
    return if witness["status"] == "in_progress" && full_mac(witness) != proof
    [candidate, proof]
  end

  def recent_update?(run)
    elapsed = @clock.call - timestamp(run.fetch("updated_at"))
    elapsed >= 0 && elapsed < WINDOW
  end

  def full_mac(run)
    page = @fetch.call("actions/runs/#{run.fetch('id')}/jobs?filter=latest&per_page=100")
    jobs = page.fetch("jobs")
    return unless jobs.is_a?(Array) && page.fetch("total_count") == jobs.size
    mac = jobs.select { |j| j.fetch("name").start_with?("macOS arm64") }
    return unless mac.map { |j| j["name"] }.sort == MAC
    started = []
    live = false
    mac.each do |j|
      return unless j["run_id"] == run["id"] && j["head_sha"] == run["head_sha"]
      case j["status"]
      when "completed"
        return unless j["conclusion"] == "success"
      when "in_progress"
        return unless run["status"] == "in_progress" && j.fetch("conclusion").nil?
        live = true
      when "queued"
        return unless run["status"] == "in_progress" && j.fetch("conclusion").nil?
        next
      else
        return
      end
      return unless j["runner_id"].is_a?(Integer) && j["runner_id"] > 0
      time = timestamp(j.fetch("started_at"))
      return if time > @clock.call
      started << time
    end
    return if started.empty? || (run["status"] == "in_progress" && !live)
    [run, started.min]
  end
end

MacPush.new(ENV).perform if $PROGRAM_NAME == __FILE__
