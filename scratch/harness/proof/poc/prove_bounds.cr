# Proves the @[Bounds] contract of pure integer methods for every input.
#
# Usage: prove_bounds Z3_PATH FILE [--smt DIRECTORY]
#
# A proof of concept. It reads the method through Crystal's own parser, walks
# each path through the body, and asks Z3 for an input that breaks the
# contract. Anything outside the small supported subset is refused by name.
require "compiler/crystal/syntax"

module BoundsProof
  class Error < Exception
  end

  # The method uses Crystal this translator does not model.
  class UnsupportedError < Error
  end

  TIMEOUT_MILLISECONDS = 10_000_u16

  # The inclusive range of each integer type the translator models.
  RANGE_BY_INTEGER_TYPE = {
    "Int8"   => {Int8::MIN.to_i128, Int8::MAX.to_i128},
    "Int16"  => {Int16::MIN.to_i128, Int16::MAX.to_i128},
    "Int32"  => {Int32::MIN.to_i128, Int32::MAX.to_i128},
    "Int64"  => {Int64::MIN.to_i128, Int64::MAX.to_i128},
    "UInt8"  => {UInt8::MIN.to_i128, UInt8::MAX.to_i128},
    "UInt16" => {UInt16::MIN.to_i128, UInt16::MAX.to_i128},
    "UInt32" => {UInt32::MIN.to_i128, UInt32::MAX.to_i128},
    "UInt64" => {UInt64::MIN.to_i128, UInt64::MAX.to_i128},
  }

  TYPE_BY_CONVERSION = {
    "to_i8" => "Int8", "to_i16" => "Int16", "to_i32" => "Int32", "to_i64" => "Int64",
    "to_u8" => "UInt8", "to_u16" => "UInt16", "to_u32" => "UInt32", "to_u64" => "UInt64",
  }

  # An SMT expression and the Crystal type it has.
  record Term, smt : String, type_name : String

  # One way through the method: the inputs that take it, and how it ends.
  record Ending, condition : String, result : Term?, error_name : String?

  record Verdict, question : String, status : String, example : String

  # A method with its contract, ready to prove.
  record Contract,
    method : Crystal::Def,
    bounds : Hash(String, Crystal::RangeLiteral),
    constants : Hash(String, Crystal::ASTNode)

  # Finds every method that carries @[Bounds], and the constants in the file.
  class ContractReader < Crystal::Visitor
    getter list_of_contracts = [] of Contract
    @constants = {} of String => Crystal::ASTNode
    @bounds : Hash(String, Crystal::RangeLiteral)?

    def visit(node : Crystal::Assign) : Bool
      target = node.target
      @constants[target.names.last] = node.value if target.is_a?(Crystal::Path)
      false
    end

    def visit(node : Crystal::Annotation) : Bool
      return false unless node.path.names.last == "Bounds"
      bounds = {} of String => Crystal::RangeLiteral
      node.named_args.try &.each do |pair|
        range = pair.value
        raise UnsupportedError.new("#{pair.name}: the proof of concept reads ranges only") unless range.is_a?(Crystal::RangeLiteral)
        bounds[pair.name] = range
      end
      @bounds = bounds
      false
    end

    def visit(node : Crystal::Def) : Bool
      if bounds = @bounds
        @list_of_contracts << Contract.new(node, bounds, @constants)
        @bounds = nil
      end
      false
    end

    def visit(node : Crystal::ASTNode) : Bool
      true
    end
  end

  # Walks a method body and records how every path through it ends.
  class MethodTranslator
    getter list_of_endings = [] of Ending
    @variables = {} of String => Term

    def initialize(@constants : Hash(String, Crystal::ASTNode))
    end

    def declare(name : String, type_name : String) : Nil
      @variables[name] = Term.new(name, type_name)
    end

    # Runs *node* for inputs meeting *path*. Returns the value it leaves and
    # the inputs that reach the next statement, or nil when none do.
    def run(node : Crystal::ASTNode, path : String) : {Term?, String}?
      case node
      when Crystal::Nop
        {nil, path}
      when Crystal::Expressions
        value = nil
        node.expressions.each do |expression|
          step = run(expression, path)
          return unless step
          value, path = step
        end
        {value, path}
      when Crystal::Return
        expression = node.exp || raise UnsupportedError.new("return without a value")
        value, path = evaluate(expression, path)
        @list_of_endings << Ending.new(path, value, nil)
        nil
      when Crystal::If     then branch(node.cond, node.then, node.else, path)
      when Crystal::Unless then branch(node.cond, node.else, node.then, path)
      when Crystal::Call
        return evaluate(node, path) unless node.name == "raise" && node.obj.nil?
        error = node.args.first?
        error_type = error.is_a?(Crystal::Call) ? error.obj : nil
        raise UnsupportedError.new("raise without a named error") unless error_type.is_a?(Crystal::Path)
        @list_of_endings << Ending.new(path, nil, error_type.names.last)
        nil
      else
        evaluate(node, path)
      end
    end

    # Only one side may fall through, so no two values ever need merging.
    private def branch(condition : Crystal::ASTNode, met : Crystal::ASTNode, unmet : Crystal::ASTNode, path : String) : {Term?, String}?
      test = comparison(condition)
      met_step = run(met, "(and #{path} #{test})")
      unmet_step = run(unmet, "(and #{path} (not #{test}))")
      raise UnsupportedError.new("both branches of an if continue") if met_step && unmet_step
      met_step || unmet_step
    end

    private def comparison(node : Crystal::ASTNode) : String
      raise UnsupportedError.new("condition #{node}") unless node.is_a?(Crystal::Call) && (receiver = node.obj)
      raise UnsupportedError.new("condition #{node}") unless node.args.size == 1
      left = simple(receiver)
      right = node.args.first
      if node.name == "in?" && right.is_a?(Crystal::RangeLiteral)
        return within(left.smt, right)
      end
      case node.name
      when "=="                 then "(= #{left.smt} #{simple(right).smt})"
      when "<", "<=", ">", ">=" then "(#{node.name} #{left.smt} #{simple(right).smt})"
      else                           raise UnsupportedError.new("comparison #{node.name}")
      end
    end

    # The SMT test that *value* lies in *range*.
    def within(value : String, range : Crystal::RangeLiteral) : String
      upper = range.exclusive? ? "<" : "<="
      "(and (<= #{simple(range.from).smt} #{value}) (#{upper} #{value} #{simple(range.to).smt}))"
    end

    # A value that cannot raise: a literal, a variable or a constant.
    private def simple(node : Crystal::ASTNode) : Term
      case node
      when Crystal::NumberLiteral
        type_name = "#{node.kind.unsigned_int? ? "UInt" : "Int"}#{node.kind.bytesize}"
        raise UnsupportedError.new("number #{node}") unless RANGE_BY_INTEGER_TYPE.has_key?(type_name)
        number = node.value.to_i128
        Term.new(number < 0 ? "(- #{number.to_s.lstrip('-')})" : number.to_s, type_name)
      when Crystal::Var
        @variables[node.name]? || raise UnsupportedError.new("variable #{node.name}")
      when Crystal::Path
        value = @constants[node.names.last]? || raise UnsupportedError.new("constant #{node}")
        simple(value)
      else
        raise UnsupportedError.new("expression #{node}")
      end
    end

    # Returns the value of *node* and the inputs that got it without raising.
    private def evaluate(node : Crystal::ASTNode, path : String) : {Term, String}
      if node.is_a?(Crystal::Expressions) && node.expressions.size == 1
        return evaluate(node.expressions.first, path)
      end
      return {simple(node), path} unless node.is_a?(Crystal::Call)
      receiver = node.obj || raise UnsupportedError.new("call to #{node.name}")

      if type_name = TYPE_BY_CONVERSION[node.name]?
        value, path = evaluate(receiver, path)
        return checked(value.smt, type_name, path)
      end

      if node.name.in?("min", "max") && receiver.is_a?(Crystal::TupleLiteral) && receiver.elements.size == 2
        first, path = evaluate(receiver.elements[0], path)
        second, path = evaluate(receiver.elements[1], path)
        raise UnsupportedError.new("#{node.name} of two types") unless first.type_name == second.type_name
        test = node.name == "min" ? "<=" : ">="
        return {Term.new("(ite (#{test} #{first.smt} #{second.smt}) #{first.smt} #{second.smt})", first.type_name), path}
      end

      raise UnsupportedError.new("call to #{node.name}") unless node.name.in?("+", "-", "*", "//") && node.args.size == 1
      left, path = evaluate(receiver, path)
      right, path = evaluate(node.args.first, path)
      if node.name == "//"
        # SMT's div and Crystal's floor division agree for a positive divisor.
        divisor = right.smt.to_i128?
        raise UnsupportedError.new("division by #{right.smt}") unless divisor && divisor > 0
        return checked("(div #{left.smt} #{right.smt})", left.type_name, path)
      end
      checked("(#{node.name} #{left.smt} #{right.smt})", left.type_name, path)
    end

    # Crystal raises OverflowError when a result leaves its type.
    private def checked(smt : String, type_name : String, path : String) : {Term, String}
      low, high = RANGE_BY_INTEGER_TYPE[type_name]
      fits = "(and (<= #{BoundsProof.integer(low)} #{smt}) (<= #{smt} #{BoundsProof.integer(high)}))"
      @list_of_endings << Ending.new("(and #{path} (not #{fits}))", nil, "OverflowError")
      {Term.new(smt, type_name), "(and #{path} #{fits})"}
    end
  end

  # Asks Z3 each question a contract raises.
  class ProveContract
    def initialize(@contract : Contract, @solver_path : String, @smt_directory : String?)
    end

    def perform : Array(Verdict)
      method = @contract.method
      translator = MethodTranslator.new(@contract.constants)
      list_of_declarations = [] of String
      list_of_type_limits = [] of String
      list_of_accepted = [] of String

      method.args.each do |argument|
        type_name = argument.restriction.to_s
        low, high = RANGE_BY_INTEGER_TYPE[type_name]? || raise UnsupportedError.new("parameter type #{type_name}")
        translator.declare(argument.name, type_name)
        list_of_declarations << "(declare-const #{argument.name} Int)"
        list_of_type_limits << "(<= #{BoundsProof.integer(low)} #{argument.name} #{BoundsProof.integer(high)})"
        if range = @contract.bounds[argument.name]?
          list_of_accepted << translator.within(argument.name, range)
        end
      end
      final = translator.run(method.body, "true")
      if final
        value, path = final
        translator.list_of_endings << Ending.new(path, value || raise(UnsupportedError.new("no result")), nil)
      end

      @setup = (list_of_declarations + list_of_type_limits.map { |limit| "(assert #{limit})" }).join('\n')
      @list_of_names = method.args.map(&.name)
      accepted = "(and true #{list_of_accepted.join(' ')})"
      endings = translator.list_of_endings
      raised = any(endings.select(&.error_name).map(&.condition))
      wrong_error = any(endings.select { |ending| ending.error_name != "ArgumentError" }.map(&.condition))

      list_of_verdicts = [
        ask("every input takes a modeled path", "(not #{any(endings.map(&.condition))})"),
        ask("accepts every input inside the bounds", "(and #{accepted} #{raised})"),
        ask("refuses every input outside with ArgumentError", "(and (not #{accepted}) #{wrong_error})"),
      ]
      if range = @contract.bounds["returns"]?
        out_of_range = endings.compact_map do |ending|
          ending.result.try { |result| "(and #{ending.condition} (not #{translator.within(result.smt, range)}))" }
        end
        list_of_verdicts << ask("keeps the result inside its bounds", "(and #{accepted} #{any(out_of_range)})")
      end
      list_of_verdicts
    end

    @setup = ""
    @list_of_names = [] of String

    private def any(list_of_conditions : Array(String)) : String
      "(or false #{list_of_conditions.join(' ')})"
    end

    # Z3 hunts for an input that breaks the claim. None existing is the proof.
    private def ask(question : String, violation : String) : Verdict
      script = "#{@setup}\n(assert #{violation})\n(check-sat)\n"
      answer = solve(script)
      if directory = @smt_directory
        File.write(File.join(directory, "#{@contract.method.name}-#{question.gsub(' ', '-')}.smt2"), script)
      end
      case answer.strip
      when "unsat" then Verdict.new(question, "PROVED", "")
      when "sat"
        values = solve("#{script}(get-value (#{@list_of_names.join(' ')}))\n").lines.skip(1).join(' ')
        Verdict.new(question, "BROKEN", values)
      else Verdict.new(question, "UNKNOWN", answer.strip)
      end
    end

    private def solve(script : String) : String
      output = IO::Memory.new
      Process.run(@solver_path, ["-in", "-t:#{TIMEOUT_MILLISECONDS}"], input: IO::Memory.new(script), output: output, error: output)
      output.to_s
    end
  end

  def self.integer(value : Int128) : String
    value < 0 ? "(- #{value.to_s.lstrip('-')})" : value.to_s
  end

  # Prints every verdict and returns whether all contracts were proved.
  def self.run(solver_path : String, source_path : String, smt_directory : String?, output : IO) : Bool
    reader = ContractReader.new
    Crystal::Parser.parse(File.read(source_path)).accept(reader)
    raise Error.new("no @[Bounds] method in #{source_path}") if reader.list_of_contracts.empty?
    is_proved = true
    reader.list_of_contracts.each do |contract|
      output.puts contract.method.name
      started_at = Time.instant
      begin
        ProveContract.new(contract, solver_path, smt_directory).perform.each do |verdict|
          is_proved = false unless verdict.status == "PROVED"
          output.puts "  #{verdict.status.ljust(8)} #{verdict.question} #{verdict.example}".rstrip
        end
      rescue error : UnsupportedError
        is_proved = false
        output.puts "  UNSUPPORTED #{error.message}"
      end
      output.puts "  #{(Time.instant - started_at).total_milliseconds.round(1)} ms"
    end
    is_proved
  end
end

solver_path = ARGV[0]? || abort("usage: prove_bounds Z3_PATH FILE [--smt DIRECTORY]")
source_path = ARGV[1]? || abort("usage: prove_bounds Z3_PATH FILE [--smt DIRECTORY]")
smt_directory = ARGV[2]? == "--smt" ? ARGV[3]? : nil
exit BoundsProof.run(solver_path, source_path, smt_directory, STDOUT) ? 0 : 1
