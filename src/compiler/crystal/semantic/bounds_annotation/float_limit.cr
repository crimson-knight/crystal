module Crystal
  struct BoundsAnnotation
    # The one rule for float limits: a float limit, written as a literal or
    # as a named constant of any declared type, is accepted when its value
    # is finite and exactly representable at the width of the field it
    # bounds; any other value (it rounds at that width, underflows to zero,
    # overflows, or is not finite) is a compile error that names the limit,
    # the field's type and the nearest representable value to write.
    #
    # A literal's value is the number its text writes (`0.1` is one tenth,
    # which no float holds); a constant's value is the number the program
    # stores in it. Each is read as exact decimal digits and compared with
    # the exact digits of the nearest float of the width, so no limit is
    # ever rounded on its way to the check or to anything that prints it.
    struct FloatLimit
      # Why a value is not a limit at a width.
      enum Problem
        Rounds
        Underflows
        Overflows
        NotFinite
      end

      # The limit when it is accepted, otherwise the nearest value of the
      # width, or NaN when there is none. A Float32 value is held exactly.
      getter value : Float64
      getter problem : Problem?

      private def initialize(@value : Float64, @problem : Problem?, @float32 : Bool)
      end

      # Reads *text*, the decimal digits of a number literal as the lexer
      # keeps them (`1000.5`, `1e-50`, `16777217`), at Float32 (*float32*)
      # or Float64 width.
      def self.read(text : String, float32 : Bool) : self
        digits = Digits.parse(text)
        exact = digits.to_s
        nearest = float32 ? exact.to_f32?.try(&.to_f64) : exact.to_f64?
        unless nearest && nearest.finite?
          # Beyond the width: at least 1 overflows, below 1 underflows.
          if digits.at_least_one?
            return new(largest(float32, digits.negative?), :overflows, float32)
          end
          return new(0.0, :underflows, float32)
        end
        return new(nearest, nil, float32) if Digits.of(nearest) == digits
        new(nearest, nearest == 0 ? Problem::Underflows : Problem::Rounds, float32)
      end

      # Reads the number a constant holds at Float32 (*float32*) or Float64
      # width.
      def self.of(number : Number::Primitive, float32 : Bool) : self
        if number.is_a?(Float::Primitive)
          double = number.to_f64
          return new(double, :not_finite, float32) if double.nan?
          return new(largest(float32, double < 0), :not_finite, float32) if double.infinite?
          return read(Digits.of(double).to_s, float32)
        end
        read(number.to_s, float32)
      end

      private def self.largest(float32 : Bool, negative : Bool) : Float64
        largest = float32 ? Float32::MAX.to_f64 : Float64::MAX
        negative ? -largest : largest
      end

      # Whether the value is a limit at its width.
      def accepted? : Bool
        @problem.nil?
      end

      # Names the width: Float32 or Float64.
      private def width : String
        @float32 ? "Float32" : "Float64"
      end

      # Describes the problem, then names the nearest value to write, as
      # in "rounds at Float32 precision; the nearest Float32 value to write
      # is 0.100000001490116119384765625".
      def explanation : String
        problem = @problem
        reason = if problem.nil?
                   "is exactly representable at #{width} precision"
                 elsif problem.rounds?
                   "rounds at #{width} precision"
                 elsif problem.underflows?
                   "underflows to 0.0 at #{width} precision"
                 elsif problem.overflows?
                   "overflows at #{width} precision"
                 else
                   "is not finite"
                 end
        return "#{reason} and has no nearest #{width} value; write a finite number" if @value.nan?
        "#{reason}; the nearest #{width} value to write is #{Digits.of(@value).to_literal}"
      end

      # The exact value of a decimal number: *digits* times ten to the
      # *exponent*, with no leading or trailing zeros in *digits* (empty for
      # zero).
      struct Digits
        getter? negative : Bool
        getter digits : String
        getter exponent : Int64

        # Takes the sign, the significant digits and the power of ten they
        # are scaled by, as `parse` and `of` produce them. The exponent is
        # held within half of Int64 either way, far past anything a float
        # can hold, so a digit count added to it always fits an Int64.
        def initialize(@negative : Bool, @digits : String, exponent : Int64)
          @exponent = exponent.clamp(Int64::MIN // 2, Int64::MAX // 2)
        end

        # Reads decimal text: an optional sign, digits with an optional
        # point, and an optional `e` exponent.
        def self.parse(text : String) : self
          negative = text.starts_with?('-')
          body = text.lchop('-').lchop('+').delete('_')
          mantissa, _, power = body.downcase.partition('e')
          whole, _, fraction = mantissa.partition('.')
          # An exponent beyond a quarter of Int64 is far beyond either width;
          # holding it there leaves room for the digit counts below.
          exponent = power.empty? ? 0_i64 : (power.to_i64? || (power.starts_with?('-') ? Int64::MIN : Int64::MAX))
          exponent = exponent.clamp(Int64::MIN // 4, Int64::MAX // 4)
          exponent -= fraction.size
          all = (whole + fraction).lstrip('0')
          stripped = all.rstrip('0')
          exponent += all.size - stripped.size
          stripped.empty? ? new(false, "", 0_i64) : new(negative, stripped, exponent)
        end

        # The exact decimal value of a finite *float*.
        def self.of(float : Float64) : self
          # Every finite Float64 ends within 1074 decimal places, and one of
          # at least 1 within 52; asking no more keeps the text inside the
          # formatter's buffer.
          parse((float.abs < 1 ? "%.1074f" : "%.52f") % float)
        end

        # Whether the value's magnitude is at least 1.
        def at_least_one? : Bool
          !@digits.empty? && @digits.size.to_i64 + @exponent >= 1
        end

        # Writes the number in full, without an exponent.
        def to_s(io : IO) : Nil
          io << '-' if @negative
          io << (@digits.empty? ? "0" : @digits) << 'e' << @exponent
        end

        # Writes the value as a Crystal float literal: plain digits for
        # moderate magnitudes, otherwise one digit before the point and an
        # exponent.
        def to_literal : String
          return "0.0" if @digits.empty?
          String.build do |io|
            io << '-' if @negative
            point = @digits.size.to_i64 + @exponent
            if @exponent >= 0 && point <= 21
              io << @digits << "0" * @exponent << ".0"
            elsif @exponent < 0 && point > 0
              io << @digits[0, point] << '.' << @digits[point..]
            elsif @exponent < 0 && point > -6
              io << "0." << "0" * -point << @digits
            else
              io << @digits[0] << '.' << (@digits.size > 1 ? @digits[1..] : "0") << 'e' << (point - 1)
            end
          end
        end
      end
    end
  end
end
