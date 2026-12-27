# crystal: strict
require "../../spec_helper"
require "../../../src/compiler/crystal/codegen/object_queue"

private alias ObjectQueue = Crystal::Compiler::ObjectQueue
private alias ObjectUnit = Crystal::Compiler::CompilationUnit

# The workers need only the identity of a unit. A unit can have no resident
# module when its bitcode lives on disk. The CLI spec exercises LLVM itself.
private def object_unit : ObjectUnit
  ObjectUnit.new(Crystal::Compiler.new, "example", nil, ".", false)
end

private class ObjectWorkerHistory
  record Trial, outcomes : Array(UInt8), reported : UInt8

  SUCCESS = "Successful workers return normally"
  FAILURE = "A failed worker reaches the caller"
  FIRST   = "The first reported error wins"

  @units = Array(ObjectUnit).new(4) { object_unit }
  @trials = [] of Trial

  # Give each worker a unit before releasing any of them. The first failure
  # closes input. Observing that close orders it before the next failure.
  private def run(order : Array(UInt8), failures : UInt8) : Trial
    jobs = Channel(ObjectUnit).new
    started = Channel(ObjectUnit).new
    finished = Channel(UInt8).new
    gates = order.map { Channel(Nil).new }
    errors = order.map { |slot| Exception.new("object #{slot}") }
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
    if path = ENV["CRYSTAL_OBJECT_QUEUE_PROOF"]?
      File.write(path, questions)
    end
    @trials.each do |trial|
      first = trial.outcomes.find { |outcome| outcome != 0 } || 0_u8
      if first.zero?
        trial.reported.should eq(0_u8), SUCCESS
      else
        trial.reported.should_not eq(0_u8), FAILURE
        trial.reported.should eq(first), FIRST
      end
    end
    @trials.size.to_u16
  end

  # A zero denotes success, otherwise the number identifies the exception.
  # Derive the expected error from the raw completion sequence.
  private def questions : String
    String.build do |io|
      io << "(set-logic QF_BV)\n"
      %w[a b c d result].each { |name| io << "(declare-const #{name} (_ BitVec 3))\n" }
      io << "(assert (or false"
      @trials.each do |trial|
        io << "\n(and (= result (_ bv#{trial.reported} 3))"
        %w[a b c d].each_with_index do |name, index|
          io << " (= #{name} (_ bv#{trial.outcomes[index]? || 0_u8} 3))"
        end
        io << ")"
      end
      io << "))\n"
      io << "(define-fun first () (_ BitVec 3) (ite (= a #b000) (ite (= b #b000) (ite (= c #b000) d c) b) a))\n"
      {SUCCESS => "(and (= first #b000) (distinct result #b000))",
       FAILURE => "(and (distinct first #b000) (= result #b000))",
       FIRST   => "(and (distinct first #b000) (distinct result #b000) (distinct first result))"}.each do |rule, violation|
        io << "(echo \"#{rule}\")\n(push)\n(assert #{violation})\n(check-sat)\n(pop)\n"
      end
      io << "(exit)\n"
    end
  end
end

describe Crystal::Compiler::ObjectQueue do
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
