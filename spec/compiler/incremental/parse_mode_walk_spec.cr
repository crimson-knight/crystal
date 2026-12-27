require "../../spec_helper"

private alias ParserPolicy = Crystal::ParseMode
private alias Lookup = Tuple(String, String?, Array(String))

# Builds solver terms from the truth table of the compiler's actual predicate.
# A weakened copy must admit the precise missing or false observation.
private def prove_parser_rules(rules : Hash(Symbol, String), io : IO, expected : Array(String)) : Nil
  names = rules.keys
  terms = [] of String
  io << "(push)\n"
  names.each { |key| io << "(declare-const f_#{key} Bool)\n" }
  (names.size + 1).times do |size|
    names.each_combination(size) do |subset|
      facts = rules.transform_values { false }
      subset.each { |key| facts[key] = true }
      accepted = ParserPolicy.accepts?(rules, facts)
      accepted.should eq(size == names.size)
      if accepted
        terms << "(and " + names.map { |key| facts[key]? ? "f_#{key}" : "(not f_#{key})" }.join(" ") + ")"
      end
    end
  end
  io << "(define-fun accepts () Bool (or #{terms.join(" ")}))\n"
  io << "(push) (assert accepts) (check-sat) (pop)\n"
  expected << "sat"
  rules.each do |key, sentence|
    facts = rules.transform_values { true }
    mutant = rules.dup
    mutant.delete(key)
    facts[key] = false
    ParserPolicy.accepts?(rules, facts).should be_false
    failure = expect_raises(Spec::AssertionFailed) do
      ParserPolicy.accepts?(mutant, facts).should be_false, sentence
    end
    failure.message.should eq(sentence)
    io << "; MUTANT FAILED #{key} - #{failure.message}\n"
    facts.delete(key)
    ParserPolicy.accepts?(rules, facts).should be_false
    ParserPolicy.accepts?(mutant, facts).should be_true
    io << "; #{sentence}\n(push) (assert (not f_#{key}))\n"
    io << "(push) (assert accepts) (check-sat) (pop)\n"
    io << "(assert (and #{mutant.keys.map { |field| "f_#{field}" }.join(" ")})) (check-sat) (pop)\n"
    expected << "unsat" << "sat"
  end
  io << "(pop)\n"
end

private record Provider, id : String, path : String, origin : String, body : String

private def observations(items : Array(Provider)) : Array(Lookup)
  items.each_with_object([] of Lookup) { |item, list| list << {item.id, item.origin, [item.path]} }
end

# A fresh emitter uses the ordered declarations and their source locations.
private def emit_fresh(items : Array(Provider)) : String
  items.map { |item| "#{item.origin}/#{item.path}:#{item.id}=#{item.body}" }.join("\n")
end

private def verify_answer(before : Array(Provider), after : Array(Provider), mode : ParserPolicy) : Nil
  saved = emit_fresh(before)
  fresh = emit_fresh(after)
  list = observations(before)
  resolved = observations(after)
  stored = before.to_h { |entry| {entry.path, entry.body} }
  current = after.to_h { |entry| {entry.path, entry.body} }
  hit = ParserPolicy.reusable?(mode.identity, mode.identity, list, resolved, stored, current, true, true)
  hit.should eq(saved == fresh)
  (hit ? saved : fresh).should eq(fresh)
  other = mode.ordered? ? ParserPolicy::Eager : ParserPolicy::Ordered
  ParserPolicy.reusable?(other.identity, mode.identity, list, resolved, stored, current, true, true).should be_false
  ParserPolicy.reusable?(nil, mode.identity, list, resolved, stored, current, true, true).should be_false
  ParserPolicy.reusable?(mode.identity, mode.identity, list, resolved, stored, current, false, true).should be_false
  ParserPolicy.reusable?(mode.identity, mode.identity, list, resolved, stored, current, true, false).should be_false
end

private def each_edit(items : Array(Provider), universe : Array(Provider), & : Symbol -> Nil) : Nil
  Crystal::ParseRules::MOVES.each do |move|
    if move == :add
      universe.each do |entry|
        next if items.any? { |item| item.id == entry.id }
        (items.size + 1).times do |index|
          items.insert(index, entry)
          yield move
          items.delete_at(index).should eq(entry)
        end
      end
      next
    end
    items.each_with_index do |entry, index|
      case move
      when :remove
        items.delete_at(index)
        yield move
        items.insert(index, entry)
      when :reorder
        items.each_index do |other|
          next unless index < other
          items.swap(index, other)
          yield move
          items.swap(index, other)
        end
      else
        items[index] = case move
                       when :replace then entry.copy_with(body: entry.body == "X" ? "Y" : "X")
                       when :rename  then entry.copy_with(path: entry.path == entry.id ? "#{entry.id}.cr" : entry.id)
                       when :move    then entry.copy_with(origin: entry.origin == "src" ? "lib" : "src")
                       else               raise "unhandled parser edit #{move}"
                       end
        yield move
        items[index] = entry
      end
    end
  end
end

private record ParserBranch, roots : UInt8, pairs : UInt16, counts : Hash(Symbol, UInt16)

private def walk_parser_branch(mode : ParserPolicy, results : Channel(ParserBranch | Exception)) : Nil
  universe = %w(a b c d).map { |id| Provider.new(id, id, "src", "X") }
  counts = {} of Symbol => UInt16
  roots = 0_u8
  pairs = 0_u16
  5.times do |size|
    universe.each_permutation(size) do |items|
      roots += 1_u8
      before = items.dup
      verify_answer(before, items, mode)
      each_edit(items, universe) do |move|
        counts[move] = (counts[move]? || 0_u16) + 1_u16
        middle = items.dup
        verify_answer(before, middle, mode)
        each_edit(items, universe) do |_|
          pairs += 1_u16
          verify_answer(before, items, mode)
          verify_answer(middle, items, mode)
        end
        items.should eq(middle)
        verify_answer(middle, items, mode)
      end
      items.should eq(before)
      verify_answer(before, items, mode)
    end
  end
  roots.should eq(65)
  pairs.should eq(23_396)
  results.send(ParserBranch.new(roots, pairs, counts))
rescue failure
  results.send(failure)
end

describe "incremental parser proof" do
  it "requires each named premise and finds a counterexample for every dropped guard" do
    started = Time.instant
    expected = [] of String
    queries = String.build do |io|
      {Crystal::ParseRules::ROUTE, Crystal::ParseRules::REUSE, Crystal::ParseRules::PUBLISH, Crystal::ParseRules::CAPACITY, Crystal::ParseRules::TICKET}.each do |rules|
        prove_parser_rules(rules, io, expected)
      end
    end
    if solver = ENV["CRYSTAL_PARSE_PROOF_Z3"]?
      with_tempfile("parser.smt2") do |file|
        File.write(file, queries)
        result = Process.capture_result(solver, "-smt2", file)
        result.status.exit_code.should eq(0)
        result.error.should eq("")
        result.output.lines.should eq(expected)
        if report = ENV["CRYSTAL_PARSE_PROOF_REPORT"]?
          File.write("#{report}.smt2", queries)
          File.write("#{report}.answers", result.output)
          File.write("#{report}.solver", (Time.instant - started).total_seconds.to_s)
        end
      end
    end
  end

  it "agrees with fresh emission through every edit, second edit and undo" do
    started = Time.instant
    # Each parser branch owns its mutable tree. Finish both before raising
    # any worker failure so a failed example leaves no background work.
    results = Channel(ParserBranch | Exception).new(2)
    spawn walk_parser_branch(ParserPolicy::Ordered, results)
    spawn walk_parser_branch(ParserPolicy::Eager, results)
    counts = {} of Symbol => UInt16
    roots = 0_u8
    pairs = 0_u16
    failure = nil
    2.times do
      branch = results.receive
      if branch.is_a?(Exception)
        failure = branch
      else
        roots += branch.roots
        pairs += branch.pairs
        branch.counts.each { |move, count| counts[move] = (counts[move]? || 0_u16) + count }
      end
    end
    if error = failure
      raise error
    end
    roots.should eq(130)
    pairs.should eq(46_792)
    counts.should eq({:add => 392_u16, :remove => 392_u16, :replace => 392_u16, :reorder => 456_u16, :rename => 392_u16, :move => 392_u16})
    Crystal::ParseRules::MOVES.each { |move| counts.has_key?(move).should be_true }
    if report = ENV["CRYSTAL_PARSE_PROOF_REPORT"]?
      File.write("#{report}.walk", "roots=#{roots} single=#{counts} pairs=#{pairs} seconds=#{(Time.instant - started).total_seconds}\n")
    end
  end
end

describe ".accepts?" do
  context "at the boundary of a fully verified link" do
    it "admits success" do
      ParserPolicy.accepts?(Crystal::ParseRules::PUBLISH, {:finished => true, :current => true}).should be_true
    end
  end

  context "just past the boundary after supersession" do
    it "rejects stale success" do
      ParserPolicy.accepts?(Crystal::ParseRules::PUBLISH, {:finished => true, :current => false}).should be_false
    end
  end

  it "treats unknown as fresh even after a successful link" do
    ParserPolicy.accepts?(Crystal::ParseRules::PUBLISH, {:finished => true}).should be_false
  end
end

describe ".reusable?" do
  context "at the boundary of an exact match" do
    it "reuses identical inputs" do
      contents = {"a" => "x"}
      lookups = observations([Provider.new("a", "a", "src", "x")])
      ParserPolicy.reusable?("mode", "mode", lookups, lookups, contents, contents, true, true).should be_true
    end
  end

  context "just past the boundary with missing provenance" do
    it "forces fresh work" do
      contents = {"a" => "x"}
      lookups = observations([Provider.new("a", "a", "src", "x")])
      ParserPolicy.reusable?(nil, "mode", lookups, lookups, contents, contents, true, true).should be_false
    end
  end

  it "refuses the same provider when its macro origin moves" do
    before = [Provider.new("a", "a", "src", "X")]
    verify_answer(before, [before.first.copy_with(origin: "lib")], ParserPolicy::Ordered)
  end
end
