module Crystal::Mica::Regex
  class Parser
    # The deepest nesting of `(...)` and `[...]` in an extended class,
    # counting the class itself (PCRE2's ECLASS_NEST_LIMIT).
    MAX_EXTENDED_CLASS_DEPTH = 15_u8

    # What the item before the parser's position in an extended class was
    # (PCRE2's class_op_state).
    private enum SetOperandState
      # The start of an expression or of a `(` group.
      Empty
      # An operand: an operator or the end must follow.
      Operand
      # An operator: an operand must follow.
      Operator
    end

    # `(?[...])`, PCRE2's Perl extended class (pcre2pattern "Perl extended
    # character classes"); *start* is the `(`, @pos is just after the `[`.
    # The expression is read as PCRE2's parse_regex reads it, so a pattern
    # PCRE2 rejects is rejected with its message at its offset, and turned
    # into postfix steps by precedence: `!` binds tightest, then `&`, then
    # `+`, `|`, `-` and `^`, all left-associative. Space and tab are
    # skipped everywhere inside, as under `(?xx)`.
    private def parse_extended_class(start : Int32) : Nil
      syntax_error("missing terminating ] for character class", @pos) if @pos >= @bytes.size
      @ledger.charge_array(0, sizeof(Ast::SetStep), "an extended class", start)
      list_of_steps = [] of Ast::SetStep
      @ledger.charge_array(0, sizeof(Ast::SetOperation), "an extended class", start)
      list_of_operators = [] of Ast::SetOperation
      # The operator stack's height at each open `(`. Every operator takes
      # at least one pattern byte, so a height is at most `max_pattern_bytes`
      # (a positive `Int32`), which `UInt32` holds.
      @ledger.charge_array(0, sizeof(UInt32), "an extended class", start)
      list_of_group_bases = [] of UInt32
      # The open `(` groups and nested classes around the parser, the class
      # itself counted: at most `MAX_EXTENDED_CLASS_DEPTH`.
      depth = 1_u8
      state = SetOperandState::Empty
      inside_quote = false
      c = read_char
      loop do
        charge_work(1)
        if inside_quote
          unless c == '\\'.ord && peek_byte == 'E'.ord
            syntax_error("unexpected character in (?[...]) extended character class", @pos)
          end
          inside_quote = false
          @pos += 1
        elsif c == ' '.ord || c == '\t'.ord
          # Skipped, as under (?xx).
        elsif c == '['.ord && @bytes.size - @pos >= 3 && posix_opener?(@bytes[@pos]) && (terminator = posix_syntax_end(@pos))
          posix_start = @pos - 1
          after = terminator + 2
          if state.operand?
            @pos = after
            syntax_error("unexpected expression in extended character class (no preceding operator)", @pos)
          end
          unless @bytes[@pos] == ':'.ord
            @pos = after
            syntax_error("POSIX collating elements are not supported", @pos)
          end
          @pos += 1
          posix_negated = false
          if @bytes[@pos] == '^'.ord
            posix_negated = true
            @pos += 1
          end
          @ledger.charge_string(terminator - @pos, "a POSIX class name", @pos)
          posix_name = String.new(@bytes[@pos, terminator - @pos])
          @pos = after
          index = POSIX_NAMES.index(posix_name) || syntax_error("unknown POSIX class name", @pos)
          add_set_operand(list_of_steps, posix_class_item(index, posix_negated), posix_start)
          state = SetOperandState::Operand
        elsif c == '['.ord || c == '('.ord
          if state.operand?
            syntax_error("unexpected expression in extended character class (no preceding operator)", @pos)
          end
          if depth >= MAX_EXTENDED_CLASS_DEPTH
            syntax_error("extended character class nesting is too deep", @pos - 1)
          end
          if c == '['.ord
            operand = read_class_body(@pos - 1, true)
            @ledger.charge_append(sizeof(Ast::SetStep), "an extended class step", start)
            list_of_steps << Ast::SetOperand.new(operand)
            state = SetOperandState::Operand
          else
            syntax_error("missing closing parenthesis", @pos) if @pos >= @bytes.size
            @ledger.charge_append(sizeof(UInt32), "an extended class group", start)
            list_of_group_bases << list_of_operators.size.to_u32
            depth += 1
            state = SetOperandState::Empty
            # The character after `(` is read here and handled at the top
            # of the loop, as PCRE2 does.
            c = read_char
            next
          end
        elsif c == ']'.ord || c == ')'.ord
          if c == ']'.ord && !list_of_group_bases.empty?
            syntax_error("missing closing parenthesis", @pos - 1)
          end
          if c == ')'.ord && list_of_group_bases.empty?
            syntax_error("unmatched closing parenthesis", @pos)
          end
          if state.operator?
            syntax_error("expected operand after operator in extended character class", @pos)
          end
          if state.empty?
            syntax_error("empty expression in extended character class", @pos)
          end
          base = 0_u32
          if c == ')'.ord
            base = list_of_group_bases.pop
            depth -= 1
          end
          while list_of_operators.size > base
            add_set_step(list_of_steps, list_of_operators.pop, start)
          end
          if c == ']'.ord
            unless peek_byte == ')'.ord
              syntax_error("terminating ] with no following closing parenthesis in (?[...]", @pos)
            end
            @pos += 1
            break
          end
          state = SetOperandState::Operand
        elsif (operation = binary_set_operation(c))
          unless state.operand?
            syntax_error("unexpected operator in extended character class (no preceding operand)", @pos)
          end
          base = list_of_group_bases.last? || 0_u32
          while list_of_operators.size > base && set_precedence(list_of_operators.last) >= set_precedence(operation)
            add_set_step(list_of_steps, list_of_operators.pop, start)
          end
          @ledger.charge_append(sizeof(Ast::SetOperation), "an extended class operator", start)
          list_of_operators << operation
          state = SetOperandState::Operator
        elsif c == '!'.ord
          if state.operand?
            syntax_error("unexpected expression in extended character class (no preceding operator)", @pos)
          end
          @ledger.charge_append(sizeof(Ast::SetOperation), "an extended class operator", start)
          list_of_operators << Ast::SetOperation::Complement
          state = SetOperandState::Operator
        elsif c == '\\'.ord
          escape_start = @pos - 1
          escape = check_escape(in_class: true)
          kind = escape.escape_kind
          operand_item = nil
          if kind.literal?
            operand_item = Ast::ClassItem.range(escape.code_point, escape.code_point)
          elsif kind.word_boundary?
            operand_item = Ast::ClassItem.range(0x08, 0x08)
          elsif kind.named_backreference?
            operand_item = Ast::ClassItem.range('k'.ord, 'k'.ord)
          elsif kind.quote?
            inside_quote = true
          elsif kind.end_quote?
            # An orphan \E is ignored.
          elsif kind.not_newline?
            syntax_error("\\N is not supported in a class", @pos)
          elsif kind.property? || kind.not_property?
            operand_item = read_property(kind.not_property?, in_class: true)
          elsif kind.digit? || kind.not_digit? || kind.space? || kind.not_space? || kind.word? || kind.not_word? ||
                kind.horizontal_space? || kind.not_horizontal_space? || kind.vertical_space? || kind.not_vertical_space?
            operand_item = class_escape_item(kind)
          else
            syntax_error("escape sequence is invalid in character class", @pos)
          end
          if operand_item
            if state.operand?
              syntax_error("unexpected expression in extended character class (no preceding operator)", @pos)
            end
            add_set_operand(list_of_steps, operand_item, escape_start)
            state = SetOperandState::Operand
          end
        else
          syntax_error("unexpected character in (?[...]) extended character class", @pos)
        end
        syntax_error("missing terminating ] for character class", @pos) if @pos >= @bytes.size
        c = read_char
      end
      charge_node(instance_sizeof(Ast::ExtendedClass), start)
      append(Ast::ExtendedClass.new(start, list_of_steps))
      @quantifiable = true
    end

    # The binary operator *c* stands for in an extended class, or nil.
    private def binary_set_operation(c : Int32) : Ast::SetOperation?
      case c
      when '&'.ord          then Ast::SetOperation::Intersection
      when '+'.ord, '|'.ord then Ast::SetOperation::Union
      when '-'.ord          then Ast::SetOperation::Difference
      when '^'.ord          then Ast::SetOperation::SymmetricDifference
      end
    end

    # How tightly *operation* binds: `!` above `&` above the rest.
    private def set_precedence(operation : Ast::SetOperation) : UInt8
      case operation
      when .complement?   then 3_u8
      when .intersection? then 2_u8
      else                     1_u8
      end
    end

    # Appends an operand step for the class of the one *operand_item* written at
    # *offset*, charged.
    private def add_set_operand(list_of_steps : Array(Ast::SetStep), operand_item : Ast::ClassItem, offset : Int32) : Nil
      @ledger.charge_object(instance_sizeof(Ast::CharClass), "an extended class operand", offset)
      @ledger.charge_array(1, sizeof(Ast::ClassItem), "an extended class operand", offset)
      operand = Ast::CharClass.new(offset, [operand_item], false, @options)
      @ledger.charge_append(sizeof(Ast::SetStep), "an extended class step", offset)
      list_of_steps << Ast::SetOperand.new(operand)
    end

    # Appends the operator step *operation*, charged.
    private def add_set_step(list_of_steps : Array(Ast::SetStep), operation : Ast::SetOperation, offset : Int32) : Nil
      @ledger.charge_append(sizeof(Ast::SetStep), "an extended class step", offset)
      list_of_steps << Ast::SetOperator.new(operation)
    end
  end
end
