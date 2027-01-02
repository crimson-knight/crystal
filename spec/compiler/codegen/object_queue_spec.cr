# crystal: strict
require "../../spec_helper"
require "../../../src/compiler/crystal/codegen/object_queue"

# The queue is private to the compiler. Give only this suite a way to
# exercise the same producer, receivers and failure handling as codegen.
class Crystal::Compiler
  alias ObjectQueueForSpec = ObjectQueue
end

private alias ObjectQueue = Crystal::Compiler::ObjectQueueForSpec
private alias ObjectUnit = Crystal::Compiler::CompilationUnit

# The workers need only the identity of a unit. A unit can have no resident
# module when its bitcode lives on disk. The CLI spec exercises LLVM itself.
private def object_unit : ObjectUnit
  ObjectUnit.new(Crystal::Compiler.new, "example", nil, ".", false)
end

# Each quantity carries its observed value and its expression over the raw
# inputs. The same comparisons feed Spec and the counterexample questions.
private class ObjectQueueProof
  private alias Inputs = Tuple(UInt32, UInt32, UInt32, UInt32)
  private record Check, rule : String, inputs : Inputs, result : UInt32, expected : Quantity, observed : Quantity

  private record Quantity, value : UInt64, term : String do
    def otherwise(other : Quantity) : Quantity
      Quantity.new(value.zero? ? other.value : value, "(ite (= #{term} 0) #{other.term} #{term})")
    end

    def present : Quantity
      Quantity.new(value.zero? ? 0_u64 : 1_u64, "(ite (= #{term} 0) 0 1)")
    end

    def twice : Quantity
      Quantity.new(value * 2_u64, "(* 2 #{term})")
    end

    def limited_by(limit : Quantity) : Quantity
      Quantity.new(value < limit.value ? value : limit.value, "(ite (< #{term} #{limit.term}) #{term} #{limit.term})")
    end
  end

  SUCCESS  = "Successful workers return normally"
  FAILURE  = "A failed worker reaches the caller"
  FIRST    = "The first reported error wins"
  CAPACITY = "Capacity is bounded by the batch and twice the worker count"
  PREPARE  = "A worker failure stops preparation of the next unit"
  DROP     = "A surviving worker drops buffered work after a worker failure"
  PRODUCER = "Active workers drop buffered work after a producer failure"

  @checks = [] of Check

  # Zero means success. A positive value identifies the exception by slot.
  def completion(outcomes : Array(UInt8), reported : UInt8) : Nil
    inputs = {outcomes[0].to_u32, (outcomes[1]? || 0_u8).to_u32, (outcomes[2]? || 0_u8).to_u32, (outcomes[3]? || 0_u8).to_u32}
    first = Quantity.new(inputs[0].to_u64, "a").otherwise(
      Quantity.new(inputs[1].to_u64, "b").otherwise(
        Quantity.new(inputs[2].to_u64, "c").otherwise(Quantity.new(inputs[3].to_u64, "d"))))
    result = Quantity.new(reported.to_u64, "result")
    if first.value.zero?
      @checks << Check.new(SUCCESS, inputs, reported.to_u32, first, result)
    else
      @checks << Check.new(FAILURE, inputs, reported.to_u32, first.present, result.present)
      @checks << Check.new(FIRST, inputs, reported.to_u32, first, result) unless reported.zero?
    end
  end

  def capacity(workers : UInt32, units : UInt32) : Nil
    result = ObjectQueue.channel_capacity(workers, units)
    limit = Quantity.new(workers.to_u64, "a").twice.limited_by(Quantity.new(units.to_u64, "b"))
    @checks << Check.new(CAPACITY, {workers, units, 0_u32, 0_u32}, result, limit, Quantity.new(result.to_u64, "result"))
  end

  # Count callbacks for the specific unit beyond the last permitted one.
  def stopped(rule : String, calls : UInt32) : Nil
    @checks << Check.new(rule, {0_u32, 0_u32, 0_u32, 0_u32}, calls, Quantity.new(0_u64, "0"), Quantity.new(calls.to_u64, "result"))
  end

  def verify(section : String) : Nil
    @checks.should_not be_empty
    # Exercise serialization in every run. The optional export is for the
    # separate solver run and is written before a faulty trial can fail.
    questions = String.build do |io|
      io << "(set-logic QF_LIA)\n"
      %w[a b c d result].each { |name| io << "(declare-const #{name} Int)\n" }
      @checks.group_by(&.rule).each do |rule, rows|
        io << "(echo \"#{rule}\")\n(push)\n(assert (or false"
        rows.each do |row|
          io << "\n(and (= result #{row.result})"
          io << " (= a #{row.inputs[0]}) (= b #{row.inputs[1]}) (= c #{row.inputs[2]}) (= d #{row.inputs[3]})"
          io << " (distinct #{row.expected.term} #{row.observed.term}))"
        end
        io << "))\n(check-sat)\n(pop)\n"
      end
      io << "(exit)\n"
    end
    questions.includes?("(check-sat)").should be_true
    if prefix = ENV["CRYSTAL_OBJECT_QUEUE_PROOF"]?
      File.write("#{prefix}.#{section}.smt2", questions)
    end
    @checks.each do |check|
      check.observed.value.should eq(check.expected.value), check.rule
    end
  end
end

# Two workers hold distinct units. The iterator returns a third unit for
# the single buffer. Its next step happens only after that send completes.
private class BufferedObjectFailure
  @input = Channel(ObjectUnit).new(1)
  @started = Channel(ObjectUnit).new(2)
  @release = Channel(Nil).new
  @finished = Channel(ObjectUnit).new(4)
  @units = Array(ObjectUnit).new(4) { object_unit }
  @prepared = [] of ObjectUnit
  @queue : ObjectQueue
  getter error : Exception

  def initialize(@producer_fails : Bool)
    @queue = ObjectQueue.new(@input)
    @error = Exception.new(@producer_fails ? "prepare fourth" : "compile first")
  end

  # The channel is full and both receivers are busy. A blocked send sees
  # the failure close without consuming the buffered unit under test.
  private def observe_close : Nil
    select
    when @input.send(@units[3])
      fail "accepted a fourth unit with the buffer full"
    when timeout(5.seconds)
      fail "failure did not close the full channel"
    end
  rescue Channel::ClosedError
    @input.closed?.should be_true
    @queue.failed?.should be_true
  end

  private def compile(unit : ObjectUnit) : Nil
    if unit.same?(@units[0]) || unit.same?(@units[1])
      @started.send(unit)
      @release.receive?
      raise @error if !@producer_fails && unit.same?(@units[0])
      observe_close
    end
    @finished.send(unit)
  end

  private def started_unit : ObjectUnit
    select
    when unit = @started.receive
      unit
    when timeout(5.seconds)
      fail "both workers must hold their units before buffering the next"
    end
  end

  private def before_preparation(unit : ObjectUnit) : ObjectUnit
    if unit.same?(@units[2])
      active = [started_unit, started_unit]
      active.includes?(@units[0]).should be_true
      active.includes?(@units[1]).should be_true
    elsif unit.same?(@units[3])
      @queue.failed?.should be_false
      @prepared.should eq(@units.first(3))
      select
      when @input.send(unit)
        fail "the third unit must still occupy the buffer"
      else
        # Both active calls are still waiting for the release signal.
      end
      unless @producer_fails
        @release.close
        observe_close
      end
    end
    unit
  end

  def exercise : Nil
    @queue.run do |queue|
      2_u8.times { queue.start { |unit| compile(unit) } }
      queue.produce(@units.each.map { |unit| before_preparation(unit) }) do |unit|
        @prepared << unit
        raise @error if @producer_fails && unit.same?(@units[3])
      end
    ensure
      @release.close
    end
  end

  def verify : Nil
    @input.closed?.should be_true
    @input.receive?.should be_nil
    @finished.close
    finished = [] of ObjectUnit
    while unit = @finished.receive?
      finished << unit
    end
    finished.count(@units[1]).should eq(1)
    finished.count(@units[0]).should eq(@producer_fails ? 1 : 0)
    finished.includes?(@units[3]).should be_false

    proof = ObjectQueueProof.new
    if @producer_fails
      @prepared.should eq(@units)
      proof.stopped(ObjectQueueProof::PRODUCER, finished.count(@units[2]).to_u32)
      proof.verify("producer")
    else
      proof.stopped(ObjectQueueProof::DROP, finished.count(@units[2]).to_u32)
      proof.stopped(ObjectQueueProof::PREPARE, @prepared.count(@units[3]).to_u32)
      proof.verify("worker")
    end
  end
end

private class ObjectWorkerHistory
  record Trial, outcomes : Array(UInt8), reported : UInt8

  @units = Array(ObjectUnit).new(4) { object_unit }
  @trials = [] of Trial

  # Give each worker a unit before releasing any of them. The first failure
  # closes input. Observing that close orders it before the next failure.
  private def run(order : Array(UInt8), failures : UInt8) : Trial
    jobs = Channel(ObjectUnit).new
    started = Channel(ObjectUnit).new
    finished = Channel(UInt8).new
    gates = order.map { Channel(Nil).new }
    errors = Array.new(order.size) { |slot| Exception.new("object #{slot}") }
    outcomes = [] of UInt8
    reported = 0_u8
    begin
      ObjectQueue.new(jobs).run do |queue|
        order.size.times do
          queue.start do |unit|
            slot = @units.index!(unit).to_u8
            started.send(unit)
            gates[slot].receive
            begin
              raise errors[slot] if failures.bit(slot) == 1
            ensure
              finished.send(slot)
            end
          end
        end
        order.each_index do |slot|
          jobs.send(@units[slot])
          started.receive.should be(@units[slot])
        end
        order.each do |slot|
          first_failure = failures.bit(slot) == 1 && outcomes.all?(&.zero?)
          outcomes << (failures.bit(slot) == 1 ? slot + 1_u8 : 0_u8)
          gates[slot].send(nil)
          finished.receive.should eq(slot)
          if first_failure
            select
            when jobs.receive?
              queue.failed?.should be_true
            when timeout(5.seconds)
              fail "Worker failure did not close the input"
            end
          end
        end
      end
    rescue ex
      index = errors.index(ex) || raise ex
      ex.message.should eq("object #{index}")
      reported = index.to_u8 + 1_u8
    end
    jobs.closed?.should be_true
    outcomes.size.should eq(order.size)
    Trial.new(outcomes, reported)
  end

  def walk : UInt16
    [1_u8, 2_u8, 3_u8, 4_u8].each do |count|
      [0_u8, 1_u8, 2_u8, 3_u8].first(count).each_permutation do |order|
        (1_u8 << count).times do |mask|
          @trials << run(order, mask)
        end
      end
    end
    proof = ObjectQueueProof.new
    @trials.each { |trial| proof.completion(trial.outcomes, trial.reported) }
    proof.verify("completion")
    @trials.size.to_u16
  end
end

describe ObjectQueue do
  describe ".channel_capacity" do
    it "limits the buffer to two units per worker or the smaller batch" do
      proof = ObjectQueueProof.new
      (0_u32..4_u32).each do |workers|
        (0_u32..9_u32).each { |units| proof.capacity(workers, units) }
      end
      [0_u32, 1_u32, 2_147_483_647_u32, 2_147_483_648_u32, UInt32::MAX].each do |workers|
        [0_u32, 1_u32, 2_147_483_647_u32, 4_294_967_294_u32, UInt32::MAX].each do |units|
          proof.capacity(workers, units)
        end
      end
      proof.verify("capacity")
      ObjectQueue.channel_capacity(1_u32, 1_u32).should eq(1_u32)
    end

    context "at the boundary of two slots per worker" do
      it "uses the exact lower, equal and upper values" do
        ObjectQueue.channel_capacity(2_u32, 3_u32).should eq(3_u32)
        ObjectQueue.channel_capacity(2_u32, 4_u32).should eq(4_u32)
        ObjectQueue.channel_capacity(2_u32, 5_u32).should eq(4_u32)
      end
    end

    context "just past the boundary of a doubled UInt32" do
      it "clamps before narrowing even at the widest input" do
        ObjectQueue.channel_capacity(2_147_483_647_u32, UInt32::MAX).should eq(4_294_967_294_u32)
        ObjectQueue.channel_capacity(2_147_483_648_u32, UInt32::MAX).should eq(UInt32::MAX)
        ObjectQueue.channel_capacity(UInt32::MAX, UInt32::MAX).should eq(UInt32::MAX)
        ObjectQueue.channel_capacity(UInt32::MAX, 0_u32).should eq(0_u32)
        # An Array can supply at most Int32::MAX units to Channel.new.
        ObjectQueue.channel_capacity(UInt32::MAX, 2_147_483_647_u32).to_i32.should eq(Int32::MAX)
        expect_raises(OverflowError, "Arithmetic overflow") do
          ObjectQueue.channel_capacity(UInt32::MAX, 2_147_483_648_u32).to_i32
        end
      end
    end
  end

  describe "#produce" do
    it "prepares and submits each healthy unit in order" do
      units = [object_unit, object_unit]
      prepared = [] of ObjectUnit
      compiled = [] of ObjectUnit
      ObjectQueue.new(Channel(ObjectUnit).new(1)).run do |queue|
        queue.start { |unit| compiled << unit }
        queue.produce(units.each) { |unit| prepared << unit }
      end
      prepared.should eq(units)
      compiled.should eq(units)
    end

    context "at the boundary with one pending unit" do
      it "delivers a prepared final unit on normal close" do
        jobs = Channel(ObjectUnit).new(1)
        last = object_unit
        ObjectQueue.new(jobs).run do |queue|
          queue.produce([last].each) { |unit| unit.should be(last) }
        end
        jobs.receive?.should be(last)
        jobs.receive?.should be_nil
      end

      it "finishes the survivor and stops preparation after a worker fails" do
        failure = BufferedObjectFailure.new(producer_fails: false)
        expect_raises(Exception, "compile first") { failure.exercise }.should be(failure.error)
        failure.verify
      end
    end

    context "just past the boundary when the producer fails" do
      it "keeps the failing unit out of the buffer" do
        jobs = Channel(ObjectUnit).new(2)
        first = object_unit
        last = object_unit
        error = Exception.new("prepare last")
        expect_raises(Exception, "prepare last") do
          ObjectQueue.new(jobs).run do |queue|
            queue.produce([first, last].each) { |unit| raise error if unit.same?(last) }
          end
        end.should be(error)
        jobs.receive?.should be(first)
        jobs.receive?.should be_nil
      end

      it "joins both active workers and discards pending work" do
        failure = BufferedObjectFailure.new(producer_fails: true)
        expect_raises(Exception, "prepare fourth") { failure.exercise }.should be(failure.error)
        failure.verify
      end
    end
  end

  describe "#run" do
    it "walks every success and failure order for one through four workers" do
      ObjectWorkerHistory.new.walk.should eq(442_u16)
    end

    context "at the boundary with empty input" do
      it "finishes all receivers when the producer has no work" do
        jobs = Channel(ObjectUnit).new
        ObjectQueue.new(jobs).run do |queue|
          2_u8.times { queue.start { fail "unexpected work" } }
          queue.failed?.should be_false
        end
        jobs.closed?.should be_true
      end
    end

    context "just past the boundary when preparation fails" do
      it "propagates a producer failure and wakes idle receivers" do
        jobs = Channel(ObjectUnit).new
        error = Exception.new("prepare")
        expect_raises(Exception, "prepare") do
          ObjectQueue.new(jobs).run do |queue|
            2_u8.times { queue.start { fail "unexpected work" } }
            raise error
          end
        end.should be(error)
        jobs.closed?.should be_true
      end
    end
  end

  describe "#start" do
    it "drains buffered units once on normal close" do
      jobs = Channel(ObjectUnit).new(2)
      first = object_unit
      last = object_unit
      finished = [] of ObjectUnit
      ObjectQueue.new(jobs).run do |queue|
        jobs.send(first)
        jobs.send(last)
        jobs.close
        queue.start { |unit| finished << unit }
      end
      finished.should eq([first, last])
    end

    context "at the boundary with one active worker" do
      it "joins a worker still holding the final unit" do
        jobs = Channel(ObjectUnit).new
        released = Channel(Nil).new
        finished = Channel(Nil).new(1)
        ObjectQueue.new(jobs).run do |queue|
          queue.start do
            released.receive
            finished.send(nil)
          end
          jobs.send(object_unit)
          released.send(nil)
        end
        select
        when finished.receive
          jobs.closed?.should be_true
        else
          fail "producer returned while a worker was active"
        end
      end
    end

    context "just past the boundary when the last worker fails" do
      it "delivers a late failure after the last send and a normal close" do
        jobs = Channel(ObjectUnit).new(1)
        unit = object_unit
        error = Exception.new("late")
        expect_raises(Exception, "late") do
          ObjectQueue.new(jobs).run do |queue|
            jobs.send(unit)
            jobs.close
            queue.start do |received|
              received.should be(unit)
              raise error
            end
          end
        end.should be(error)
        jobs.closed?.should be_true
      end
    end
  end

  describe "#failed?" do
    it "remains false when the queue drains normally" do
      jobs = Channel(ObjectUnit).new(1)
      queue = ObjectQueue.new(jobs)
      queue.run do
        queue.start { |unit| unit.name.should eq("example.o0") }
        jobs.send(object_unit)
      end
      queue.failed?.should be_false
    end

    context "at the boundary with a closed but healthy queue" do
      it "allows a buffered unit to finish" do
        jobs = Channel(ObjectUnit).new(1)
        completed = false
        ObjectQueue.new(jobs).run do |queue|
          jobs.send(object_unit)
          jobs.close
          queue.failed?.should be_false
          queue.start { completed = true }
        end
        completed.should be_true
      end
    end

    context "just past the boundary when no worker can accept the next unit" do
      it "wakes a full sender with the first error and leaves pending work unclaimed" do
        jobs = Channel(ObjectUnit).new(1)
        ready = Channel(Nil).new
        release = Channel(Nil).new(1)
        first = object_unit
        pending = object_unit
        error = Exception.new("first")
        timed_out = false
        expect_raises(Exception, "first") do
          ObjectQueue.new(jobs).run do |queue|
            queue.start do |unit|
              ready.send(nil)
              release.receive
              unit.should be(first)
              raise error
            end
            jobs.send(first)
            ready.receive
            jobs.send(pending)
            queue.failed?.should be_false
            release.send(nil)
            select
            when jobs.send(first)
              fail "producer sent a third unit"
            when timeout(5.seconds)
              timed_out = true
            end
          end
        end.should be(error)
        timed_out.should be_false
        jobs.closed?.should be_true
        jobs.receive?.should be(pending)
        jobs.receive?.should be_nil
      end
    end
  end
end
