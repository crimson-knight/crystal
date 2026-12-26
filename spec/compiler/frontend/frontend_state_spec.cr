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

private def compiler_library_path(program : Crystal::Program) : String
  setting = program.crystal.types["LIBRARY_PATH"].as(Crystal::Const)
  setting.value.as(Crystal::StringLiteral).value
end

# Ask the same preflight that check uses, leaving the retained graph
# intact so that a branch and its undo need only one starting program.
class Crystal::FrontendIncrementalSession
  def request_refusal_for_spec(request : Crystal::FrontendCheckRequest) : String
    kept = @kept_state || raise "missing retained program"
    diagnostics = [] of Crystal::FrontendDiagnostic
    verify_matching_request(kept, request.entry_filename, request, diagnostics)
    raise "unexpected host failure" unless diagnostics.empty?
    ""
  rescue ex : Crystal::InferReuse::Refusal
    ex.message || raise "missing refusal reason"
  end
end

private def probe_library_path(
  session : Crystal::FrontendIncrementalSession,
  request : Crystal::FrontendCheckRequest,
  before : String,
  after : String,
) : Nil
  held = session.@kept_state || fail "missing starting program"
  compiler_library_path(held.program).should eq(before)
  session.request_refusal_for_spec(request).should eq("")
  ENV["CRYSTAL_LIBRARY_PATH"] = after
  # This is what define_crystal_constants would store on a fresh program.
  fresh = Crystal::CrystalLibraryPath.default_path
  fresh.should eq(after)
  expected = before == fresh ? "" : "compiler settings changed"
  session.request_refusal_for_spec(request).should(eq(expected), "#{before.inspect} to #{after.inspect}")
  ENV["CRYSTAL_LIBRARY_PATH"] = before
  session.request_refusal_for_spec(request).should eq("")
  restored = session.@kept_state || fail "lost the starting program"
  restored.program.should be(held.program)
  compiler_library_path(restored.program).should eq(before)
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
            probe_library_path(session, request, before, destination.join(Process::PATH_DELIMITER))
            transitions += 1_u16
          end
          source.each_with_index do |name, index|
            {"renamed", "other/#{name}"}.each do |replacement|
              changed = source.dup
              changed[index] = replacement
              probe_library_path(session, request, before, changed.join(Process::PATH_DELIMITER))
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
