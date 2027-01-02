# frozen_string_literal: true
require "open3"
require "tmpdir"
require "yaml"
require_relative "../choose_prose_checks"

ROOT = File.expand_path("../..", __dir__)
PROGRAM = File.join(ROOT, "scripts/choose_prose_checks.rb")
JOBS = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/fork-ci.yml")), aliases: true).fetch("jobs")
GIT = { "GIT_AUTHOR_NAME" => "AgentC", "GIT_AUTHOR_EMAIL" => "agent_c@agentc.consulting",
        "GIT_COMMITTER_NAME" => "AgentC", "GIT_COMMITTER_EMAIL" => "agent_c@agentc.consulting" }.freeze

def git(*args, input: "")
  out, err, status = Open3.capture3(GIT, "git", *args, stdin_data: input)
  raise err unless status.success?
  out.strip
end

# Write an actual tree, including type and mode changes, independently of
# the host's executable bit and case sensitivity.
def revision(changes, parent = nil)
  git("read-tree", parent || "--empty")
  update = changes.map do |name, value|
    if value.nil?
      "0 #{"0" * 40}\t#{name}\0"
    else
      mode, data = value.is_a?(Array) ? value : ["100644", value]
      oid = mode == "160000" ? data : git("hash-object", "-w", "--stdin", input: data)
      "#{mode} #{oid}\t#{name}\0"
    end
  end.join
  git("update-index", "-z", "--index-info", input: update) unless update.empty?
  git("commit-tree", git("write-tree"), *[("-p" if parent), parent].compact, input: "Prose fixture\n")
end

def check(label, base, head, only = false, docs = only, mac: "skip", event: "pull_request", error: nil)
  env = { "EVENT_NAME" => event, "BASE_SHA" => base, "HEAD_SHA" => head, "MACOS_DECISION" => mac }
  out, err, status = Open3.capture3(env, "ruby", "--disable-gems", PROGRAM)
  success = if error
              status.exitstatus == 2 && out.empty? && err == "::error::choose_prose_checks: #{error}\n"
            else
              status.success? && err.empty? && out == "docs_only=#{only}\ncheck_docs=#{docs}\n"
            end
  raise "#{label}: exit #{status.exitstatus} #{out.inspect} #{err.inspect}" unless success
  puts "ok   prose #{label}"
end

Dir.mktmpdir("prose") do |dir|
  Dir.chdir(dir) do
    git("init", "-q")
    first = revision("README.md" => "one\n", "LICENSE" => "license\n")
    edit = revision({ "README.md" => "two\n" }, first)
    check("one edit", first, edit, true)
    check("missing or empty change set", first, first)
    # The inputs below are the audited set. Expanding eligibility requires
    # checking the consumers of the added names as well.
    audited = %w[
      README.md LICENSE AGENTS.md CHANGELOG.md CODE_OF_CONDUCT.md CONTRIBUTING.md
      CRYSTAL_1_20_0_KB.md INCREMENTAL_PLAN.md NOTICE.md SECURITY.md UPGRADING.md
      WASM_CAPABILITIES.md WASM_GUIDE.md WASM_NEXT_STEPS.md docs_c4_implementation_notes.md
      .github/CONTRIBUTING.md .github/SUPPORT.md .github/pull_request_template.md
      benchmarks/type_worklist/README.md notes/upstream-1.22.3.md notes/upstream-sync.md
      doc/big_num.md doc/compress_mica.md doc/encoding_mica.md doc/http_tls_opt_in.md
      doc/regex_mica.md doc/rfc-map.md doc/yaml_mica.md
      IC_PHASE_0_DOCS.md IC_PHASE_1_WATCH.md IC_PHASE_2_CACHE.md IC_PHASE_3_PARALLEL_PARSE.md
      IC_PHASE_4_CODEGEN_CACHE.md IC_PHASE_5_PARALLEL_CHECKS.md IC_PHASE_6_SIGNATURES.md
      IC_PHASE_7_SEMANTIC.md .claude/skills/strict-crystal/SKILL.md
      .claude/skills/strict-crystal/references/measurement.md
      .claude/skills/strict-crystal/references/style.md
    ]
    raise "review the prose inventory" unless ProseChecks::PROSE.sort == audited.sort
    check("all audited paths", first, revision(audited.to_h { |f| [f, "new\n"] }, first), true)
    check("deletion", edit, revision({ "LICENSE" => nil }, edit), true)
    check("both ends qualify", first, revision({ "README.md" => nil, "AGENTS.md" => "one\n" }, first), true)
    check("base advanced", revision({ "source.cr" => "a\n" }, first), edit, true)
    check("native decision wins", first, edit, mac: "run")
    check("mixed", first, revision({ "src/string.cr" => "code\n" }, edit))
    check("inbound rename", first, revision({ "README.md" => nil, "WASM.md" => "one\n" }, first))
    source = revision({ "spec/data/README.md" => "one\n" }, first)
    check("out of spec data", source, revision({ "spec/data/README.md" => nil, "AGENTS.md" => "one\n" }, source))

    ["WASM.md", "SEPARATION.md", "doc/upstream-decisions/a.md", "doc/changelogs/a.md", "spec/data/example.md",
     "unknown.md", "vendor/README.md", "README.md.bak", "Readme.md", "README.md\nLICENSE", "doc/a\tb.md"].each do |file|
      check(file.dump, first, revision({ file => "content\n" }, first))
    end
    %w[scripts/choose_prose_checks.rb scripts/build_fork_docs.sh scripts/test/prose_checks_test.rb
       scripts/test/build_fork_docs_test.rb].each do |file|
      check("proof #{file}", first, revision({ file => "content\n" }, edit), false, true, mac: "run")
    end
    check("mode only", first, revision({ "README.md" => ["100755", "one\n"] }, first))
    check("executable with new text", first, revision({ "README.md" => ["100755", "new\n"] }, first))
    link = revision({ "README.md" => ["120000", "LICENSE"] }, first)
    check("to link", first, link)
    check("from link", link, revision({ "README.md" => "new\n" }, link))
    check("gitlink", first, revision({ "README.md" => ["160000", first] }, first))
    check("binary", first, revision({ "README.md" => "prefix\0more" }, first))
    check("empty addition", first, revision({ "AGENTS.md" => "" }, first))
    check("missing base", nil, edit, error: "invalid BASE_SHA")
    check("missing head", first, nil, error: "invalid HEAD_SHA")
    check("non-hex head", first, "x" * 40, error: "invalid HEAD_SHA")
    check("short head", first, edit[0, 39], error: "invalid HEAD_SHA")
    check("overlong head", first, edit + "0", error: "invalid HEAD_SHA")
    check("unknown head", first, "b" * 40, error: "git merge-base failed")
    check("unrelated", first, revision("README.md" => "other\n"), error: "git merge-base failed")
    check("missing decision", first, edit, mac: nil, error: "invalid Mac decision")
    check("wrong decision", first, edit, mac: "SKIP", error: "invalid Mac decision")
    ["push", "workflow_dispatch", "pull_request_target", "unknown", nil].each do |event|
      check("event #{event.inspect}", nil, nil, event: event)
    end
    real = ENV.fetch("PATH")
    File.write("git", <<~'SH')
      #!/bin/sh
      case "$1" in
        merge-base)
          if [ "$BROKEN" = base ]; then echo incomplete; else echo "$BASE_SHA"; fi ;;
        diff)
          case "$*" in
            *--raw*)
              if [ "$BROKEN" = raw ]; then printf 'broken\0README.md\0'; exit; fi
              printf ':100644 100644 %s %s M\0README.md\0' "$BASE_SHA" "$HEAD_SHA"
              if [ "$BROKEN" = failed ]; then exit 1; fi ;;
            *)
              case "$BROKEN" in
                cut) printf '1\t0\tREADME.md' ;;
                missing) exit 0 ;;
                extra) printf '1\t0\tLICENSE\0' ;;
                repeat) printf '1\t0\tREADME.md\0001\t0\tREADME.md\0' ;;
                failed_stats) printf '1\t0\tREADME.md\0'; exit 1 ;;
              esac ;;
          esac ;;
      esac
    SH
    File.chmod(0o755, "git")
    begin
      ENV["PATH"] = "#{Dir.pwd}:#{real}"
      { "base" => "invalid merge base", "raw" => "invalid file record",
        "failed" => "git diff failed", "failed_stats" => "git diff failed",
        "cut" => "incomplete change list", "missing" => nil, "extra" => nil,
        "repeat" => nil }.each do |fault, message|
        ENV["BROKEN"] = fault
        check("partial output #{fault}", first, edit, error: message)
      end
    ensure
      ENV["PATH"] = real
      ENV.delete("BROKEN")
    end
  end
end

def expect(label, actual, wanted)
  raise "#{label}: got #{actual.inspect}, expected #{wanted.inspect}" unless actual == wanted
  puts "ok   workflow #{label}"
end

decision = JOBS.fetch("macos-decision")
%w[decision linux_arches docs_only check_docs].each do |output|
  expect(output, decision.dig("outputs", output), "${{ steps.choose.outputs.#{output} }}")
end
expect("history", decision["steps"].first.dig("with", "fetch-depth"), 0)
choose = decision["steps"].find { |step| step["id"] == "choose" }
expect("Mac first", choose["run"].include?('decision="$(LINUX_ARCHES_OUTPUT="$GITHUB_OUTPUT" scripts/choose_macos_jobs.sh)"'), true)
expect("Mac output", choose["run"].include?('echo "decision=${decision}" >> "$GITHUB_OUTPUT"'), true)
expect("prose output", choose["run"].include?('MACOS_DECISION="$decision" ruby --disable-gems scripts/choose_prose_checks.rb >> "$GITHUB_OUTPUT"'), true)
%w[prose_checks build_fork_docs].each do |test|
  expect("runs #{test} fixture", decision["steps"].any? { |s| s["run"].to_s.include?("scripts/test/#{test}_test.rb") }, true)
end
# A verified prose decision must continue to block every Mac entry.
# Check the complete guards, including the optional default-push check.
selection = "needs.macos-decision.outputs.decision == 'run'"
passed = %w[linux wasm32-simd llvm15-simd macos-runner macos-decision].map { |id| "needs.#{id}.result == 'success'" }
replacement = "github.repository == 'crimson-knight/crystal' && github.event_name == 'push' && " \
              "github.ref == 'refs/heads/incremental-compilation' && github.run_attempt == '1' && " \
              "needs.newer-push.result == 'success' && needs.newer-push.outputs.superseded == '1'"
build_guard = "!cancelled() && #{passed.join(' && ')} && #{selection} && !(#{replacement})"
part_guard = "!cancelled() && needs.macos-build.result == 'success' && #{selection}"
%w[macos-build macos macos-compiler].each do |name|
  job = JOBS.fetch(name)
  expect("#{name} guard", job.fetch("if"), name == "macos-build" ? build_guard : part_guard)
  expect("#{name} dependency", job.fetch("needs").include?("macos-decision"), true)
  expect("#{name} limit", job.fetch("timeout-minutes"), 100)
end
expect("upstream guard", JOBS.dig("no-upstream-merge", "if"), "github.event_name == 'pull_request'")
expect("runner independent", JOBS["macos-runner"].values_at("needs", "if"), [nil, nil])
docs = JOBS.fetch("documentation")
expect("render limit", docs.fetch("timeout-minutes"), 10)
expect("render dependency", docs.fetch("needs"), ["macos-decision"])
expect("render command", docs["steps"].last["run"], "scripts/build_fork_docs.sh")
expect("render guard", docs["if"], "github.event_name == 'pull_request' && needs.macos-decision.result == 'success' && needs.macos-decision.outputs.check_docs == 'true'")

# Check the exact Actions status function, then exercise each input to the
# disjunction. Without !cancelled(), Actions silently requires success().
terms = { "github.event_name" => "pull_request", "needs.macos-decision.result" => "success",
          "needs.macos-decision.outputs.decision" => "skip", "needs.macos-decision.outputs.linux_arches" => '["x86_64"]',
          "needs.macos-decision.outputs.docs_only" => "true",
          "needs.macos-decision.outputs.check_docs" => "true" }
fallback = terms.map { |key, value| "#{key} != '#{value}'" }.join(" || ")
%w[linux-build wasm32-simd llvm15-simd].each do |name|
  job = JOBS.fetch(name)
  expect("#{name} dependency", job["needs"], ["macos-decision"])
  expect("#{name} live fallback", job["if"], "${{ !cancelled() && (#{fallback}) }}")
end
expect("Linux parts after build", JOBS.dig("linux", "if"), "${{ !cancelled() && needs.linux-build.result == 'success' }}")
expect("Linux dependency", JOBS.dig("linux", "needs"), ["linux-build", "macos-decision"])
coverage = JOBS.dig("spec-slice-coverage", "if")
report = JOBS.fetch("spec-slice-coverage").fetch("steps").last.fetch("env")
legs = %w[linux wasm32-simd llvm15-simd]
passed = legs.map { |leg| "needs.#{leg}.result == 'success'" }
linux = passed.join(" && ")
live = "github.event_name != 'pull_request' || !cancelled() || (#{linux})"
rule = "A Mac cancellation after Linux passed must still check every Linux slice"
expect(rule, coverage, "always() && (#{live}) && (#{fallback})")
expect("Linux result at coverage", report.fetch("LINUX_JOBS"), "${{ (#{linux}) && 'passed' || 'failed' }}")

# Evaluate the actual clauses. In a canceled PR the last expression of
# the first clause separates a Mac follow-up from an early cancellation.
clauses = coverage.sub("(#{linux})", "linux_passed").delete_prefix("always() && (").delete_suffix(")").split(") && (")
predicates = terms.map { |key, value| "#{key} != '#{value}'" }
cases = 0
[false, true].repeated_permutation(predicates.size + 1 + legs.size) do |inputs|
  canceled = inputs[predicates.size]
  results = passed.zip(inputs.last(legs.size)).to_h
  outcomes = predicates.zip(inputs).to_h.merge("!cancelled()" => !canceled)
  outcomes["linux_passed"] = linux.split(" && ").all? { |test| results.fetch(test) }
  actual = clauses.all? { |clause| clause.split(" || ").any? { |test| outcomes.fetch(test) } }
  full_run = outcomes.fetch("github.event_name != 'pull_request'")
  verified_prose = inputs.first(predicates.size).none?
  early_cancellation = canceled && inputs.last(legs.size).include?(false)
  wanted = full_run || (!early_cancellation && !verified_prose)
  raise "#{rule}: #{outcomes.inspect}, #{results.inspect}" unless actual == wanted
  cases += 1
end
expect("coverage combinations", cases, 1_024)

# The follow-up belongs only to a PR with a canceled Mac job and no Mac
# failure. A failed job must still require the complete set of Mac lists.
mac = %w[macos-build macos macos-compiler]
healthy = mac.map { |job| "needs.#{job}.result != 'failure'" }.join(" && ")
interrupted = mac.map { |job| "needs.#{job}.result == 'cancelled'" }.join(" || ")
expect("Mac follow-up only on cancellation without failure", report.fetch("MACOS_JOBS"),
       "${{ (github.event_name == 'pull_request' && #{healthy} && (#{interrupted})) && 'cancelled' || 'finished' }}")

read_terms = JOBS.dig("linux-build", "if").scan(/([\w.-]+) != '([^']+)'/)
expect("all conditions including the architecture list", read_terms.to_h, terms)
run = lambda do |provided, canceled|
  !canceled && read_terms.any? { |key, value| provided[key] != value }
end
expect("only exact prose", run.call(terms, false), false)
expect("ARM keeps its jobs", run.call(terms.merge("needs.macos-decision.outputs.linux_arches" => '["x86_64","aarch64"]'), false), true)
terms.each_key do |key|
  expect("missing #{key}", run.call(terms.merge(key => nil), false), true)
end
["failure", "skipped", "cancelled"].each do |outcome|
  input = terms.merge("needs.macos-decision.result" => outcome)
  expect("live decision #{outcome}", run.call(input, false), true)
  expect("canceled workflow #{outcome}", run.call(input, true), false)
end
%w[push workflow_dispatch].each do |event|
  expect("force full matrix on #{event}", run.call(terms.merge("github.event_name" => event), false), true)
end

# Exercise the exact final step. Failed selectors must leave no partial
# output that could cause a later consumer to omit Linux ARM jobs.
Dir.mktmpdir("selection") do |dir|
  Dir.chdir(dir) do
    git("init", "-q")
    Dir.mkdir("scripts")
    Dir.mkdir("temp")
    %w[choose_macos_jobs.sh choose_prose_checks.rb].each do |file|
      File.symlink(File.join(ROOT, "scripts", file), File.join("scripts", file))
    end
    published = File.join(dir, "results")
    base = revision("README.md" => "first\n")
    prose = revision({ "README.md" => "second\n" }, base)
    shared = revision({ "src/new_lock.cr" => "state = Atomic(Int32).new(0)\n" }, prose)
    native = revision({ "src/lib_c.cr" => "lib LibC\nend\n" }, base)
    env = YAML.safe_load(File.read(File.join(ROOT, ".github/workflows/fork-ci.yml")), aliases: true)
              .fetch("env").slice("NATIVE_BINDING_PATHS", "LINUX_ARM_PATHS")
    env.merge!("RUNNER_TEMP" => File.join(dir, "temp"), "GITHUB_OUTPUT" => published, "BASE_SHA" => base)
    verify = lambda do |event, head, code, expected|
      File.write(published, "previous=value\n")
      out, err, status = Open3.capture3(env.merge("EVENT_NAME" => event, "HEAD_SHA" => head),
                                       "/bin/bash", "-c", choose.fetch("run"))
      raise "selection failed #{event} #{head}: #{status} #{out} #{err}" unless status.exitstatus == code
      lines = File.readlines(published, chomp: true)
      raise "partial selection #{lines.inspect}" unless lines == ["previous=value"] + expected
      raise "staged output left behind" unless Dir.children("temp").empty?
      puts "ok   combined #{event} #{head} exit #{code}"
    end
    both = 'linux_arches=["x86_64","aarch64"]'
    regular = %w[docs_only=false check_docs=false]
    verify.call("pull_request", prose, 0, ['linux_arches=["x86_64"]', "decision=skip", "docs_only=true", "check_docs=true"])
    verify.call("pull_request", shared, 0, [both, "decision=skip", *regular])
    verify.call("pull_request", native, 0, [both, "decision=run", *regular])
    verify.call("push", prose, 0, [both, "decision=run", *regular])
    verify.call("pull_request", nil, 2, [])
    File.unlink("scripts/choose_prose_checks.rb")
    File.write("scripts/choose_prose_checks.rb", "puts 'docs_only=true'\nexit 3\n")
    verify.call("pull_request", prose, 3, [])
  end
end
