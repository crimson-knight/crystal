require "spec"
require "../../../src/compiler/crystal/macros/macro_run_action"

private module MacroRunWalk
  alias Action = Crystal::MacroRunAction

  PUBLICATION = "Only a finished private link may replace the public helper"
  REUSE       = "Only a complete public helper with current records may be reused"

  enum Step : UInt8
    Look
    MakeFolder
    Write
    Rename
    Run
    Done
  end

  enum Cache : UInt8
    Missing
    Empty
    Linked
    Recorded
  end

  # A bit for each observation, from high to low. The solver gets the
  # compiler's actual answers and looks for a disagreement with the rules.
  def self.answer(bits : UInt8) : Action
    Action.decide(staged: bits.bit(4) == 1, regular: bits.bit(3) == 1, nonempty: bits.bit(2) == 1,
      executable: bits.bit(1) == 1, current: bits.bit(0) == 1)
  end

  def self.question : String
    rows = String.build do |io|
      32_u8.times do |bits|
        io << "(and (= facts #{bits}) (= action #{answer(bits).value}))\n"
      end
    end
    <<-SMT
      (set-logic QF_LIA)
      (declare-const facts Int)
      (declare-const action Int)
      (assert (or #{rows}))
      (assert (distinct action
        (ite (>= facts 16)
          (ite (>= facts 30) #{Action::Rename.value} #{Action::Refuse.value})
          (ite (= facts 15) #{Action::Run.value} #{Action::Write.value}))))
      (check-sat)
      SMT
  end

  def self.lookup(cache : Cache) : Step
    linked = cache.linked? || cache.recorded?
    action = Action.decide(staged: false, regular: linked, nonempty: linked, executable: linked, current: cache.recorded?)
    return Step::Run if action.run? && cache.recorded?
    return Step::Write if action.write? && !cache.recorded?
    fail REUSE
  end

  # Each actor owns its pending link. Only rename changes the public file.
  # Linked is the interval before the writer finishes the dependency records.
  def self.advance(step : Step, cache : Cache) : {Step, Cache}
    case step
    when .look?
      {cache.missing? ? Step::MakeFolder : lookup(cache), cache}
    when .make_folder?
      cache = Cache::Empty if cache.missing?
      {lookup(cache), cache}
    when .write?
      fail PUBLICATION unless answer(24_u8).refuse?
      {Step::Rename, cache}
    when .rename?
      fail PUBLICATION unless answer(31_u8).rename?
      {Step::Run, Cache::Linked}
    when .run?
      fail REUSE unless cache.linked? || cache.recorded?
      {Step::Done, Cache::Recorded}
    else
      fail "A finished builder cannot move"
    end
  end

  # Try each next builder, including a crash instead of its next step.
  # Unpublished files left by a crash belong to that builder alone.
  def self.orders(steps : StaticArray(Step, 3), cache : Cache) : UInt32
    count = 0_u32
    steps.each_with_index do |step, index|
      next if step.done?
      steps[index] = Step::Done
      count += orders(steps, cache)
      steps[index], after = advance(step, cache)
      count += orders(steps, after)
      steps[index] = step
    end
    count.zero? ? 1_u32 : count
  end
end

describe Crystal::MacroRunAction do
  describe ".decide" do
    it "checks every file, permission, content, freshness and location combination" do
      if filename = ENV["CRYSTAL_SPEC_MACRO_RUN_QUESTION"]?
        File.write(filename, MacroRunWalk.question)
      end
      32_u8.times do |bits|
        actual = MacroRunWalk.answer(bits)
        if bits >= 16_u8
          actual.should eq(bits >= 30_u8 ? Crystal::MacroRunAction::Rename : Crystal::MacroRunAction::Refuse), MacroRunWalk::PUBLICATION
        else
          actual.should eq(bits == 15_u8 ? Crystal::MacroRunAction::Run : Crystal::MacroRunAction::Write), MacroRunWalk::REUSE
        end
      end
    end

    context "at the boundary of publication" do
      it "renames a complete link before it has dependency records" do
        MacroRunWalk.answer(30_u8).should eq(Crystal::MacroRunAction::Rename)
      end
    end

    context "just past the boundary of publication" do
      it "refuses a link that lacks execute permission" do
        MacroRunWalk.answer(29_u8).rename?.should be_false
        MacroRunWalk.answer(29_u8).should eq(Crystal::MacroRunAction::Refuse)
      end
    end
  end

  describe ".for_file" do
    it "recognizes a real executable with matching records" do
      path = File.realpath(PROGRAM_NAME)
      Crystal::MacroRunAction.for_file(path, staged: false, current: true).should eq(Crystal::MacroRunAction::Run)
    end

    context "at the boundary of reuse" do
      it "rebuilds the same executable when its records expire" do
        path = File.realpath(PROGRAM_NAME)
        Crystal::MacroRunAction.for_file(path, staged: false, current: false).should eq(Crystal::MacroRunAction::Write)
      end
    end

    context "just past the boundary of reuse" do
      it "refuses a searchable directory even with matching records" do
        decision = Crystal::MacroRunAction.for_file(Dir.current, staged: false, current: true)
        decision.run?.should be_false
        decision.should eq(Crystal::MacroRunAction::Write)
      end
    end
  end

  it "checks every two- and three-builder order including a crash before any step" do
    start = Time.instant
    steps = StaticArray(MacroRunWalk::Step, 3).new(MacroRunWalk::Step::Look)
    steps[2] = MacroRunWalk::Step::Done
    pair = MacroRunWalk.orders(steps, MacroRunWalk::Cache::Missing)
    pair.should eq(1_698_u32)
    steps[2] = MacroRunWalk::Step::Look
    trio = MacroRunWalk.orders(steps, MacroRunWalk::Cache::Missing)
    trio.should eq(5_529_492_u32)
    if ENV["CRYSTAL_SPEC_MACRO_RUN_QUESTION"]?
      STDOUT.puts "Macro run orders: #{pair} pairs, #{trio} trios, 0 full builds, #{(Time.instant - start).total_seconds} seconds"
    end
  end
end
