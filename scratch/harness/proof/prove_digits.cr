# Asks Z3 whether any integer operation in `FloatLimit::Digits` can leave its
# type for an input the compiler can hand it.
#
# Usage: prove_digits Z3_PATH FLOAT_LIMIT_SOURCE OUTPUT_DIRECTORY [COMPILER]
#
# With COMPILER, each counterexample for a literal is rebuilt as a real
# float literal and compiled as a Bounds limit, to confirm the crash.
#
# It reads float_limit.cr through Crystal's own parser and walks `parse`,
# `at_least_one?` and `to_literal` the way the proof of concept
# (prove_bounds.cr) walks a bounded method: every `+`, `-`, unary `-`, `*`,
# `//`, `clamp` and narrowing conversion becomes a question "is there an
# input that makes this result leave its type?", and Crystal's rule that a
# mixed operation takes the type of its left operand (`Int32 + Int64` is an
# Int32) is applied as the compiler applies it. String methods are modeled
# by the sizes they produce; that model, and which inputs reach each
# method, are written by hand below (search for HAND).
#
# Prints one line per question and ends with "RESULT questions=N
# proved=P broken=B unknown=U unsupported=X". Writes every SMT script and
# every counterexample into OUTPUT_DIRECTORY.
require "compiler/crystal/syntax"
require "json"

module DigitsProof
  class UnsupportedError < Exception
  end

  TIMEOUT_MILLISECONDS = 20_000_u32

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
    "to_i" => "Int32",
  }

  # HAND: String methods that return a string no longer than the receiver.
  SHRINKING_STRING_METHODS = %w(lchop rchop delete downcase upcase lstrip rstrip strip chomp)

  # Symbolic values. Integers carry their Crystal type; strings carry only
  # their size, as an SMT term.
  record IntTerm, smt : String, type_name : String
  record BoolTerm, smt : String
  record StringTerm, size : String
  record PartsTerm, list_of_parts : Array(StringTerm)
  record MaybeInt, nil_smt : String, value : IntTerm
  record DigitsTerm, size : String, exponent : IntTerm
  record IoTerm
  record CharTerm
  alias Value = IntTerm | BoolTerm | StringTerm | PartsTerm | MaybeInt | DigitsTerm | IoTerm | CharTerm

  # One question: inputs on *path* for which *failure* holds break the
  # operation written at *line*.
  record Question, method_name : String, line : Int32, source : String, kind : String, failure : String

  def self.integer(value : Int128) : String
    value < 0 ? "(- #{value.to_s.lchop('-')})" : value.to_s
  end

  def self.fits(smt : String, type_name : String) : String
    low, high = RANGE_BY_INTEGER_TYPE[type_name]
    "(and (<= #{integer(low)} #{smt}) (<= #{smt} #{integer(high)}))"
  end

  # Which inputs reach a method. HAND: read from the call sites in
  # float_limit.cr (`read` calls `Digits.parse(text)` then
  # `at_least_one?` on it; `explanation` calls `Digits.of(value).to_literal`).
  enum Domain
    # `parse` on any literal text the lexer keeps (any length up to
    # Int32::MAX bytes).
    ParsedLiteral
    # `parse` on the text `"%.1074f" % float` or `"%.52f" % float` writes
    # for a finite Float64 (`Digits.of`): no exponent part, a fraction of 52
    # or 1074 digits, at most 309 digits before the point.
    FormattedFloat
    # Any Digits the public constructor can build: any size, any Int64
    # exponent, passed through the constructor's own statements. No code in
    # the compiler builds one directly; the struct's contract is asked too.
    AnyDigits
  end

  # Walks one method body and records a question for every operation that
  # can fail.
  class Translator
    getter list_of_declarations = [] of String
    getter list_of_facts = [] of String
    getter list_of_questions = [] of Question
    getter list_of_size_symbols = [] of String
    getter symbol_by_hint = {} of String => String
    @variables = {} of String => Value
    @counter = 0_u32
    @method_name = ""
    @instance : DigitsTerm? = nil
    @negative_symbol = "false"
    # The fields the constructor being run has assigned so far.
    @fields : Hash(String, Value)? = nil

    # *constructor* is the `initialize` of Digits as the source writes it,
    # or nil for a source without one.
    def initialize(@domain : Domain, @constructor : Crystal::Def? = nil)
    end

    def fresh(hint : String) : String
      @counter += 1
      name = "#{hint}_#{@counter}"
      @list_of_declarations << "(declare-const #{name} Int)"
      @symbol_by_hint[hint] = name
      name
    end

    def fresh_bool(hint : String) : String
      @counter += 1
      name = "#{hint}_#{@counter}"
      @list_of_declarations << "(declare-const #{name} Bool)"
      @symbol_by_hint[hint] = name
      name
    end

    def fresh_size(hint : String, at_most : String) : String
      name = fresh(hint)
      @list_of_size_symbols << name
      @list_of_facts << "(<= 0 #{name})" << "(<= #{name} #{at_most})"
      name
    end

    # Translates `parse(text)` and returns the Digits it produces with the
    # inputs that reach its end.
    def translate_parse(method : Crystal::Def) : {DigitsTerm, String}
      @method_name = "parse"
      text_size = fresh_size("text_size", DigitsProof.integer(Int32::MAX.to_i128))
      argument = method.args.first? || raise UnsupportedError.new("parse without a parameter")
      @variables[argument.name] = StringTerm.new(text_size)
      value, path = evaluate_body(method.body, "true")
      raise UnsupportedError.new("parse does not end in a Digits") unless value.is_a?(DigitsTerm)
      {value, path}
    end

    # Translates an instance method of Digits for the instance *instance*,
    # which the inputs on *path* produce.
    def translate_instance(method : Crystal::Def, instance : DigitsTerm, path : String) : Nil
      @method_name = method.name
      @instance = instance
      @variables.clear
      evaluate_body(method.body, path)
    end

    # A Digits built directly: any size and any exponent given to the
    # constructor, with the inputs that reach its end.
    def any_digits : {DigitsTerm, String}
      size = fresh_size("digits_size", DigitsProof.integer(Int32::MAX.to_i128))
      exponent = fresh("exponent")
      @list_of_facts << DigitsProof.fits(exponent, "Int64")
      @list_of_facts << "(or (> #{size} 0) (= #{exponent} 0))"
      construct_from(StringTerm.new(size), IntTerm.new(exponent, "Int64"), "true")
    end

    # The Digits `new(negative, digits, exponent)` makes, found by running
    # the constructor's own statements: a limit it puts on a field is then
    # part of every instance, and its arithmetic is asked about like any
    # other. A parameter written `@name` is an assignment in the body, as
    # the parser reads it.
    private def construct_from(digits : StringTerm, exponent : IntTerm, path : String) : {DigitsTerm, String}
      method = @constructor
      return {DigitsTerm.new(digits.size, exponent), path} unless method
      raise UnsupportedError.new("initialize with #{method.args.size} parameters") unless method.args.size == 3
      outer_variables = @variables
      outer_method_name = @method_name
      @variables = {} of String => Value
      @variables[method.args[0].name] = BoolTerm.new(fresh_bool("negative"))
      @variables[method.args[1].name] = digits
      @variables[method.args[2].name] = exponent
      fields = {} of String => Value
      @fields = fields
      @method_name = "initialize"
      step = run(method.body, path)
      @fields = nil
      @variables = outer_variables
      @method_name = outer_method_name
      built_digits = fields["@digits"]?
      built_exponent = fields["@exponent"]?
      raise UnsupportedError.new("initialize does not assign @digits a string") unless built_digits.is_a?(StringTerm)
      raise UnsupportedError.new("initialize does not assign @exponent an integer") unless built_exponent.is_a?(IntTerm)
      {DigitsTerm.new(built_digits.size, built_exponent), step ? step[1] : "false"}
    end

    private def evaluate_body(body : Crystal::ASTNode, path : String) : {Value?, String}
      step = run(body, path)
      return {nil, "false"} unless step
      step
    end

    # Runs a statement. Returns the value it leaves and the inputs that
    # reach the next statement, or nil when every path returned.
    def run(node : Crystal::ASTNode, path : String) : {Value?, String}?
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
        if expression = node.exp
          evaluate(expression, path)
        end
        nil
      when Crystal::If
        if node.ternary?
          value, path = ternary(node, path)
          {value, path}
        else
          statement_if(node, path)
        end
      when Crystal::Assign
        target = node.target
        fields = @fields
        if target.is_a?(Crystal::InstanceVar) && fields
          value, path = evaluate(node.value, path)
          fields[target.name] = value
          return {value, path}
        end
        raise UnsupportedError.new("assignment to #{target}") unless target.is_a?(Crystal::Var)
        value, path = evaluate(node.value, path)
        @variables[target.name] = value
        {value, path}
      when Crystal::OpAssign
        target = node.target
        raise UnsupportedError.new("op-assignment to #{target}") unless target.is_a?(Crystal::Var)
        left = @variables[target.name]? || raise UnsupportedError.new("variable #{target.name}")
        right, path = evaluate(node.value, path)
        value, path = arithmetic(node.op, left, right, path, node)
        @variables[target.name] = value
        {value, path}
      when Crystal::MultiAssign
        multi_assign(node, path)
      else
        value, path = evaluate(node, path)
        {value, path}
      end
    end

    private def statement_if(node : Crystal::If, path : String) : {Value?, String}?
      condition, path = evaluate(node.cond, path)
      test = truth(condition)
      before = @variables.dup
      met = run(node.then, "(and #{path} #{test})")
      after_met = @variables
      @variables = before.dup
      unmet = run(node.else, "(and #{path} (not #{test}))")
      after_unmet = @variables
      @variables = before
      # A variable assigned on one side only is unknown afterward.
      (after_met.keys + after_unmet.keys).uniq.each do |name|
        next if before.has_key?(name) && after_met[name]? == before[name] && after_unmet[name]? == before[name]
        @variables.delete(name)
      end
      if met && unmet
        {nil, "(or #{met[1]} #{unmet[1]})"}
      else
        met || unmet
      end
    end

    private def multi_assign(node : Crystal::MultiAssign, path : String) : {Value?, String}
      raise UnsupportedError.new("multiple values in #{node}") unless node.values.size == 1
      value, path = evaluate(node.values.first, path)
      raise UnsupportedError.new("multiple assignment from #{value}") unless value.is_a?(PartsTerm)
      node.targets.each_with_index do |target, index|
        next if target.is_a?(Crystal::Underscore)
        raise UnsupportedError.new("multiple assignment to #{target}") unless target.is_a?(Crystal::Var)
        part = value.list_of_parts[index]
        @variables[target.name] = part
        assume_formatted_float(target.name, part)
      end
      {value, path}
    end

    # HAND: what `"%.1074f" % float` and `"%.52f" % float` write for a
    # finite Float64: no `e`, a point, then 52 or 1074 digits; at most 309
    # digits before the point (Float64::MAX has 309).
    private def assume_formatted_float(name : String, part : StringTerm) : Nil
      return unless @domain.formatted_float? && @method_name == "parse"
      case name
      when "power"    then @list_of_facts << "(= #{part.size} 0)"
      when "fraction" then @list_of_facts << "(or (= #{part.size} 52) (= #{part.size} 1074))"
      when "whole"    then @list_of_facts << "(<= 1 #{part.size} 309)"
      end
    end

    private def truth(value : Value) : String
      raise UnsupportedError.new("condition of #{value}") unless value.is_a?(BoolTerm)
      value.smt
    end

    def question(node : Crystal::ASTNode, kind : String, failure : String) : Nil
      line = node.location.try(&.line_number) || 0
      @list_of_questions << Question.new(@method_name, line, node.to_s, kind, failure)
    end

    # Evaluates an expression. Returns its value and the inputs that got it
    # without raising.
    def evaluate(node : Crystal::ASTNode, path : String) : {Value, String}
      case node
      when Crystal::Expressions
        raise UnsupportedError.new("expressions #{node}") unless node.expressions.size == 1
        evaluate(node.expressions.first, path)
      when Crystal::NumberLiteral
        type_name = "#{node.kind.unsigned_int? ? "UInt" : "Int"}#{node.kind.bytesize}"
        raise UnsupportedError.new("number #{node}") unless RANGE_BY_INTEGER_TYPE.has_key?(type_name)
        {IntTerm.new(DigitsProof.integer(node.value.to_i128), type_name), path}
      when Crystal::StringLiteral
        {StringTerm.new(node.value.bytesize.to_s), path}
      when Crystal::CharLiteral
        {CharTerm.new, path}
      when Crystal::BoolLiteral
        {BoolTerm.new(node.value.to_s), path}
      when Crystal::Var
        {@variables[node.name]? || raise(UnsupportedError.new("variable #{node.name}")), path}
      when Crystal::InstanceVar
        {instance_variable(node.name), path}
      when Crystal::Path
        {constant(node), path}
      when Crystal::Not
        value, path = evaluate(node.exp, path)
        {BoolTerm.new("(not #{truth(value)})"), path}
      when Crystal::And
        left, path = evaluate(node.left, path)
        left_test = truth(left)
        right, right_path = evaluate(node.right, "(and #{path} #{left_test})")
        joined = "(or (and #{path} (not #{left_test})) #{right_path})"
        {BoolTerm.new("(and #{left_test} #{truth(right)})"), joined}
      when Crystal::Or
        or_value(node, path)
      when Crystal::If
        ternary(node, path)
      when Crystal::Call
        call(node, path)
      else
        raise UnsupportedError.new("#{node.class.name.split("::").last} #{node}")
      end
    end

    private def instance_variable(name : String) : Value
      instance = @instance || raise UnsupportedError.new("instance variable outside an instance")
      case name
      when "@digits"   then StringTerm.new(instance.size)
      when "@exponent" then instance.exponent
      when "@negative" then BoolTerm.new(fresh_bool("negative"))
      else                  raise UnsupportedError.new("instance variable #{name}")
      end
    end

    private def constant(node : Crystal::Path) : Value
      names = node.names
      if names.size == 2 && RANGE_BY_INTEGER_TYPE.has_key?(names[0]) && names[1].in?("MIN", "MAX")
        low, high = RANGE_BY_INTEGER_TYPE[names[0]]
        return IntTerm.new(DigitsProof.integer(names[1] == "MIN" ? low : high), names[0])
      end
      raise UnsupportedError.new("constant #{node}")
    end

    # `nilable || fallback`: the fallback runs only when the left is nil.
    private def or_value(node : Crystal::Or, path : String) : {Value, String}
      left, path = evaluate(node.left, path)
      raise UnsupportedError.new("|| on #{left}") unless left.is_a?(MaybeInt)
      right, right_path = evaluate(node.right, "(and #{path} #{left.nil_smt})")
      raise UnsupportedError.new("|| fallback #{right}") unless right.is_a?(IntTerm)
      value = IntTerm.new("(ite #{left.nil_smt} #{right.smt} #{left.value.smt})", left.value.type_name)
      raise UnsupportedError.new("|| of two integer types") unless right.type_name == left.value.type_name
      {value, "(or (and #{path} (not #{left.nil_smt})) #{right_path})"}
    end

    private def ternary(node : Crystal::If, path : String) : {Value, String}
      condition, path = evaluate(node.cond, path)
      test = truth(condition)
      met, met_path = evaluate(node.then, "(and #{path} #{test})")
      unmet, unmet_path = evaluate(node.else, "(and #{path} (not #{test}))")
      joined = "(or #{met_path} #{unmet_path})"
      value = if met.is_a?(IntTerm) && unmet.is_a?(IntTerm)
                raise UnsupportedError.new("ternary of two integer types") unless met.type_name == unmet.type_name
                IntTerm.new("(ite #{test} #{met.smt} #{unmet.smt})", met.type_name)
              elsif met.is_a?(StringTerm) && unmet.is_a?(StringTerm)
                StringTerm.new("(ite #{test} #{met.size} #{unmet.size})")
              elsif met.is_a?(DigitsTerm) && unmet.is_a?(DigitsTerm)
                DigitsTerm.new("(ite #{test} #{met.size} #{unmet.size})",
                  IntTerm.new("(ite #{test} #{met.exponent.smt} #{unmet.exponent.smt})", met.exponent.type_name))
              elsif met.is_a?(BoolTerm) && unmet.is_a?(BoolTerm)
                BoolTerm.new("(ite #{test} #{met.smt} #{unmet.smt})")
              else
                raise UnsupportedError.new("ternary of #{met.class} and #{unmet.class}")
              end
      {value, joined}
    end

    private def call(node : Crystal::Call, path : String) : {Value, String}
      receiver_node = node.obj
      if receiver_node.nil?
        return construct(node, path) if node.name == "new"
        raise UnsupportedError.new("call to #{node.name}")
      end
      if receiver_node.is_a?(Crystal::Path) && receiver_node.names == ["String"] && node.name == "build"
        block = node.block || raise UnsupportedError.new("String.build without a block")
        block.args.each { |arg| @variables[arg.name] = IoTerm.new }
        step = run(block.body, path)
        size = fresh_size("built_size", DigitsProof.integer(Int32::MAX.to_i128))
        return {StringTerm.new(size), step ? step[1] : "false"}
      end
      receiver, path = evaluate(receiver_node, path)
      list_of_args = [] of Value
      node.args.each do |arg|
        if arg.is_a?(Crystal::RangeLiteral)
          list_of_args << CharTerm.new # placeholder; ranges are read below
          next
        end
        value, path = evaluate(arg, path)
        list_of_args << value
      end
      case receiver
      when IntTerm    then integer_call(node, receiver, list_of_args, path)
      when StringTerm then string_call(node, receiver, list_of_args, path)
      when IoTerm
        raise UnsupportedError.new("IO##{node.name}") unless node.name == "<<"
        {receiver, path}
      when BoolTerm
        raise UnsupportedError.new("Bool##{node.name}") unless node.name == "=="
        {BoolTerm.new("(= #{receiver.smt} #{truth(list_of_args.first)})"), path}
      else
        raise UnsupportedError.new("#{node.name} on #{receiver.class}")
      end
    end

    # `new(negative, digits, exponent)` inside Digits.
    private def construct(node : Crystal::Call, path : String) : {Value, String}
      raise UnsupportedError.new("new with #{node.args.size} arguments") unless node.args.size == 3
      digits, path = evaluate(node.args[1], path)
      exponent, path = evaluate(node.args[2], path)
      raise UnsupportedError.new("new with digits #{digits}") unless digits.is_a?(StringTerm)
      raise UnsupportedError.new("new with exponent #{exponent}") unless exponent.is_a?(IntTerm)
      construct_from(digits, exponent, path)
    end

    private def integer_call(node : Crystal::Call, receiver : IntTerm, list_of_args : Array(Value), path : String) : {Value, String}
      name = node.name
      if list_of_args.empty?
        if target = TYPE_BY_CONVERSION[name]?
          return convert(node, receiver, target, path)
        end
        if name == "-"
          result = "(- #{receiver.smt})"
          question(node, "overflow", "(and #{path} (not #{DigitsProof.fits(result, receiver.type_name)}))")
          return {IntTerm.new(result, receiver.type_name), "(and #{path} #{DigitsProof.fits(result, receiver.type_name)})"}
        end
        raise UnsupportedError.new("Int##{name}")
      end
      if name == "clamp" && list_of_args.size == 2
        low = list_of_args[0]
        high = list_of_args[1]
        raise UnsupportedError.new("clamp bounds") unless low.is_a?(IntTerm) && high.is_a?(IntTerm)
        raise UnsupportedError.new("clamp of mixed types") unless low.type_name == receiver.type_name && high.type_name == receiver.type_name
        # Comparable#clamp: max if above, then min if below, else self.
        smt = "(ite (> #{receiver.smt} #{high.smt}) #{high.smt} (ite (< #{receiver.smt} #{low.smt}) #{low.smt} #{receiver.smt}))"
        return {IntTerm.new(smt, receiver.type_name), path}
      end
      raise UnsupportedError.new("Int##{name} with #{list_of_args.size} arguments") unless list_of_args.size == 1
      right = list_of_args.first
      case name
      when "<", "<=", ">", ">="
        raise UnsupportedError.new("comparison with #{right}") unless right.is_a?(IntTerm)
        {BoolTerm.new("(#{name} #{receiver.smt} #{right.smt})"), path}
      when "=="
        raise UnsupportedError.new("comparison with #{right}") unless right.is_a?(IntTerm)
        {BoolTerm.new("(= #{receiver.smt} #{right.smt})"), path}
      when "!="
        raise UnsupportedError.new("comparison with #{right}") unless right.is_a?(IntTerm)
        {BoolTerm.new("(not (= #{receiver.smt} #{right.smt}))"), path}
      else
        arithmetic(name, receiver, right, path, node)
      end
    end

    # Crystal's checked integer arithmetic: the result has the type of the
    # left operand and raises OverflowError when it leaves that type.
    def arithmetic(name : String, left : Value, right : Value, path : String, node : Crystal::ASTNode) : {Value, String}
      if left.is_a?(StringTerm) && name == "+"
        raise UnsupportedError.new("String + #{right}") unless right.is_a?(StringTerm)
        sum = "(+ #{left.size} #{right.size})"
        question(node, "overflow", "(and #{path} (not #{DigitsProof.fits(sum, "Int32")}))")
        return {StringTerm.new(sum), "(and #{path} #{DigitsProof.fits(sum, "Int32")})"}
      end
      raise UnsupportedError.new("#{name} on #{left} and #{right}") unless left.is_a?(IntTerm) && right.is_a?(IntTerm)
      smt = case name
            when "+", "-", "*" then "(#{name} #{left.smt} #{right.smt})"
            when "//"
              divisor = right.smt.to_i128?
              raise UnsupportedError.new("division by #{right.smt}") unless divisor && divisor > 0
              "(div #{left.smt} #{right.smt})"
            else
              raise UnsupportedError.new("operator #{name}")
            end
      fits = DigitsProof.fits(smt, left.type_name)
      question(node, "overflow", "(and #{path} (not #{fits}))")
      {IntTerm.new(smt, left.type_name), "(and #{path} #{fits})"}
    end

    private def convert(node : Crystal::ASTNode, value : IntTerm, target : String, path : String) : {Value, String}
      fits = DigitsProof.fits(value.smt, target)
      question(node, "overflow", "(and #{path} (not #{fits}))")
      {IntTerm.new(value.smt, target), "(and #{path} #{fits})"}
    end

    # HAND: the size model of each String method the code calls.
    private def string_call(node : Crystal::Call, receiver : StringTerm, list_of_args : Array(Value), path : String) : {Value, String}
      name = node.name
      case name
      when "size", "bytesize"
        {IntTerm.new(receiver.size, "Int32"), path}
      when "empty?"
        {BoolTerm.new("(= #{receiver.size} 0)"), path}
      when "starts_with?", "ends_with?", "includes?"
        {BoolTerm.new(fresh_bool(name.rchop('?'))), path}
      when "to_i64?"
        value = fresh("power_value")
        @list_of_facts << DigitsProof.fits(value, "Int64")
        # An empty string is never a number.
        is_nil = fresh_bool("power_not_int64")
        @list_of_facts << "(=> (= #{receiver.size} 0) #{is_nil})"
        {MaybeInt.new(is_nil, IntTerm.new(value, "Int64")), path}
      when "partition"
        hint = (node.args.first?.as?(Crystal::CharLiteral).try(&.value) == 'e') ? %w(mantissa e power) : %w(whole point fraction)
        sizes = hint.map { |part| fresh_size("#{part}_size", receiver.size) }
        # Found: the separator is one character; not found: {self, "", ""}.
        @list_of_facts << "(= (+ #{sizes[0]} #{sizes[1]} #{sizes[2]}) #{receiver.size})"
        @list_of_facts << "(or (= #{sizes[1]} 1) (and (= #{sizes[1]} 0) (= #{sizes[2]} 0)))"
        {PartsTerm.new(sizes.map { |size| StringTerm.new(size) }), path}
      when "+"
        arithmetic("+", receiver, list_of_args.first, path, node)
      when "*"
        times = list_of_args.first
        raise UnsupportedError.new("String * #{times}") unless times.is_a?(IntTerm)
        # String#*: ArgumentError below zero; a one-byte string allocates
        # `times` bytes (capacity check), a longer one multiplies in Int32.
        question(node, "argument", "(and #{path} (< #{times.smt} 0))")
        total = "(* #{receiver.size} #{times.smt})"
        question(node, "overflow", "(and #{path} (>= #{times.smt} 0) (not #{DigitsProof.fits(total, "Int32")}))")
        okay = "(and #{path} (>= #{times.smt} 0) #{DigitsProof.fits(total, "Int32")})"
        size = fresh_size("repeated_size", DigitsProof.integer(Int32::MAX.to_i128))
        @list_of_facts << "(=> #{okay} (= #{size} #{total}))"
        {StringTerm.new(size), okay}
      when "[]"
        index(node, receiver, path)
      else
        if name.in?(SHRINKING_STRING_METHODS)
          {StringTerm.new(fresh_size("#{name}_size", receiver.size)), path}
        else
          raise UnsupportedError.new("String##{name}")
        end
      end
    end

    # HAND: String#[] with an index, a start and count, or a range: an
    # IndexError (or ArgumentError for a negative count) unless the start
    # lies within the string.
    private def index(node : Crystal::Call, receiver : StringTerm, path : String) : {Value, String}
      args = node.args
      if args.size == 1 && (range = args.first).is_a?(Crystal::RangeLiteral)
        start, path = evaluate(range.from, path)
        raise UnsupportedError.new("range start #{start}") unless start.is_a?(IntTerm)
        raise UnsupportedError.new("range with an end") unless range.to.is_a?(Crystal::Nop)
        inside = "(and (<= 0 #{start.smt}) (<= #{start.smt} #{receiver.size}))"
        question(node, "index", "(and #{path} (not #{inside}))")
        return {StringTerm.new(fresh_size("slice_size", receiver.size)), "(and #{path} #{inside})"}
      end
      if args.size == 1
        position, path = evaluate(args.first, path)
        raise UnsupportedError.new("index #{position}") unless position.is_a?(IntTerm)
        inside = "(and (<= 0 #{position.smt}) (< #{position.smt} #{receiver.size}))"
        question(node, "index", "(and #{path} (not #{inside}))")
        return {CharTerm.new, "(and #{path} #{inside})"}
      end
      raise UnsupportedError.new("String#[] with #{args.size} arguments") unless args.size == 2
      start, path = evaluate(args[0], path)
      count, path = evaluate(args[1], path)
      raise UnsupportedError.new("slice #{start}, #{count}") unless start.is_a?(IntTerm) && count.is_a?(IntTerm)
      inside = "(and (<= 0 #{start.smt}) (<= #{start.smt} #{receiver.size}) (<= 0 #{count.smt}))"
      question(node, "index", "(and #{path} (not #{inside}))")
      {StringTerm.new(fresh_size("slice_size", receiver.size)), "(and #{path} #{inside})"}
    end
  end

  # Finds `struct Digits` and its methods in a parsed file.
  class DigitsFinder < Crystal::Visitor
    getter method_by_name = {} of String => Crystal::Def
    @inside_digits = false

    def visit(node : Crystal::ClassDef) : Bool
      if node.name.names.last == "Digits"
        @inside_digits = true
        node.body.accept(self)
        @inside_digits = false
        return false
      end
      true
    end

    def visit(node : Crystal::Def) : Bool
      @method_by_name["#{node.receiver ? "self." : ""}#{node.name}"] = node if @inside_digits
      false
    end

    def visit(node : Crystal::ASTNode) : Bool
      true
    end
  end

  record Verdict, question : Question, domain : Domain, status : String, example : String, milliseconds : Float64

  class Prover
    getter list_of_verdicts = [] of Verdict

    def initialize(@solver_path : String, @output_directory : String)
    end

    def solve(script : String) : String
      output = IO::Memory.new
      Process.run(@solver_path, ["-in", "-T:#{TIMEOUT_MILLISECONDS // 1000}"], input: IO::Memory.new(script), output: output, error: output)
      output.to_s
    end

    # Asks each question of *translator* under *domain_fact*. A satisfiable
    # failure is retried with every size held small first, so the example
    # printed is the smallest input found.
    def ask(translator : Translator, domain : Domain, domain_fact : String) : Nil
      setup = (translator.list_of_declarations + translator.list_of_facts.map { |fact| "(assert #{fact})" }).join('\n')
      setup += "\n(assert #{domain_fact})"
      translator.list_of_questions.each_with_index do |question, index|
        script = "#{setup}\n(assert #{question.failure})\n(check-sat)\n"
        name = "#{domain.to_s.underscore}-#{question.method_name.rchop('?')}-#{index}-line#{question.line}"
        File.write(File.join(@output_directory, "#{name}.smt2"), script)
        started_at = Time.instant
        answer = solve(script).strip
        status = case answer
                 when "unsat" then "PROVED"
                 when "sat"   then "BROKEN"
                 else              "UNKNOWN"
                 end
        example = ""
        if status == "BROKEN"
          example = smallest_example(translator, script)
          File.write(File.join(@output_directory, "#{name}.example.txt"), example)
        end
        milliseconds = (Time.instant - started_at).total_milliseconds.round(1)
        @list_of_verdicts << Verdict.new(question, domain, status, example, milliseconds)
      end
    end

    private def smallest_example(translator : Translator, script : String) : String
      symbols = translator.symbol_by_hint.values.uniq
      list_of_limits = ["40", "4000", "40000000", nil]
      list_of_limits.each do |limit|
        bounded = script.sub("(check-sat)", "")
        if limit
          translator.list_of_size_symbols.each { |size| bounded += "(assert (<= #{size} #{limit}))\n" }
        end
        bounded += "(check-sat)\n(get-value (#{symbols.join(' ')}))\n"
        answer = solve(bounded)
        next unless answer.starts_with?("sat")
        return answer.lines.skip(1).join(' ').gsub(/\s+/, ' ').strip
      end
      "no model"
    end
  end

  # Turns a counterexample from the ParsedLiteral domain into float
  # literals and runs them through a compiler as a Bounds limit, to see
  # whether the input crashes the real code. HAND: the literal is built
  # from the model's sizes (digits before and after the point, trailing
  # zeros, exponent); a candidate that does not reproduce is reported as
  # such.
  class Confirmer
    getter list_of_lines = [] of String
    getter confirmed_count = 0_u32

    def initialize(@compiler_path : String, @output_directory : String)
    end

    def self.model(example : String) : Hash(String, String)
      by_hint = {} of String => String
      example.scan(/\((\w+?)_(\d+) (\(- \d+\)|-?\d+|true|false)\)/) do |match|
        by_hint[match[1]] = match[3].gsub(/[()\s]/, "").sub(/^-/, "-")
      end
      by_hint
    end

    def candidates(example : String) : Array(String)
      model = Confirmer.model(example)
      whole = (model["whole_size"]? || "1").to_i64.clamp(0_i64, 4000_i64)
      fraction = (model["fraction_size"]? || "0").to_i64.clamp(0_i64, 4000_i64)
      trailing = ((model["lstrip_size"]? || "0").to_i64 - (model["rstrip_size"]? || "0").to_i64).clamp(0_i64, 4000_i64)
      has_exponent = (model["e_size"]? || "1") == "1"
      power = if model["power_not_int64"]? == "true"
                (model["starts_with"]? == "true" ? "-" : "") + "9" * 30
              else
                model["power_value"]? || "0"
              end
      exponent = has_exponent ? "e#{power}" : ""
      list = [] of String
      [trailing, 0_i64].uniq.each do |zeros|
        width = whole + fraction
        nonzero = {width - zeros, 1_i64}.max
        digits = "1" * nonzero + "0" * {width - nonzero, 0_i64}.max
        head = whole > 0 ? digits[0, whole] : "0"
        tail = digits[whole..]? || ""
        list << "#{head}#{tail.empty? ? "" : ".#{tail}"}#{exponent}"
      end
      list << "1.#{"0" * {fraction - 1, 0_i64}.max}1#{exponent}" if fraction > 0
      list.uniq
    end

    # Builds each candidate as a Bounds limit and reports what the
    # compiler did: CRASH (an exception inside the compiler), REFUSED (a
    # compile error naming the limit) or ACCEPTED.
    def confirm(index : Int32, example : String) : Nil
      candidates(example).each_with_index do |literal, number|
        path = File.join(@output_directory, "confirm_#{index}_#{number}.cr")
        File.write(path, "@[Bounds(x: 0.0..#{literal})]\ndef probe(x : Float64) : Float64\n  x\nend\n")
        output = IO::Memory.new
        status = Process.run(@compiler_path, ["build", "--no-codegen", "--no-color", path], output: output, error: output)
        text = output.to_s
        verdict = if text.includes?("Arithmetic overflow") || text.includes?("found a bug")
                    "CRASH"
                  elsif status.success?
                    "ACCEPTED"
                  else
                    "REFUSED"
                  end
        @confirmed_count += 1 if verdict == "CRASH"
        first_line = text.lines.find(&.includes?("Error")) || text.lines.first? || ""
        shown = literal.size > 80 ? "#{literal[0, 40]}...(#{literal.size} chars)" : literal
        @list_of_lines << "CONFIRM #{verdict.ljust(8)} #{File.basename(path)} literal=#{shown} #{first_line.strip[0, 140]}"
      end
    end
  end

  def self.run(solver_path : String, source_path : String, output_directory : String, compiler_path : String?, output : IO) : Bool
    Dir.mkdir_p(output_directory)
    finder = DigitsFinder.new
    Crystal::Parser.parse(File.read(source_path)).accept(finder)
    parse_method = finder.method_by_name["self.parse"]? || raise UnsupportedError.new("no Digits.parse")
    prover = Prover.new(solver_path, output_directory)
    list_of_unsupported = [] of String

    # HAND: which method runs on which inputs (see Domain).
    {
      {Domain::ParsedLiteral, ["self.parse", "at_least_one?"]},
      {Domain::FormattedFloat, ["self.parse", "to_literal"]},
      {Domain::AnyDigits, ["at_least_one?", "to_literal"]},
    }.each do |domain, list_of_names|
      translator = Translator.new(domain, finder.method_by_name["initialize"]?)
      begin
        instance, reached = if domain.any_digits?
                              translator.any_digits
                            else
                              translator.translate_parse(parse_method)
                            end
        list_of_names.each do |name|
          next if name == "self.parse"
          method = finder.method_by_name[name]? || raise UnsupportedError.new("no Digits##{name}")
          translator.translate_instance(method, instance, reached)
        end
        prover.ask(translator, domain, "true")
      rescue error : UnsupportedError
        list_of_unsupported << "#{domain}: #{error.message}"
      end
    end

    prover.list_of_verdicts.each do |verdict|
      question = verdict.question
      output.puts "#{verdict.status.ljust(8)} #{verdict.domain.to_s.ljust(14)} #{question.kind.ljust(8)} #{question.method_name}:#{question.line} #{question.source.gsub('\n', ' ')[0, 70]} #{verdict.example}".rstrip
    end
    list_of_unsupported.each { |message| output.puts "UNSUPPORTED #{message}" }
    confirmed = 0_u32
    if compiler_path
      confirmer = Confirmer.new(compiler_path, output_directory)
      prover.list_of_verdicts.each_with_index do |verdict, index|
        next unless verdict.status == "BROKEN" && verdict.domain.parsed_literal?
        confirmer.confirm(index, verdict.example)
      end
      confirmer.list_of_lines.each { |line| output.puts line }
      confirmed = confirmer.confirmed_count
    end
    counts = prover.list_of_verdicts.group_by(&.status).transform_values(&.size)
    File.write(File.join(output_directory, "verdicts.json"), prover.list_of_verdicts.map { |verdict|
      {status: verdict.status, domain: verdict.domain.to_s, kind: verdict.question.kind, method: verdict.question.method_name,
       line: verdict.question.line, source: verdict.question.source, example: verdict.example, ms: verdict.milliseconds}
    }.to_json)
    output.puts "RESULT questions=#{prover.list_of_verdicts.size} proved=#{counts["PROVED"]? || 0} broken=#{counts["BROKEN"]? || 0} unknown=#{counts["UNKNOWN"]? || 0} unsupported=#{list_of_unsupported.size} confirmed_crashes=#{confirmed}"
    counts.keys.all?("PROVED") && list_of_unsupported.empty?
  end
end

usage = "usage: prove_digits Z3_PATH FLOAT_LIMIT_SOURCE OUTPUT_DIRECTORY [COMPILER]"
solver_path = ARGV[0]? || abort(usage)
source_path = ARGV[1]? || abort(usage)
output_directory = ARGV[2]? || abort(usage)
exit DigitsProof.run(solver_path, source_path, output_directory, ARGV[3]?, STDOUT) ? 0 : 1
