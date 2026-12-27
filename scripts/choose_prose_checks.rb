# frozen_string_literal: true
# Extra PR-only decision after choose_macos_jobs.sh. Keep its whole-file
# platform answer. Only a nonempty set of known prose can replace Linux CI.
require "open3"

module ProseChecks
  module_function

  # WASM.md, SEPARATION.md, doc/upstream-decisions and doc/changelogs
  # have consumers in the other checks. New paths keep the normal matrix.
  PROSE = %w[
    README.md LICENSE AGENTS.md CHANGELOG.md CODE_OF_CONDUCT.md CONTRIBUTING.md
    CRYSTAL_1_20_0_KB.md INCREMENTAL_PLAN.md NOTICE.md SECURITY.md UPGRADING.md
    WASM_CAPABILITIES.md WASM_GUIDE.md WASM_NEXT_STEPS.md docs_c4_implementation_notes.md
    .github/CONTRIBUTING.md .github/SUPPORT.md .github/pull_request_template.md
    benchmarks/type_worklist/README.md notes/upstream-1.22.3.md notes/upstream-sync.md
    doc/big_num.md doc/compress_mica.md doc/encoding_mica.md doc/http_tls_opt_in.md
    doc/regex_mica.md doc/rfc-map.md doc/yaml_mica.md
    IC_PHASE_0_DOCS.md IC_PHASE_1_WATCH.md IC_PHASE_2_CACHE.md IC_PHASE_3_PARALLEL_PARSE.md
    IC_PHASE_4_CODEGEN_CACHE.md IC_PHASE_5_PARALLEL_CHECKS.md IC_PHASE_6_SIGNATURES.md
    IC_PHASE_7_SEMANTIC.md
    .claude/skills/strict-crystal/SKILL.md
    .claude/skills/strict-crystal/references/measurement.md
    .claude/skills/strict-crystal/references/style.md
  ].freeze
  PROOF = %w[
    scripts/choose_prose_checks.rb scripts/build_fork_docs.sh
    scripts/test/prose_checks_test.rb scripts/test/build_fork_docs_test.rb
  ].freeze
  MODES = { "A" => "000000 100644", "D" => "100644 000000", "M" => "100644 100644" }.freeze
  SHA = /\A[0-9a-f]{40}\z/.freeze

  def git(*args)
    text, _, status = Open3.capture3("git", *args)
    raise "git #{args.first} failed" unless status.success?
    text.b
  end

  def records(*args)
    raw = git(*args)
    return [] if raw.empty?
    raise "incomplete change list" unless raw.end_with?("\0")
    raw.delete_suffix("\0").split("\0", -1)
  end

  def choose
    return [false, false] unless ENV["EVENT_NAME"] == "pull_request"
    mac = ENV["MACOS_DECISION"]
    raise "invalid Mac decision" unless %w[run skip].include?(mac)
    base, head = %w[BASE_SHA HEAD_SHA].map do |key|
      value = ENV[key].to_s
      raise "invalid #{key}" unless SHA.match?(value)
      value
    end
    start = git("merge-base", base, head).strip
    raise "invalid merge base" unless SHA.match?(start)
    diff = ["diff", "--no-renames", "--no-ext-diff", "--no-textconv", "-z"]
    # A rename must qualify at both names. Compare modes before reading the
    # contents, so an ordinary code change only needs the tree metadata.
    paths = {}
    eligible = mac == "skip"
    records(*diff, "--raw", "--no-abbrev", start, head, "--").each_slice(2) do |meta, path|
      entry = /\A:(\d{6} \d{6}) [0-9a-f]{40} [0-9a-f]{40} ([A-Z])\z/.match(meta)
      raise "invalid file record" unless entry && path && !path.empty? && !paths.key?(path)
      paths[path] = true
      eligible &&= PROSE.include?(path) && MODES[entry[2]] == entry[1]
    end
    return [false, !(PROOF & paths.keys).empty?] if paths.empty? || !eligible

    # Git reports binary inputs with a dash and empty changes with zeroes.
    stats = records(*diff, "--numstat", start, head, "--")
    text = stats.all? do |line|
      added, removed, file = line.split("\t", 3)
      paths.delete(file) && /\A\d+\z/.match?(added) && /\A\d+\z/.match?(removed) &&
        added.to_i + removed.to_i > 0
    end
    only = text && paths.empty?
    [only, only]
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    only, check = ProseChecks.choose
    puts "docs_only=#{only}", "check_docs=#{check}"
  rescue RuntimeError, SystemCallError => error
    warn "::error::choose_prose_checks: #{error.message}"
    exit 2
  end
end
