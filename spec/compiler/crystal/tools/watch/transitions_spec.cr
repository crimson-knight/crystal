# crystal: strict
require "spec"
require "compiler/crystal/tools/watch/transitions"

private alias Decisions = Crystal::Watch::Transitions
private alias Route = Decisions::Backend
private alias Request = Decisions::Registration
private alias Batch = Decisions::Batch
private alias Step = Decisions::Step
private alias Scan = Hash(String, Bytes?)

# Record the production choices first, then ask about the raw inputs.
# Zero in a path fact means unregistered, one means missing, and two
# and three represent distinct contents under the same registered path.
private class WatchProof
  record Row, rule : String, facts : String, result : UInt8, expected : UInt8, requirement : String

  getter rows = [] of Row

  def record_routes : Nil
    Route.values.each do |current|
      Request.values.each do |event|
        result = Decisions.backend(current, event)
        facts = "(= state #{current.value}) (= event #{event.value})"
        if current.closed? || event.close?
          @rows << Row.new(Decisions::CLOSED, facts, result.value, Route::Closed.value, Route::Closed.value.to_s)
        else
          expected = current.native? && event.installed? ? Route::Native : Route::Polling
          expression = "(ite (and (= state #{Route::Native.value}) (= event #{Request::Installed.value})) #{Route::Native.value} #{Route::Polling.value})"
          @rows << Row.new(Decisions::COVERAGE, facts, result.value, expected.value, expression)
        end
      end
    end
  end

  def record_batches : Nil
    8_u8.times do |bits|
      stop = bits.bit(0) == 1
      edit = bits.bit(1) == 1
      delay = bits.bit(2) == 1
      result = Decisions.batch(stop, edit, delay)
      facts = "(= stop #{stop}) (= edit #{edit}) (= delay #{delay})"
      if stop
        @rows << Row.new(Decisions::CANCEL, facts, result.value, Batch::Stop.value, Batch::Stop.value.to_s)
      else
        expected = edit ? (delay ? Batch::Debounce : Batch::Deliver) : Batch::Wait
        expression = "(ite edit (ite delay #{Batch::Debounce.value} #{Batch::Deliver.value}) #{Batch::Wait.value})"
        @rows << Row.new(Decisions::DEBOUNCE, facts, result.value, expected.value, expression)
      end
    end
  end

  private def observed(value : UInt8) : Scan
    snapshot = Scan.new
    snapshot["a"] = value == 1 ? nil : value.to_s.to_slice unless value.zero?
    snapshot
  end

  def record_paths : Nil
    4_u8.times do |old|
      4_u8.times do |fresh|
        changes = Decisions.changes(observed(old), observed(fresh))
        facts = "(= state #{old}) (= event #{fresh})"
        result = changes.empty? ? 0_u8 : (changes == ["a"] ? 1_u8 : 2_u8)
        @rows << Row.new(Decisions::CONTENT, facts, result, old == fresh ? 0_u8 : 1_u8, "(ite (= state event) 0 1)")
      end
    end
  end

  def record_owner : Nil
    Step.values.each do |state|
      32_u8.times do |bits|
        stop = bits.bit(0) == 1
        built = bits.bit(1) == 1
        held = bits.bit(2) == 1
        run = bits.bit(3) == 1
        edit = bits.bit(4) == 1
        result = Decisions.advance(state, stop, built, held, run, edit)
        facts = "(= state #{state.value}) (= stop #{stop}) (= built #{built}) (= held #{held}) (= run #{run}) (= edit #{edit})"
        if stop || state.stop?
          @rows << Row.new(Decisions::OWNER, facts, result.value, Step::Stop.value, Step::Stop.value.to_s)
        elsif state.compile?
          expected = !built && held ? Step::Wait : Step::Register
          expression = "(ite (and held (not built)) #{Step::Wait.value} #{Step::Register.value})"
          @rows << Row.new(Decisions::RETRY, facts, result.value, expected.value, expression)
        elsif state.register? || state.launch?
          expected = state.register? && run && built ? Step::Launch : Step::Wait
          expression = "(ite (and (= state #{Step::Register.value}) run built) #{Step::Launch.value} #{Step::Wait.value})"
          @rows << Row.new(Decisions::LAUNCH, facts, result.value, expected.value, expression)
        else
          expected = state.wait? ? (edit ? Step::Changed : Step::Wait) : Step::Compile
          expression = "(ite (= state #{Step::Wait.value}) (ite edit #{Step::Changed.value} #{Step::Wait.value}) #{Step::Compile.value})"
          @rows << Row.new(Decisions::REBUILD, facts, result.value, expected.value, expression)
        end
      end
    end
  end

  def verify : Nil
    @rows.each do |row|
      unless row.result == row.expected
        raise ArgumentError.new("#{row.rule} at #{row.facts} expected #{row.expected}, got #{row.result}")
      end
    end
  end

  # Ask for a counterexample in each group of actual observations.
  def questions : String
    String.build do |io|
      io.puts "(set-logic QF_LIA)"
      %w[state event result].each { |key| io.puts "(declare-const #{key} Int)" }
      %w[stop built held run edit delay].each { |key| io.puts "(declare-const #{key} Bool)" }
      @rows.group_by(&.rule).each do |rule, rows|
        io.puts "(echo \"#{rule}\")\n(push)\n(assert (or"
        rows.each { |row| io.puts "(and #{row.facts} (= result #{row.result}))" }
        io.puts "))\n(assert (distinct result #{rows.first.requirement}))\n(check-sat)\n(pop)"
      end
      io.puts "(exit)"
    end
  end
end

private def observed_watch_proof : WatchProof
  proof = WatchProof.new
  proof.record_routes
  proof.record_batches
  proof.record_paths
  proof.record_owner
  proof
end

# Check the actual error from the proof for each independently broken move.
private def wrong_watch_choice(rule : String) : WatchProof
  proof = observed_watch_proof
  index = proof.rows.index { |row| row.rule == rule } || fail "Missing rule #{rule}"
  previous = proof.rows[index]
  proof.rows[index] = WatchProof::Row.new(rule, previous.facts, previous.result ^ 1_u8, previous.expected, previous.requirement)
  proof
end

# A second, forward comparison starts with source values and path lists.
# Order is observable even when two hash tables compare equal.
private class WatchHistory
  private def content(path : String, replacement : String?) : String?
    return "edited" if path == replacement
    path == "sub/b" ? nil : "shared"
  end

  private def scan(paths : Array(String), replacement : String?) : Scan
    result = Scan.new
    paths.each { |path| result[path] = content(path, replacement).try(&.to_slice) }
    result
  end

  private def compare(before : Array(String), after : Array(String), change : String?) : Nil
    original = scan(before, nil)
    current = scan(after, change)
    forward = after.select { |path| !before.includes?(path) || path == change }
    forward.concat(before.reject { |path| after.includes?(path) })
    reverse = before.select { |path| !after.includes?(path) || path == change }
    reverse.concat(after.reject { |path| before.includes?(path) })

    Decisions.changes(original, current).should eq(forward), Decisions::CONTENT
    current.to_a.should eq(scan(after, change).to_a)
    Decisions.changes(current, current).should be_empty
    Decisions.changes(current, original).should eq(reverse), Decisions::CONTENT
    original.to_a.should eq(scan(before, nil).to_a)
    Decisions.changes(original, original).should be_empty
  end

  def walk : UInt16
    names = ["a", "b", "sub/a", "sub/b"]
    layouts = [] of Array(String)
    0.upto(names.size) do |length|
      names.each_permutation(length) { |paths| layouts << paths.dup }
    end
    layouts.size.should eq(65)
    moves = 0_u16
    layouts.each do |before|
      layouts.each do |after|
        compare(before, after, nil)
        moves += 1_u16
        after.each do |path|
          compare(before, after, path)
          moves += 1_u16
        end
      end
    end
    moves
  end
end

describe Crystal::Watch::Transitions do
  describe ".backend" do
    it "keeps a native set when the replacement is complete" do
      Decisions.backend(Route::Native, Request::Installed).should eq(Route::Native)
    end

    context "at the boundary of native capacity" do
      it "retains the complete polling route until closure" do
        mode = Decisions.backend(Route::Native, Request::Fallback)
        mode.should eq(Route::Polling)
        Decisions.backend(mode, Request::Installed).should eq(Route::Polling)
        Decisions.backend(mode, Request::Close).should eq(Route::Closed)
      end
    end

    context "just past the boundary of an active subscription" do
      it "catches a reopened subscription and a skipped fallback by rule name" do
        expect_raises(ArgumentError, Decisions::CLOSED) { wrong_watch_choice(Decisions::CLOSED).verify }
        expect_raises(ArgumentError, Decisions::COVERAGE) { wrong_watch_choice(Decisions::COVERAGE).verify }
      end
    end
  end

  describe ".batch" do
    it "waits without a change and delivers a drained batch" do
      Decisions.batch(false, false, true).should eq(Batch::Wait)
      Decisions.batch(false, true, false).should eq(Batch::Deliver)
    end

    context "at the boundary of a debounce" do
      it "discards a pending batch on stop" do
        Decisions.batch(false, true, true).should eq(Batch::Debounce)
        Decisions.batch(true, true, true).should eq(Batch::Stop)
      end
    end

    context "just past the boundary of a canceled wait" do
      it "catches a delivered batch and a missed debounce by rule name" do
        expect_raises(ArgumentError, Decisions::CANCEL) { wrong_watch_choice(Decisions::CANCEL).verify }
        expect_raises(ArgumentError, Decisions::DEBOUNCE) { wrong_watch_choice(Decisions::DEBOUNCE).verify }
      end
    end
  end

  describe ".changes" do
    it "compares all ordered subsets, each possible single content edit and each undo with a new scan" do
      WatchHistory.new.walk.should eq(16965_u16)
    end

    context "at the boundary of an absent file" do
      it "distinguishes removal from an already absent registered file" do
        observed = Scan.new
        observed["missing"] = nil
        Decisions.changes(observed, observed).should be_empty
        Decisions.changes(observed, Scan.new).should eq(["missing"])
      end
    end

    context "just past the boundary of the saved observation" do
      it "names a wrong delivered set" do
        expect_raises(ArgumentError, Decisions::CONTENT) { wrong_watch_choice(Decisions::CONTENT).verify }
      end
    end
  end

  describe ".advance" do
    it "checks all input combinations and records the same observations for the solver" do
      proof = observed_watch_proof
      proof.rows.size.should eq(257)
      proof.rows.group_by(&.rule).size.should eq(9)
      if file = ENV["CRYSTAL_WATCH_PROOF"]?
        File.write(file, proof.questions)
      end
      proof.verify
    end

    context "at the boundary of an interrupted compile" do
      it "stops before the first subscription and before a possible launch" do
        Decisions.advance(Step::Compile, true, true, false, true, false).should eq(Step::Stop)
        Decisions.advance(Step::Register, true, true, true, true, false).should eq(Step::Stop)
      end
    end

    context "just past the boundary of a permitted owner action" do
      it "identifies the incorrect action independently at each checkpoint" do
        [Decisions::OWNER, Decisions::RETRY, Decisions::LAUNCH, Decisions::REBUILD].each do |rule|
          expect_raises(ArgumentError, rule) { wrong_watch_choice(rule).verify }
        end
      end
    end
  end
end
