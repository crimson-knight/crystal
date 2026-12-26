require "../../spec_helper"

# Generate the compiler's raw input records. Each signature has at most
# one entry for a given argument. A match contributes no entry.
private module OverloadMismatchProof
  alias Entry = Crystal::Call::ArgumentTypeMismatch
  alias Candidate = Crystal::Call::ArgumentsTypeMismatch

  # Positional indexes and external names use the diagnostic record's type.
  def self.options(program : Crystal::Program, argument : Int32 | String) : Array(Array(Entry))
    [
      [] of Entry,
      [Entry.new(argument, program.char, program.int32, nil)],
      [Entry.new(argument, program.int32, program.union_of(program.int32, program.nil), [program.nil] of Crystal::Type)],
      [Entry.new(argument, program.float64, program.float32, [] of Crystal::Type)],
    ]
  end

  # Count outright rejections in the raw input independently of the
  # compiler's search. A covered argument never receives a unanimous vote.
  def self.check(candidates : Array(Candidate)) : Nil
    entries = candidates.flat_map(&.errors)
    votes = entries.select(&.extra_types.nil?).map(&.index_or_name)
    unanimous = votes.find { |key| votes.count(key) == candidates.size }
    selected = Candidate.first_reportable(candidates)

    if unanimous
      selected.should eq(entries.find { |entry| entry.index_or_name == unanimous }),
        "Report the first argument rejected outright by every overload"
    elsif partial = entries.find(&.extra_types)
      selected.should eq(partial),
        "With no common rejection report the first partial match, even when its extra type list is empty"
    else
      selected.should be_nil,
        "Leave the diagnostic to general overload lookup when there is neither a common rejection nor a partial match"
    end
  end

  # Append every possible signature, then undo it before the next sibling.
  def self.walk(choices : Array(Candidate), candidates : Array(Candidate), remaining : UInt8) : UInt32
    check(candidates)
    visited = 1_u32
    if remaining > 0_u8
      choices.each do |choice|
        candidates << choice
        visited += walk(choices, candidates, remaining - 1_u8)
        candidates.pop
      end
    end
    visited
  end
end

describe Crystal::Call::ArgumentsTypeMismatch do
  describe ".first_reportable" do
    context "at the boundary" do
      it "checks every match combination for up to four signatures in each argument order" do
        program = Crystal::Program.new
        { {0, 1}, {"x", "y"}, {"y", "x"}, {0, "y"} }.each do |first, second|
          choices = [] of Crystal::Call::ArgumentsTypeMismatch
          left = OverloadMismatchProof.options(program, first)
          right = OverloadMismatchProof.options(program, second)
          left.each do |one|
            right.each do |two|
              choices << Crystal::Call::ArgumentsTypeMismatch.new(one + two)
            end
          end
          choices.size.should eq(16)
          active = [] of Crystal::Call::ArgumentsTypeMismatch
          OverloadMismatchProof.walk(choices, active, 4_u8).should eq(69_905)
          active.should be_empty
        end
      end
    end

    context "just past the boundary" do
      it "leaves an absent or fully matched argument list to the general diagnostic" do
        empty = [] of Crystal::Call::ArgumentsTypeMismatch
        Crystal::Call::ArgumentsTypeMismatch.first_reportable(empty).should be_nil
        empty << Crystal::Call::ArgumentsTypeMismatch.new([] of Crystal::Call::ArgumentTypeMismatch)
        Crystal::Call::ArgumentsTypeMismatch.first_reportable(empty).should be_nil
      end
    end
  end
end
