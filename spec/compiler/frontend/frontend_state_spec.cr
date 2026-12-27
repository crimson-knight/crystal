require "../spec_helper"
require "../../support/env"
require "../../../src/compiler/crystal/frontend/frontend_incremental_session"

# Every ordered subset, including the empty one. Use an Int32 at the
# Indexable boundary because its permutation cursor counts down to -1.
private def ordered_frontend_inputs : Array(Array(String))
  names = ["alpha", "bravo", "charlie", "delta"]
  states = [] of Array(String)
  (0_u8..4_u8).each do |length|
    names.each_permutation(length.to_i32) { |order| states << order }
  end
  states
end

private alias SessionRules = Crystal::FrontendIncrementalSession::SessionRules
private alias CheckAction = SessionRules::Action

# Compare the retained settings with the actual constants consumed by the
# program. In particular the raw source path can differ from the expanded one.
private def frontend_constant(program : Crystal::Program, name : String) : String
  setting = program.crystal.types[name].as(Crystal::Const)
  setting.value.as(Crystal::StringLiteral).value
end

private def compiler_library_path(program : Crystal::Program) : String
  frontend_constant(program, "LIBRARY_PATH")
end

private def probe_library_path(
  session : Crystal::FrontendIncrementalSession,
  before : String,
  after : String,
) : Nil
  held = session.@kept_state || fail SessionRules::SETTINGS
  project = held.project
  compiler_library_path(held.program).should(eq(before), SessionRules::SETTINGS)
  project.settings.library_path.should(eq(before), SessionRules::SETTINGS)
  ENV["CRYSTAL_LIBRARY_PATH"] = after
  live = Crystal::FrontendIncrementalSession.compiler_settings(held.program)
  live.library_path.should(eq(after), SessionRules::SETTINGS)
  change = project.compiler_change(project.target, live)
  change.nil?.should(eq(live.library_path == compiler_library_path(held.program)), SessionRules::SETTINGS)
  ENV["CRYSTAL_LIBRARY_PATH"] = before
  restored = Crystal::FrontendIncrementalSession.compiler_settings(held.program)
  project.compiler_change(project.target, restored).should(be_nil, SessionRules::SETTINGS)
  restored.should(eq(project.settings), SessionRules::SETTINGS)
  session.@kept_state.try(&.program).should be(held.program)
end

private def compare_frontend_answer(reply : Crystal::FrontendCheckResponse, fresh : Crystal::FrontendCheckResponse) : Nil
  reply.exit_code.should eq(fresh.exit_code)
  reply.status.should eq(fresh.status)
  reply.entry_filename.should eq(fresh.entry_filename)
  reply.target.should eq(fresh.target)
  reply.warnings_count.should eq(fresh.warnings_count)
  reply.list_of_diagnostics.should eq(fresh.list_of_diagnostics)
  reply.refusal_reason.should eq(fresh.refusal_reason)
end

private def change_library_path(
  session : Crystal::FrontendIncrementalSession,
  request : Crystal::FrontendCheckRequest,
  before : String,
  after : String,
) : Nil
  held = session.@kept_state || fail "missing starting program for #{before}"
  compiler_library_path(held.program).should eq(before)
  ENV["CRYSTAL_LIBRARY_PATH"] = after
  oracle = Crystal::FrontendIncrementalSession.new
  fresh = oracle.check(request)
  fresh.ok?.should(be_true, fresh.list_of_diagnostics.to_s)
  reference = oracle.@kept_state || fail "missing fresh program for #{after}"
  expected = compiler_library_path(reference.program)
  expected.should eq(after)
  oracle.reset

  reply = session.check(request)
  if before == after
    reply.mode.should eq("unchanged")
  else
    reply.exit_code.should(eq(2_u8), "#{before.inspect} to #{after.inspect}")
    reply.mode.should eq("refused")
    reply.refusal_reason.should eq("compiler settings changed")
    reply.retyped_defs_count.should eq(0_u32)
    session.@kept_state.should be_nil
    session.retained_location_count.should eq(0_u32)
    held.program.infer_reuse_record.should be_nil
    held.program.requires.should be_empty
    reply = session.check(request)
    reply.mode.should eq("cold_full")
  end
  compare_frontend_answer(reply, fresh)
  reply.retyped_defs_count.should eq(0_u32)
  current = session.@kept_state || fail "missing rebuilt program for #{after}"
  current.program.same?(held.program).should eq(before == after)
  compiler_library_path(current.program).should eq(expected)
  repeated = session.check(request)
  repeated.mode.should eq("unchanged")
  repeated.retyped_defs_count.should eq(0_u32)
  compare_frontend_answer(repeated, fresh)
  stable = session.@kept_state || fail "lost program on unchanged input"
  stable.program.should be(current.program)
end

describe Crystal::FrontendIncrementalSession do
  it "compares every ordered library path change with a fresh compiler constant" do
    with_tempfile("settings.cr", "minimal.cr") do |entry, prelude|
      File.write(prelude, "")
      File.write(entry, "Crystal::LIBRARY_PATH\n")
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "./minimal")
      states = ordered_frontend_inputs
      states.uniq.size.should eq(65)
      transitions = 0_u16
      with_env("CRYSTAL_LIBRARY_PATH": "") do
        states.each do |source|
          before = source.join(Process::PATH_DELIMITER)
          ENV["CRYSTAL_LIBRARY_PATH"] = before
          session = Crystal::FrontendIncrementalSession.new
          session.@kept_state.should be_nil
          initial = session.check(request)
          initial.ok?.should(be_true, initial.list_of_diagnostics.to_s)
          initial.mode.should eq("cold_full")

          states.each do |destination|
            probe_library_path(session, before, destination.join(Process::PATH_DELIMITER))
            transitions += 1_u16
          end
          source.each_with_index do |name, index|
            {"renamed", "other/#{name}"}.each do |replacement|
              changed = source.dup
              changed[index] = replacement
              probe_library_path(session, before, changed.join(Process::PATH_DELIMITER))
              transitions += 1_u16
            end
          end
          session.check(request).mode.should eq("unchanged")
          session.reset
          session.@kept_state.should be_nil
        end
      end
      transitions.should eq(4_617_u16)
    end
  end

  it "retires and rebuilds the public session for each kind of library path change" do
    with_tempfile("wiring.cr", "wiring_prelude.cr") do |entry, prelude|
      File.write(prelude, "")
      File.write(entry, "Crystal::LIBRARY_PATH\n")
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "./wiring_prelude")
      # Unchanged, add, remove, replace, reorder, rename, move, and a
      # combined deletion and rename. Check both directions of every edit.
      start = ["alpha", "bravo"].join(Process::PATH_DELIMITER)
      with_env("CRYSTAL_LIBRARY_PATH": start) do
        session = Crystal::FrontendIncrementalSession.new
        session.check(request).mode.should eq("cold_full")
        change_library_path(session, request, start, start)
        [
          ["alpha", "bravo", "charlie"],
          ["alpha"],
          ["alpha", "delta"],
          ["bravo", "alpha"],
          ["renamed", "bravo"],
          ["alpha", "other/bravo"],
          ["renamed"],
        ].each do |destination|
          after = destination.join(Process::PATH_DELIMITER)
          change_library_path(session, request, start, after)
          change_library_path(session, request, after, start)
        end
        session.reset
        session.@kept_state.should be_nil
      end
    end
  end
end

describe "Frontend settings read by the compiler" do
  it "matches every installed constant and rejects a change to each live setting" do
    with_tempfile("settings-root") do |dir|
      Dir.mkdir_p(dir)
      root = File.realpath(dir)
      target = File.join(root, "lib_c", "wasm32-wasi")
      Dir.mkdir_p(target)
      File.write(File.join(root, "empty.cr"), "")
      entry = File.join(root, "setting.cr")
      File.write(entry, "true\n")
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty", target: "wasm32-unknown-wasi")
      session = Crystal::FrontendIncrementalSession.new
      with_env("CRYSTAL_PATH": root, "CRYSTAL_LIBRARY_PATH": "/first", "USE_PCRE1": "1") do
        session.check(request).mode.should eq("cold_full")
        held = session.@kept_state || fail SessionRules::SETTINGS
        program = held.program
        saved = held.project.settings
        rule = SessionRules::SETTINGS
        saved.source_path.should(eq(frontend_constant(program, "PATH")), rule)
        saved.library_path.should(eq(compiler_library_path(program)), rule)
        saved.configured_path.should(eq(frontend_constant(program, "DEFAULT_PATH")), rule)
        saved.cache_directory.should(eq(frontend_constant(program, "CACHE_DIR")), rule)
        saved.uses_mica_regex_engine.should(be_false, rule)
        check = ->(expected : SessionRules::CompilerSettings) do
          live = Crystal::FrontendIncrementalSession.compiler_settings(program)
          live.should(eq(expected), rule)
          held.project.compiler_change(held.project.target, live).should(eq("compiler settings changed"), rule)
        end
        expanded = "#{root}#{Process::PATH_DELIMITER}#{target}"
        with_env("CRYSTAL_PATH": expanded) { check.call(saved.copy_with(source_path: expanded)) }
        with_env("CRYSTAL_LIBRARY_PATH": "/second") { check.call(saved.copy_with(library_path: "/second")) }
        original = Crystal::Config.path
        begin
          Crystal::Config.path = "#{original}/other"
          check.call(saved.copy_with(configured_path: Crystal::Config.path))
        ensure
          Crystal::Config.path = original
        end
        Crystal::CacheDir.instance.with_throwaway_directory do
          check.call(saved.copy_with(cache_directory: Crystal::CacheDir.instance.dir))
        end
        session.check(request).mode.should(eq("unchanged"), rule)

        ENV.delete("USE_PCRE1")
        check.call(saved.copy_with(uses_mica_regex_engine: true))
        refused = session.check(request)
        refused.refusal_reason.should(eq("compiler settings changed"), rule)
        refused.exit_code.should eq(2_u8)
        held.program.infer_reuse_record.should be_nil
        session.@kept_state.should be_nil
        session.check(request).mode.should eq("cold_full")
        fresh = session.@kept_state || fail rule
        fresh.project.settings.uses_mica_regex_engine.should(be_true, rule)
        session.check(request).mode.should eq("unchanged")
        session.reset
      end
    end
  end
end

private def project_for_walk : SessionRules::Project
  settings = SessionRules::CompilerSettings.new("src", "lib", "default", "cache", false)
  SessionRules::Project.new("main", "empty", "/app", ["first", "last"], "profile",
    ["one", "two"], ["third", "fourth"], "wasi", settings)
end

# Each bit changes one of the raw arguments. Use the same four stages as
# the live session, in the order in which it may do I/O between decisions.
private def project_refusal(project : SessionRules::Project, changes : UInt16) : String?
  reason = project.entry_change(changes.bit(0) == 1 ? "other" : "main", changes.bit(1) == 1 ? "full" : "empty")
  return reason if reason
  reason = project.path_change(changes.bit(2) == 1 ? "/" : "/app",
    changes.bit(3) == 1 ? ["last", "first"] : ["first", "last"], changes.bit(4) == 1 ? "other" : "profile")
  return reason if reason
  reason = project.option_change(changes.bit(5) == 1,
    changes.bit(6) == 1 ? ["two", "one"] : ["one", "two"], changes.bit(7) == 1 ? ["fourth", "third"] : ["third", "fourth"])
  return reason if reason
  settings = SessionRules::CompilerSettings.new(
    changes.bit(9) == 1 ? "other" : "src", changes.bit(10) == 1 ? "other" : "lib",
    changes.bit(11) == 1 ? "other" : "default", changes.bit(12) == 1 ? "other" : "cache",
    changes.bit(13) == 1)
  project.compiler_change(changes.bit(8) == 1 ? "darwin" : "wasi", settings)
end

# Export only answers returned by the production decisions. Each solver
# question asks for a disagreement with a separate safety property. Visit
# each edge in both directions before leaving its starting state.
private class FrontendSessionWalk
  getter states = 0_u16
  getter moves = 0_u32
  @rows = [] of String
  @violations = [] of String

  def walk(name : String, rule : String, bits : UInt8, property : String, &decision : UInt16 -> Bool) : Nil
    count = 1_u16 << bits
    answers = [] of Bool
    matches = [] of String
    count.times do |word|
      accepted = yield word
      answers << accepted
      matches << "(= n #{word})" if accepted
    end
    count.times do |word|
      bits.times do |bit|
        edge = 1_u16 << bit
        changed = word ^ edge
        fail "#{rule} at #{word} changing bit #{bit}" unless (yield changed) == answers[changed]
        fail "#{rule} at #{word} restoring bit #{bit}" unless (yield (changed ^ edge)) == answers[word]
        @moves += 1_u32
      end
    end
    @states += count
    fail "#{rule} needs both a successful example and a counterexample" if matches.empty? || matches.size == count
    @rows << "; #{rule}"
    @rows << "(define-fun #{name} () Bool (or #{matches.join(" ")}))"
    @rows << "(define-fun violates-#{name} () Bool (and (<= 0 n) (< n #{count}) (xor #{name} #{property})))"
    @violations << "violates-#{name}"
  end

  def question : String
    <<-SMT
      ; Generated by frontend_state_spec.cr from SessionRules. Seek one counterexample.
      (set-logic QF_LIA)
      (declare-const n Int)
      ; Admission bits from low to high: retained, force, pause, missing entry,
      ; two confirmation bits (absent, zero, one, max), three cap bits (four valid, four invalid).
      (define-fun valid () Bool (and (< n 256) (< (mod n 16) 8)))
      (define-fun paused () Bool (>= (mod n 8) 4))
      (define-fun counted () Bool (>= (mod n 64) 16))
      (define-fun retained () Bool (and (= (mod n 4) 1) (not counted)))
      ; Observation bits: two for the previous result and two for the new one
      ; (missing, empty, a, b), present key, then mandatory result.
      (define-fun equal-values () Bool (= (mod n 4) (mod (div n 4) 4)))
      (define-fun present () Bool (>= (mod n 32) 16))
      (define-fun succeeded () Bool (>= (mod n 16) 4))
      ; Project and evidence bits are independent changes. Zero means all match.
      ; Renewal uses the low byte for age, then a source edit and a changed location count.
      #{@rows.join("\n")}
      (assert (or #{@violations.join(" ")}))
      (check-sat)

      SMT
  end
end

private def walk_admission(word : UInt16) : CheckAction
  # Each row includes a cap class, a count, and all 16 admission flag combinations.
  caps = {0_i64, 0_i64, 1_i64, 4_294_967_295_i64, -1_i64, 4_294_967_296_i64, Int64::MIN, Int64::MAX}
  counts = {nil, 0_u32, 1_u32, UInt32::MAX}
  entry = word.bit(3) == 1 ? "" : "main.cr"
  force = word.bit(1) == 1
  pause = word.bit(2) == 1
  count = counts[(word >> 4) & 3_u16]
  cap = caps[word >> 6]
  request = if word < 64_u16
              Crystal::FrontendCheckRequest.new(entry_filename: entry, target: "target", forces_full_recheck: force)
            else
              Crystal::FrontendCheckRequest.new(entry_filename: entry, target: "target", forces_full_recheck: force, memory_limit_bytes: cap)
            end
  plan = SessionRules::Plan.new(request, word.bit(0) == 1, pause, count)
  # Rows in increasing order of the retained, forced and pause flags.
  full = {CheckAction::Full, CheckAction::Verify, CheckAction::Full, CheckAction::Full,
          CheckAction::Pause, CheckAction::Verify, CheckAction::Pause, CheckAction::Pause}
  confirm = {CheckAction::Confirm, CheckAction::Confirm, CheckAction::Confirm, CheckAction::Confirm,
             CheckAction::Pause, CheckAction::Pause, CheckAction::Pause, CheckAction::Pause}
  row = count.nil? ? full : confirm
  expected = if word >= 256_u16
               "memory_limit_bytes must be between 0 and 4294967295, got #{cap}"
             elsif entry.empty?
               "entry_filename is required"
             end
  action = expected ? CheckAction::Error : row[word & 7_u16]
  unless plan.action == action && plan.problem == expected
    fail "#{SessionRules::ADMISSION} at #{word}, expected #{action} and #{expected.inspect}, got #{plan}"
  end
  unless plan.confirming == count && plan.full_action == row[word & 4_u16]
    fail "#{SessionRules::CONFIRMATION} at #{word}, expected count #{count.inspect}, got #{plan}"
  end
  plan.action
end

private def walk_project(project : SessionRules::Project, word : UInt16) : Bool
  reasons = {"entry file changed", "prelude changed", "CRYSTAL_PATH changed", "CRYSTAL_PATH changed",
             "target profile changed", "target profile content changed", "defines changed", "excluded warning paths changed",
             "target changed", "compiler settings changed", "compiler settings changed", "compiler settings changed",
             "compiler settings changed", "compiler settings changed"}
  expected = reasons[word.trailing_zeros_count] unless word.zero?
  reason = project_refusal(project, word)
  unless reason == expected
    rule = word.trailing_zeros_count >= 9 ? SessionRules::SETTINGS : SessionRules::PROJECT
    fail "#{rule} at #{word}, expected #{expected.inspect}, got #{reason.inspect}"
  end
  reason.nil?
end

private def observations_for_walk(word : UInt16) : SessionRules::Observations
  SessionRules::Observations.new(
    blocked: word.bit(0) == 1,
    attempts: UInt64::MAX,
    completed: word.bit(1) == 1 ? 0_u64 : UInt64::MAX,
    same_source_count: word.bit(2) == 0,
    same_sources: word.bit(3) == 0,
    same_contents: word.bit(4) == 0,
    same_run_count: word.bit(5) == 0,
    same_runs: word.bit(6) == 0,
  )
end

describe "Frontend session decisions" do
  it "checks every admission, project, observation and renewal move and its undo" do
    started = Time.instant
    walk = FrontendSessionWalk.new
    walk.walk("verify", SessionRules::ADMISSION, 9_u8, "(and valid retained)") { |word| walk_admission(word).verify? }
    walk.walk("pause", SessionRules::CONFIRMATION, 9_u8, "(and valid paused (not retained))") { |word| walk_admission(word).pause? }
    walk.walk("confirm", SessionRules::CONFIRMATION, 9_u8, "(and valid counted (not paused))") { |word| walk_admission(word).confirm? }
    walk.walk("cold", SessionRules::ADMISSION, 9_u8, "(and valid (not (or retained paused counted)))") { |word| walk_admission(word).full? }

    project = project_for_walk
    walk.walk("project", SessionRules::PROJECT, 14_u8, "(= n 0)") { |word| walk_project(project, word) }
    walk.walk("intact", SessionRules::EVIDENCE, 10_u8, "(= n 0)") do |word|
      evidence = observations_for_walk(word)
      intact = SessionRules.intact?(evidence.complete?, word.bit(7) == 0, word.bit(8) == 0, word.bit(9) == 0)
      fail "#{SessionRules::EVIDENCE} at #{word}" unless intact == word.zero?
      intact
    end
    walk.walk("publish", SessionRules::PUBLICATION, 4_u8, "(= n 0)") do |word|
      warnings = {0_u32, 1_u32, 2_u32, UInt32::MAX}[word & 3_u16]
      publish = SessionRules.publish?(warnings, word.bit(2) == 0, word.bit(3) == 0)
      fail "#{SessionRules::PUBLICATION} at #{word}" unless publish == word.zero?
      publish
    end

    values = {nil, "", "first", "second"}
    walk.walk("observed", SessionRules::OBSERVED, 6_u8, "(and present equal-values (or (< n 32) succeeded))") do |word|
      match = SessionRules.observed?(word.bit(4) == 1, values[word & 3_u16], values[(word >> 2) & 3_u16],
        required: word.bit(5) == 1)
      expected = {16_u8, 21_u8, 26_u8, 31_u8, 53_u8, 58_u8, 63_u8}.includes?(word)
      fail "#{SessionRules::OBSERVED} at #{word}" unless match == expected
      match
    end
    walk.walk("helper", SessionRules::HELPER, 5_u8, "(and succeeded (or (not present) equal-values))") do |word|
      answer = SessionRules::HelperAnswer.new(word.bit(4) == 1, values[word & 3_u16], values[(word >> 2) & 3_u16])
      expected = (4_u16..15_u16).includes?(word) || {21_u8, 26_u8, 31_u8}.includes?(word)
      fail "#{SessionRules::HELPER} at #{word}" unless answer.complete? == expected
      answer.complete?
    end
    walk.walk("append", SessionRules::HELPER, 5_u8, "(not (and present equal-values))") do |word|
      answer = SessionRules::HelperAnswer.new(word.bit(4) == 1, values[word & 3_u16], values[(word >> 2) & 3_u16])
      duplicate = {16_u8, 21_u8, 26_u8, 31_u8}.includes?(word)
      fail "#{SessionRules::HELPER} at #{word}" unless answer.append? == !duplicate
      answer.append?
    end
    walk.walk("keep", SessionRules::RENEWAL, 10_u8, "(and (< 0 n) (< n 64))") do |word|
      age = (word & 255_u16).to_u8
      locations = word.bit(9) == 0 ? 0_u32 : UInt32::MAX
      keep = SessionRules.keep?(age, word.bit(8) == 0, 0_u32, locations)
      fail "#{SessionRules::RENEWAL} at #{word}" unless keep == (1_u16..63_u16).includes?(word)
      keep
    end
    walk.states.should eq(20_624_u16)
    walk.moves.should eq(269_056_u32)
    question = walk.question
    if path = ENV["CRYSTAL_SPEC_SESSION_QUESTION"]?
      File.write(path, question)
      STDOUT.puts "Session rules: #{walk.states} cases, #{walk.moves} moves and undos, 0 builds, #{(Time.instant - started).total_seconds} seconds"
    end
    question.should eq(File.read(File.join(__DIR__, "frontend_session.smt2")))
  end

  it "chooses the explicit target, then the profile, with only an absent profile defaulting to the host" do
    {nil, "", "wasi"}.each do |profile|
      SessionRules.effective_target("explicit", profile).should(eq("explicit"), SessionRules::PROJECT)
      SessionRules.effective_target("", profile).should(eq(profile), SessionRules::PROJECT)
    end
  end

  it "distinguishes a failed lookup from an empty wildcard for every ordered input selection" do
    paths = ordered_frontend_inputs
    project = project_for_walk
    paths.each_with_index do |before, source|
      original = project.copy_with(list_of_search_paths: before, list_of_defines: before, list_of_excluded_warning_paths: before)
      SessionRules.same_lookup?(before, nil).should(be_false, SessionRules::EVIDENCE)
      paths.each_with_index do |after, destination|
        unchanged = source == destination
        SessionRules.same_lookup?(before, after).should(eq(unchanged), SessionRules::EVIDENCE)
        original.path_change("/app", after, "profile").nil?.should(eq(unchanged), SessionRules::PROJECT)
        original.option_change(false, after, before).nil?.should(eq(unchanged), SessionRules::PROJECT)
        original.option_change(false, before, after).nil?.should(eq(unchanged), SessionRules::PROJECT)
        original.path_change("/app", before, "profile").should(be_nil, SessionRules::PROJECT)
        original.option_change(false, before, before).should(be_nil, SessionRules::PROJECT)
        SessionRules.same_lookup?(before, before).should(be_true, SessionRules::EVIDENCE)
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  it "validates before the pause and lets confirmation replace a forced retained check" do
    with_tempfile("options.cr", "bare.cr") do |entry, bare|
      File.write(entry, "true\n")
      File.write(bare, "")
      session = Crystal::FrontendIncrementalSession.new
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "./bare")
      forced = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "./bare", forces_full_recheck: true,
        memory_limit_bytes: 4_294_967_295_i64)
      session.check(request).mode.should eq("cold_full")
      {nil, 0_u32, 1_u32, UInt32::MAX}.each do |count|
        held = session.@kept_state || fail SessionRules::CONFIRMATION
        paused = expect_raises(Crystal::FrontendIncrementalSession::ColdPassRequired, "frontend requires a fresh heap") do
          session.check(forced, pause_before_full: true, confirming: count)
        end
        paused.retyped.should(eq(count), SessionRules::CONFIRMATION)
        session.@kept_state.should be_nil
        held.program.infer_reuse_record.should be_nil
        session.retained_location_count.should eq(0_u32)
        restored = session.check(forced, confirming: paused.retyped)
        restored.exit_code.should eq(0_u8)
        restored.mode.should(eq(count.nil? ? "cold_full" : "incremental_retype"), SessionRules::CONFIRMATION)
        restored.retyped_defs_count.should(eq(count || 0_u32), SessionRules::CONFIRMATION)
        session.check(request, pause_before_full: true).mode.should eq("unchanged")
      end
      {-1_i64, 4_294_967_296_i64}.each do |bytes|
        held = session.@kept_state || fail SessionRules::ADMISSION
        invalid = Crystal::FrontendCheckRequest.new(memory_limit_bytes: bytes, forces_full_recheck: true)
        error = session.check(invalid, pause_before_full: true, confirming: 0_u32)
        error.exit_code.should eq(1_u8)
        error.list_of_diagnostics.should eq([Crystal::FrontendDiagnostic.new(
          message: "memory_limit_bytes must be between 0 and 4294967295, got #{bytes}")])
        held.program.infer_reuse_record.should be_nil
        session.@kept_state.should be_nil
        session.check(request).mode.should eq("cold_full")
      end
      session.reset
    end
  end

  it "retains an identical helper answer and never repairs a conflict by observing the original again" do
    {"", "other", nil}.each do |second|
      program = Crystal::Program.new
      record = Crystal::FrontendIncrementalSession::CheckedSourceRecord.new
      program.frontend_check = true
      program.infer_reuse_record = record
      args = ["view", "out"]
      record.complete_for?(program).should(be_true, SessionRules::EVIDENCE)
      {"", second, ""}.each_with_index do |output, index|
        program.begin_frontend_observation
        record.complete_for?(program).should(be_false, SessionRules::EVIDENCE)
        record.add_program_run("helper", args, output)
        record.complete_for?(program).should(be_false, SessionRules::EVIDENCE) if index.zero?
        program.record_macro_program_run("helper", args)
        accepted = index.zero? || second == ""
        record.complete_for?(program).should(eq(accepted), SessionRules::HELPER)
        record.list_of_program_runs.size.should(eq(accepted ? 1_u8 : 2_u8), SessionRules::HELPER)
        record.list_of_program_runs.first.output.should eq("")
        if accepted
          record.blocked_reason.should be_nil
        else
          record.blocked_reason.should(eq("conflicting helper observations"), SessionRules::HELPER)
        end
      end
      program.frontend_observations.should eq(3_u64)
    end
  end
end

describe Crystal::FrontendIncrementalSession do
  it "rechecks observed environment values through enum evaluation, hooks and method_missing" do
    key = "CRYSTAL_FRONTEND_NESTED_SETTING"
    value = %({{ env("#{key}") ? 2_u8 : 1_u8 }})
    enum_source = <<-CRYSTAL
      macro selected_number
        #{value}
      end
      enum Choice : UInt8
        Result = selected_number
      end
      CRYSTAL
    inherited = <<-CRYSTAL
      class Base
        macro inherited
          RESULT = #{value}
        end
      end
      class Child < Base
      end
      CRYSTAL
    finished = <<-CRYSTAL
      class Wrapper
        macro finished
          RESULT = #{value}
        end
      end
      CRYSTAL
    missing = <<-CRYSTAL
      class MissingExample
        macro method_missing(call)
          #{value}
        end
      end
      MissingExample.new.answer
      CRYSTAL
    with_tempfile("nested-setting.cr") do |entry|
      request = Crystal::FrontendCheckRequest.new(entry_filename: entry, prelude: "empty")
      {enum_source, inherited, finished, missing}.each do |source|
        File.write(entry, source)
        session = Crystal::FrontendIncrementalSession.new
        with_env({key => nil}) do
          initial = session.check(request)
          initial.ok?.should(be_true, "#{source}\n#{initial.list_of_diagnostics}")
          session.check(request).mode.should eq("unchanged")
          {"", nil}.each do |next_value|
            saved = session.@kept_state || fail SessionRules::OBSERVED
            saved.source_record.env_value_by_name[key].should(eq(ENV[key]?), SessionRules::OBSERVED)
            ENV[key] = next_value
            refused = session.check(request)
            refused.exit_code.should(eq(2_u8), SessionRules::OBSERVED)
            refused.refusal_reason.should eq("environment variable #{key} changed")
            saved.program.infer_reuse_record.should be_nil
            session.@kept_state.should be_nil
            retry_reply = session.check(request)
            retry_reply.mode.should eq("cold_full")
            compare_frontend_answer(retry_reply, Crystal::FrontendIncrementalSession.new.check(request))
            current = session.@kept_state || fail SessionRules::OBSERVED
            current.source_record.env_value_by_name[key].should(eq(next_value), SessionRules::OBSERVED)
            session.check(request).mode.should eq("unchanged")
          end
          session.reset
        end
      end
    end
  end
end

# Direct examples give the boundary and first refusal for each rule.
describe Crystal::FrontendIncrementalSession::SessionRules::Plan do
  describe ".new" do
    it "verifies an ordinary saved project" do
      request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr")
      SessionRules::Plan.new(request, true, false, nil).action.should eq(CheckAction::Verify)
    end

    context "at the boundary" do
      it "pauses a forced check at the largest wasm32 cap" do
        request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr", forces_full_recheck: true, memory_limit_bytes: 4_294_967_295_i64)
        plan = SessionRules::Plan.new(request, true, true, nil)
        plan.problem.should be_nil
        plan.action.should eq(CheckAction::Pause)
      end
    end

    context "just past the boundary" do
      it "rejects an oversized cap first even when the entry is missing" do
        request = Crystal::FrontendCheckRequest.new(memory_limit_bytes: 4_294_967_296_i64)
        plan = SessionRules::Plan.new(request, true, true, 0_u32)
        plan.action.pause?.should be_false
        plan.action.should eq(CheckAction::Error)
        plan.problem.should eq("memory_limit_bytes must be between 0 and 4294967295, got 4294967296")
      end
    end
  end

  describe "#mode" do
    it "reports the ordinary first pass" do
      request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr")
      SessionRules::Plan.new(request, false, false, nil).mode.should eq("cold_full")
    end

    context "at the boundary" do
      it "recognizes confirmation of zero replacements" do
        request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr")
        SessionRules::Plan.new(request, true, false, 0_u32).mode.should eq("incremental_retype")
      end
    end

    context "just past the boundary" do
      it "reports a cold result on a full pass without a count" do
        request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr")
        plan = SessionRules::Plan.new(request, true, false, nil)
        plan.full_action.confirm?.should be_false
        plan.mode.should eq("cold_full")
      end
    end
  end

  describe "#diagnostic_mode" do
    it "preserves the origin of a warm read failure" do
      request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr")
      plan = SessionRules::Plan.new(request, true, false, nil)
      plan.diagnostic_mode(true).should eq("incremental_retype")
      plan.mode.should eq("cold_full")
    end

    context "at the boundary" do
      it "retains the mode of the largest confirmation count" do
        request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr")
        plan = SessionRules::Plan.new(request, false, false, UInt32::MAX)
        plan.diagnostic_mode(false).should eq("incremental_retype")
      end
    end

    context "just past the boundary" do
      it "leaves a first request cold when neither event occurred" do
        request = Crystal::FrontendCheckRequest.new(entry_filename: "main.cr")
        plan = SessionRules::Plan.new(request, false, false, nil)
        plan.action.verify?.should be_false
        plan.diagnostic_mode(false).should eq("cold_full")
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession::SessionRules::Observations do
  describe "#complete?" do
    it "accepts one charged and recorded answer" do
      observations_for_walk(0_u16).copy_with(attempts: 1_u64, completed: 1_u64).complete?.should be_true
    end

    context "at the boundary" do
      it "allows an empty record and matching counts through UInt64::MAX" do
        complete = observations_for_walk(0_u16)
        complete.copy_with(attempts: 0_u64, completed: 0_u64).complete?.should be_true
        complete.complete?.should be_true
      end
    end

    context "just past the boundary" do
      it "rejects one lost or extra observation and an equal-sized substitution" do
        complete = observations_for_walk(0_u16)
        complete.copy_with(completed: UInt64::MAX - 1_u64).complete?.should be_false
        complete.copy_with(attempts: UInt64::MAX - 1_u64).complete?.should be_false
        complete.copy_with(same_runs: false).complete?.should be_false
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession::SessionRules::Project do
  describe "#entry_change" do
    it "accepts the retained entry and prelude" do
      project_for_walk.entry_change("main", "empty").should be_nil
    end

    context "at the boundary" do
      it "reports a cleared prelude for the same entry" do
        project_for_walk.entry_change("main", "").should eq("prelude changed")
      end
    end

    context "just past the boundary" do
      it "reports the entry first when both inputs change" do
        refusal = project_for_walk.entry_change("other", "full")
        refusal.should_not be_nil
        refusal.should eq("entry file changed")
      end
    end
  end

  describe "#path_change" do
    it "accepts the retained directory, ordered paths and profile" do
      project_for_walk.path_change("/app", ["first", "last"], "profile").should be_nil
    end

    context "at the boundary" do
      it "reports a cleared profile when the search paths match" do
        project_for_walk.path_change("/app", ["first", "last"], "").should eq("target profile changed")
      end
    end

    context "just past the boundary" do
      it "reports directory or search order changes before a profile change" do
        project = project_for_walk
        refusal = project.path_change("/", ["first", "last"], "")
        refusal.should_not be_nil
        refusal.should eq("CRYSTAL_PATH changed")
        project.path_change("/app", ["last", "first"], "").should eq("CRYSTAL_PATH changed")
      end
    end
  end

  describe "#option_change" do
    it "accepts unchanged profile bytes, defines and warning exclusions" do
      project_for_walk.option_change(false, ["one", "two"], ["third", "fourth"]).should be_nil
    end

    context "at the boundary" do
      it "reports removal of the last warning exclusion" do
        project_for_walk.option_change(false, ["one", "two"], ["third"]).should eq("excluded warning paths changed")
      end
    end

    context "just past the boundary" do
      it "reports profile bytes before defines and defines before exclusions" do
        project = project_for_walk
        refusal = project.option_change(true, ["one"], ["third"])
        refusal.should_not be_nil
        refusal.should eq("target profile content changed")
        project.option_change(false, ["one"], ["third"]).should eq("defines changed")
      end
    end
  end

  describe "#compiler_change" do
    it "accepts an independently built copy of the retained settings" do
      settings = SessionRules::CompilerSettings.new("src", "lib", "default", "cache", false)
      project_for_walk.compiler_change("wasi", settings).should be_nil
    end

    context "at the boundary" do
      it "reports a change in just the regex engine" do
        settings = SessionRules::CompilerSettings.new("src", "lib", "default", "cache", true)
        project_for_walk.compiler_change("wasi", settings).should eq("compiler settings changed")
      end
    end

    context "just past the boundary" do
      it "reports the target first when compiler settings also change" do
        settings = SessionRules::CompilerSettings.new("src", "lib", "default", "cache", true)
        refusal = project_for_walk.compiler_change("other", settings)
        refusal.should_not be_nil
        refusal.should eq("target changed")
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession::SessionRules::HelperAnswer do
  describe "#conflict?" do
    it "accepts a first answer" do
      SessionRules::HelperAnswer.new(known: false, previous: nil, current: "ok").conflict?.should be_false
    end

    context "at the boundary" do
      it "accepts repeated empty or missing output as equal" do
        SessionRules::HelperAnswer.new(known: true, previous: "", current: "").conflict?.should be_false
        SessionRules::HelperAnswer.new(known: true, previous: nil, current: nil).conflict?.should be_false
      end
    end

    context "just past the boundary" do
      it "detects changed output and distinguishes empty output from a missing result" do
        changed = SessionRules::HelperAnswer.new(known: true, previous: "ok", current: "other")
        changed.conflict?.should be_true
        changed.complete?.should be_false
        SessionRules::HelperAnswer.new(known: true, previous: "", current: nil).conflict?.should be_true
        SessionRules::HelperAnswer.new(known: true, previous: nil, current: "").conflict?.should be_true
      end
    end
  end

  describe "#append?" do
    it "records the first attempt even when output is missing" do
      SessionRules::HelperAnswer.new(known: false, previous: nil, current: "ok").append?.should be_true
      SessionRules::HelperAnswer.new(known: false, previous: nil, current: nil).append?.should be_true
    end

    context "at the boundary" do
      it "keeps a separate record when output changes or disappears" do
        SessionRules::HelperAnswer.new(known: true, previous: "ok", current: "other").append?.should be_true
        SessionRules::HelperAnswer.new(known: true, previous: "", current: nil).append?.should be_true
      end
    end

    context "just past the boundary" do
      it "skips a repeated answer including empty or missing output" do
        SessionRules::HelperAnswer.new(known: true, previous: "ok", current: "ok").append?.should be_false
        SessionRules::HelperAnswer.new(known: true, previous: "", current: "").append?.should be_false
        SessionRules::HelperAnswer.new(known: true, previous: nil, current: nil).append?.should be_false
      end
    end
  end

  describe "#complete?" do
    it "accepts a successful first answer" do
      SessionRules::HelperAnswer.new(known: false, previous: nil, current: "ok").complete?.should be_true
    end

    context "at the boundary" do
      it "accepts empty output on the first and repeated calls" do
        SessionRules::HelperAnswer.new(known: false, previous: nil, current: "").complete?.should be_true
        SessionRules::HelperAnswer.new(known: true, previous: "", current: "").complete?.should be_true
      end
    end

    context "just past the boundary" do
      it "rejects changed output and missing answers" do
        SessionRules::HelperAnswer.new(known: true, previous: "ok", current: "other").complete?.should be_false
        SessionRules::HelperAnswer.new(known: false, previous: nil, current: nil).complete?.should be_false
        SessionRules::HelperAnswer.new(known: true, previous: nil, current: nil).complete?.should be_false
        SessionRules::HelperAnswer.new(known: true, previous: "", current: nil).complete?.should be_false
      end
    end
  end
end

describe Crystal::FrontendIncrementalSession::SessionRules do
  describe ".effective_target" do
    it "prefers the explicit target" do
      SessionRules.effective_target("darwin", "wasi").should eq("darwin")
    end

    context "at the boundary" do
      it "passes even an empty profile triple on for validation" do
        SessionRules.effective_target("", "wasi").should eq("wasi")
        SessionRules.effective_target("", "").should eq("")
      end
    end

    context "just past the boundary" do
      it "selects no triple when both sources omit it" do
        SessionRules.effective_target("", nil).should be_nil
      end
    end
  end

  describe ".observed?" do
    it "recognizes the same bytes on a repeated file read" do
      SessionRules.observed?(true, "text", "text").should be_true
    end

    context "at the boundary" do
      it "accepts a missing optional file and a successful empty command" do
        SessionRules.observed?(true, nil, nil).should be_true
        SessionRules.observed?(true, "", "", required: true).should be_true
      end
    end

    context "just past the boundary" do
      it "rejects an omitted key, a changed read and a failed command" do
        SessionRules.observed?(false, nil, nil).should be_false
        SessionRules.observed?(true, nil, "").should be_false
        SessionRules.observed?(true, nil, nil, required: true).should be_false
      end
    end
  end

  describe ".same_lookup?" do
    it "accepts a repeated ordered resolution" do
      SessionRules.same_lookup?(["a", "b"], ["a", "b"]).should be_true
    end

    context "at the boundary" do
      it "accepts an unchanged empty wildcard" do
        SessionRules.same_lookup?([] of String, [] of String).should be_true
      end
    end

    context "just past the boundary" do
      it "rejects a missing result and reversed paths" do
        SessionRules.same_lookup?([] of String, nil).should be_false
        SessionRules.same_lookup?(["a", "b"], ["b", "a"]).should be_false
      end
    end
  end

  describe ".publish?" do
    it "publishes a clean verified program" do
      SessionRules.publish?(0_u32, true, true).should be_true
    end

    context "at the boundary" do
      it "publishes only after the last read completes" do
        SessionRules.publish?(0_u32, false, true).should be_false
        SessionRules.publish?(0_u32, true, true).should be_true
      end
    end

    context "just past the boundary" do
      it "rejects the first warning and a single special file" do
        SessionRules.publish?(1_u32, true, true).should be_false
        SessionRules.publish?(0_u32, true, false).should be_false
      end
    end
  end

  describe ".intact?" do
    it "permits a complete record with all inventories" do
      SessionRules.intact?(true, true, true, true).should be_true
    end

    context "at the boundary" do
      it "requires the last observed directory" do
        SessionRules.intact?(true, true, true, false).should be_false
        SessionRules.intact?(true, true, true, true).should be_true
      end
    end

    context "just past the boundary" do
      it "rejects a lost attempt, input or file stamp" do
        SessionRules.intact?(false, true, true, true).should be_false
        SessionRules.intact?(true, false, true, true).should be_false
        SessionRules.intact?(true, true, false, true).should be_false
      end
    end
  end

  describe ".keep?" do
    it "reuses the first verified warm request" do
      SessionRules.keep?(1_u8, true, 1_u32, 1_u32).should be_true
    end

    context "at the boundary" do
      it "retains an unchanged table through request 63" do
        SessionRules.keep?(63_u8, true, UInt32::MAX, UInt32::MAX).should be_true
      end
    end

    context "just past the boundary" do
      it "renews at 64 or when one location changes" do
        SessionRules.keep?(0_u8, true, 0_u32, 0_u32).should be_false
        SessionRules.keep?(64_u8, true, 1_u32, 1_u32).should be_false
        SessionRules.keep?(63_u8, true, 1_u32, 2_u32).should be_false
        SessionRules.keep?(63_u8, false, 1_u32, 1_u32).should be_false
      end
    end
  end
end
