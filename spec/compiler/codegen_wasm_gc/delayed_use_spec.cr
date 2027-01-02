require "./spec_helper"

# A refusal must identify the input expression before producing an output
# module. Both command modes must point to the same line and column.
private def delayed_error(source : String) : String
  plain = expect_raises(ManagedCompilationError, /refusal\.cr:\d+:\d+/) { compile_refusal(source) }
  optimized = expect_raises(ManagedCompilationError, /refusal\.cr:\d+:\d+/) { compile_refusal(source, release: true) }
  message = plain.message || ""
  message[/refusal\.cr:\d+:\d+/].should eq((optimized.message || "")[/refusal\.cr:\d+:\d+/])
  reason = "wasm32-gc does not support a delayed read of "
  message.should contain(reason)
  (optimized.message || "").should contain(reason)
  message
end

describe "WasmGC pending places" do
  before_each { require_wasm_gc_tools }

  describe "#exit_home?" do
    it "observes a rescue name binding after either original tag" do
      source = <<-'CRYSTAL'
        def pick(flag : Bool) : Int32 | Exception
          value = flag ? 1 : Exception.new("old")
          begin
            return value
          ensure
            begin
              raise "new"
            rescue value
            end
          end
        end
        def show(flag : Bool) : Nil
          result = pick(flag)
          if result.is_a?(Exception)
            puts result.message
          else
            puts result
          end
        end
        show(true)
        show(false)
        CRYSTAL
      run_managed_source(source).should eq("new\nnew\n")
      run_managed_source(source, release: true).should eq("new\nnew\n")
    end

    context "at the boundary" do
      it "keeps a reference receiver's field live through a compatible write in ensure" do
        source = <<-'CRYSTAL'
          class Holder
            def initialize(@entry : Int32 | String)
            end
            def entry : Int32 | String
              @entry
            end
            def replace(@entry : Int32 | String) : Nil
            end
          end
          def pick(flag : Bool) : Int32 | String
            holder = Holder.new(flag ? 1 : "before")
            begin
              return holder.entry
            ensure
              holder.replace(8)
            end
          end
          result = pick(true)
          if result.is_a?(Int32)
            puts result
          else
            puts result
          end
          CRYSTAL
        run_managed_source(source).should eq("8\n")
        run_managed_source(source, release: true).should eq("8\n")
      end
    end

    context "just past the boundary" do
      it "rejects a narrowed return widened into a method result or an inline block join" do
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
          end
          def pick(flag : Bool) : Tag | Int32
            value = flag ? Tag.new(1) : 2
            begin
              return value if value.is_a?(Tag)
            ensure
              value = 9
            end
            0
          end
          puts pick(true).is_a?(Tag)
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, "refusal.cr:8:12") { compile_refusal(source, release: release) }
          (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of Tag across a possible replacement")
        end
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
          end
          def pick(flag : Bool, &) : Tag
            value = flag ? Tag.new(1) : nil
            yield
            begin
              return value if value
            ensure
              value = nil
            end
            Tag.new(0)
          end
          def run(stop : Bool) : Nil
            result = pick(true) { break nil if stop }
            puts result.nil?
          end
          run(false)
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, "refusal.cr:9:12") { compile_refusal(source, release: release) }
          (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of Tag across a possible replacement")
        end
      end

      it "refuses dispatch across a rescue that writes the argument slot" do
        source = <<-'CRYSTAL'
          def show(value : Int32, order : Int32) : Nil
            puts value
          end
          def show(value : Exception, order : Int32) : Nil
            puts value.message
          end
          def run(flag : Bool) : Nil
            value = flag ? 1 : Exception.new("old")
            show(value, (begin
              raise "new"
            rescue value
              0
            end))
          end
          run(true)
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, "refusal.cr:9:8") { compile_refusal(source, release: release) }
          (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of (Exception | Int32) across a possible replacement")
        end
      end

      it "refuses a hidden place returned by yield or by a compound yielding body" do
        source = <<-'CRYSTAL'
          def hand(clear : Proc(Nil), &) : Int32?
            begin
              yield
            ensure
              clear.call
            end
          end
          def run(flag : Bool) : Nil
            value = flag ? 7 : nil
            clear = -> { value = nil }
            puts hand(clear) { value }.nil?
          end
          run(true)
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, "refusal.cr:3:5") { compile_refusal(source, release: release) }
          (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of (Int32 | Nil) across a possible replacement")
        end
        source = <<-'CRYSTAL'
          class Holder
            def initialize(@entry : Int32?)
            end
            def hand(&) : Int32?
              yield
              @entry
            end
            def clear : Nil
              @entry = nil
            end
          end
          def pick(flag : Bool) : Int32?
            holder = Holder.new(flag ? 7 : nil)
            begin
              holder.hand { }
            ensure
              holder.clear
            end
          end
          puts pick(true).nil?
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, "refusal.cr:15:12") { compile_refusal(source, release: release) }
          (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of (Int32 | Nil) across a possible replacement")
        end
      end
    end
  end

  describe "#stable_owner?" do
    it "rejects replacement of the struct holding a delayed field during a call or ensure" do
      source = <<-'CRYSTAL'
        struct Holder
          def initialize(@entry : Int32 | String)
          end
          def entry : Int32 | String
            @entry
          end
        end
        def show(value : Int32, order : Int32) : Nil
          puts value
        end
        def show(value : String, order : Int32) : Nil
          puts value
        end
        def run(flag : Bool) : Nil
          holder = Holder.new(flag ? 1 : "before")
          replacement = Holder.new(8)
          show(holder.entry, (holder = replacement; 0))
        end
        run(true)
        CRYSTAL
      {false, true}.each do |release|
        error = expect_raises(ManagedCompilationError, "refusal.cr:17:15") { compile_refusal(source, release: release) }
        (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of (Int32 | String) across a possible replacement")
      end
      source = <<-'CRYSTAL'
        struct Holder
          def initialize(@entry : Int32 | String)
          end
          def entry : Int32 | String
            @entry
          end
        end
        def pick(flag : Bool) : Int32 | String
          holder = Holder.new(flag ? 1 : "before")
          replacement = Holder.new(8)
          begin
            return holder.entry
          ensure
            holder = replacement
          end
        end
        puts pick(true).is_a?(String)
        CRYSTAL
      {false, true}.each do |release|
        error = expect_raises(ManagedCompilationError, "refusal.cr:12:19") { compile_refusal(source, release: release) }
        (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of (Int32 | String) across a possible replacement")
      end
    end

    context "at the boundary" do
      it "preserves a fixed struct receiver across a write to a different local" do
        source = <<-'CRYSTAL'
          struct Holder
            def initialize(@entry : Int32?)
            end
            def entry : Int32?
              @entry
            end
          end
          def pick(flag : Bool) : Int32?
            holder = Holder.new(flag ? 1 : nil)
            other = Holder.new(3)
            begin
              return holder.entry
            ensure
              other = Holder.new(8)
              puts other.entry || 0
            end
          end
          puts pick(true) || 0
          CRYSTAL
        run_managed_source(source).should eq("8\n1\n")
        run_managed_source(source, release: true).should eq("8\n1\n")
      end
    end

    context "just past the boundary" do
      it "checks a replaced mixed parent of a concrete field before entering the receiver block" do
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
            def run(&) : Int32
              yield
              @number
            end
          end
          struct Holder
            def initialize(@tag : Tag)
            end
            def tag : Tag
              @tag
            end
          end
          def run(flag : Bool) : Nil
            holder = flag ? Holder.new(Tag.new(1)) : 2
            if holder.is_a?(Holder)
              puts holder.tag.run { holder = 8; holder = Holder.new(Tag.new(9)) }
            end
          end
          run(true)
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, "refusal.cr:19:17") { compile_refusal(source, release: release) }
          (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of Tag across a possible replacement")
        end
      end

      it "refuses a narrowed struct getter detached by a sibling assignment" do
        source = <<-'CRYSTAL'
          struct One
            def initialize(@entry : Int32?)
            end
            def entry : Int32?
              @entry
            end
          end
          struct Two
            def initialize(@entry : Int32?)
            end
            def entry : Int32?
              @entry
            end
          end
          def pick(flag : Bool) : Int32?
            holder = flag ? One.new(7) : Two.new(3)
            begin
              if holder.is_a?(One)
                return holder.entry
              end
            ensure
              holder = Two.new(nil)
            end
            0
          end
          puts pick(true).nil?
          CRYSTAL
        {false, true}.each do |release|
          error = expect_raises(ManagedCompilationError, "refusal.cr:19:21") { compile_refusal(source, release: release) }
          (error.message || "").lines.last.should eq("Error: wasm32-gc does not support a delayed read of (Int32 | Nil) across a possible replacement")
        end
      end
    end
  end
end

describe "WasmGC delayed transfers" do
  before_each { require_wasm_gc_tools }

  describe "#read_choice" do
    it "uses a snapshot through a second construct when only another local changes" do
      source = <<-'CRYSTAL'
        def relay(&)
          yield
        end
        def read(flag : Bool) : Int32?
          number = flag ? 7 : nil
          other = 0
          begin
            relay { number }
          ensure
            other = 2
            puts other
          end
        end
        puts (read(true) || 0)
        puts (read(false) || 0)
        CRYSTAL
      expected = "2\n7\n2\n0\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    context "at the boundary" do
      it "keeps a field snapshot across an unrelated assignment in an outer cleanup" do
        source = <<-'CRYSTAL'
          class Reading
            def initialize(@number : Int32?)
              @marker = 0_u8
            end
            def read : Int32?
              begin
                begin
                  @number
                rescue
                  @number
                end
              ensure
                @marker = 3_u8
              end
            end
            def marker : UInt8
              @marker
            end
          end
          sample = Reading.new(7)
          puts sample.marker
          puts (sample.read || 0)
          puts sample.marker
          CRYSTAL
        expected = "0\n7\n3\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "observes the last write in an evaluated nested argument of an ordinary call" do
        source = <<-'CRYSTAL'
          def report(value : Int32, later : Int32) : Int32
            puts value
            value + later
          end
          def report(value : String, later : Int32) : Int32
            puts "string"
            later
          end
          def check(flag : Bool) : Nil
            value = flag ? 1 : "s"
            puts report(value, report(value, (value = 8; 4)))
          end
          check(true)
          check(false)
          CRYSTAL
        expected = "8\n8\n20\nstring\nstring\n4\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "retains the saved overload for unread arguments whose tags become nil or a reference" do
        source = <<-'CRYSTAL'
          def show(value : Int32, later : Int32) : Nil
            puts "int"
          end
          def show(value : String, later : Int32) : Nil
            puts "string"
          end
          def show(value : Bool, later : Int32) : Nil
            puts "bool"
          end
          def show(value : Nil, later : Int32) : Nil
            puts "nil"
          end
          def check(flag : Bool) : Nil
            optional = flag ? 1 : nil
            integer = flag ? 2 : "before"
            answer = flag ? true : "before"
            show(optional, (optional = nil; 0))
            show(integer, (integer = "after"; 0))
            show(answer, (answer = "after"; 0))
          end
          check(true)
          check(false)
          CRYSTAL
        expected = "int\nint\nbool\nnil\nstring\nstring\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "preserves an unused narrowed receiver and unused proc and block arguments" do
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
            def tick(order : Int32) : Int32
              5
            end
          end
          def issue(flag : Bool, &) : Nil
            value = flag ? Tag.new(1) : nil
            if value
              yield value, (value = nil; 3)
            end
          end
          def report(flag : Bool) : Nil
            receiver = flag ? Tag.new(1) : 2
            if receiver.is_a?(Tag)
              puts receiver.tick((receiver = 8; 0))
            end
            call = ->(tag : Tag, order : Int32) { puts order; nil }
            value = flag ? Tag.new(4) : nil
            if value
              call.call(value, (value = nil; 3))
            end
          end
          report(true)
          issue(true) { |tag, order| puts order }
          CRYSTAL
        expected = "5\n3\n3\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end

      it "uses a direct ignoring literal even when another closure reads the cleared position" do
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
            def number : Int32
              @number
            end
          end
          def run(flag : Bool) : Nil
            reader = ->(tag : Tag, order : Int32) { puts tag.number; nil }
            value = flag ? Tag.new(4) : nil
            if value
              (->(tag : Tag, order : Int32) { puts order; nil }).call(value, (value = nil; 3))
            end
            reader.call(Tag.new(9), 2)
          end
          run(true)
          CRYSTAL
        {false, true}.each do |release|
          run_managed_source(source, release: release).should eq("3\n9\n")
          indirect = source.sub("(->(tag : Tag, order : Int32) { puts order; nil }).call",
            "callback = ->(tag : Tag, order : Int32) { puts order; nil }\n    callback.call")
          error = expect_raises(ManagedCompilationError, /refusal\.cr:13:19/) { compile_refusal(indirect, release: release) }
          (error.message || "").should contain("wasm32-gc does not support a delayed read of Tag across a possible replacement")
        end
      end

      it "reads the replacement on the loop iteration after assigning a different proc" do
        source = <<-'CRYSTAL'
          def run(flag : Bool) : Nil
            callback = ->(item : Int32 | String, order : Int32) { puts order; nil }
            iteration = 0_u8
            while iteration < 2_u8
              value = flag ? 1 : "unused"
              callback.call(value, (value = 8; 3))
              callback = ->(item : Int32 | String, order : Int32) { puts item if item.is_a?(Int32); nil }
              iteration += 1_u8
            end
          end
          run(true)
          CRYSTAL
        run_managed_source(source).should eq("3\n8\n")
        run_managed_source(source, release: true).should eq("3\n8\n")
      end

      it "keeps a receiver with a block and a widened yield when the location stays unchanged" do
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
            def run(&) : Int32
              yield
              @number
            end
          end
          def test(flag : Bool, &) : Nil
            value = flag ? 1 : "s"
            yield value, 2
            yield nil, 3
          end
          def check(flag : Bool) : Nil
            receiver = flag ? Tag.new(7) : 1
            if receiver.is_a?(Tag)
              puts receiver.run { puts 6 }
            end
          end
          check(true)
          test(true) do |item, order|
            puts item if item.is_a?(Int32)
            puts order
          end
          CRYSTAL
        expected = "6\n7\n1\n2\n3\n"
        run_managed_source(source).should eq(expected)
        run_managed_source(source, release: true).should eq(expected)
      end
    end

    context "just past the boundary" do
      it "refuses a pending local returned through a call with a block before the next argument writes it" do
        source = <<-'CRYSTAL'
          def relay(&)
            yield
          end
          def show(value : Int32, order : Int32) : Nil
            puts value
          end
          def show(value : String, order : Int32) : Nil
            puts value
          end
          def test(flag : Bool) : Nil
            value = flag ? 3 : "word"
            show(relay { value }, (value = 9; 1))
          end
          test(true)
          CRYSTAL
        error = expect_raises(ManagedCompilationError, /refusal\.cr:12:/) { compile_refusal(source) }
        (error.message || "").should contain("wasm32-gc does not support a delayed read")
        delayed_error(source).should contain("across a possible replacement")
      end

      it "refuses a changed local delivered by an inner handler, loop or block call" do
        {
          "(begin; value; rescue; value; end)",
          "(begin; value; ensure; puts 1; end)",
          "(while true; break value; end)",
          "relay { value }",
        }.each do |expression|
          source = <<-CRYSTAL
            def relay(&)
              yield
            end
            def read(flag : Bool) : Int32?
              value = flag ? 7 : nil
              begin
                return #{expression}
              ensure
                value = nil
              end
            end
            puts read(true).nil?
            CRYSTAL
          delayed_error(source).should contain("across a possible replacement")
        end
      end

      it "refuses a proc call that can change a captured cell through a second handler" do
        source = <<-'CRYSTAL'
          def read(flag : Bool) : Int32?
            value = flag ? 7 : nil
            clear = -> { value = nil }
            begin
              begin
                value
              rescue
                value
              end
            ensure
              clear.call
            end
          end
          puts read(true).nil?
          CRYSTAL
        delayed_error(source).should contain("(Int32 | Nil)")
      end

      it "refuses an observed scalar replacement and a narrowed optional struct at exit" do
        source = <<-'CRYSTAL'
          def show(value : Int32, order : Int32) : Nil
            puts value
          end
          def show(value : Nil, order : Int32) : Nil
            puts "nil"
          end
          def check(flag : Bool) : Nil
            value = flag ? 1 : nil
            show(value, (value = nil; 0))
          end
          check(true)
          CRYSTAL
        delayed_error(source).should contain("(Int32 | Nil)")
        delayed_error(<<-'CRYSTAL').should contain("Tag")
          struct Tag
            def initialize(@value : Int32)
            end
            def value : Int32
              @value
            end
          end
          def read(flag : Bool) : Tag
            value = flag ? Tag.new(4) : nil
            begin
              return value if value
            ensure
              value = nil
            end
            Tag.new(0)
          end
          puts read(true).value
          CRYSTAL
      end

      it "refuses a multi-target getter when a call from ensure can change the field" do
        source = <<-'CRYSTAL'
          class Cup
            def initialize(@value : Int32 | String)
            end
            def value : Int32 | String
              @value
            end
            def clear(@value : Int32 | String) : Nil
            end
          end
          class Mug < Cup
            def value : Int32 | String
              @value
            end
          end
          def read(cup : Cup) : Int32 | String
            return cup.value
          ensure
            cup.clear("gone")
          end
          def check(flag : Bool) : Nil
            puts read(flag ? Cup.new(1) : Mug.new(3)).is_a?(String)
          end
          check(true)
          CRYSTAL
        delayed_error(source).should contain("(Int32 | String)")
      end

      it "refuses a change across a widened yield or inside a receiver's block" do
        delayed_error(<<-'CRYSTAL').should contain("(Int32 | String)")
          def hand(flag : Bool, &) : Nil
            value = flag ? 1 : "s"
            yield value, (value = 8)
            yield nil, 0
          end
          hand(true) { |value, order| puts value if value.is_a?(Int32) }
          CRYSTAL
        delayed_error(<<-'CRYSTAL').should contain("Tag")
          struct Tag
            def initialize(@number : Int32)
            end
            def run(&) : Int32
              yield
              @number
            end
          end
          def test(flag : Bool) : Nil
            value = flag ? Tag.new(1) : 2
            if value.is_a?(Tag)
              puts value.run { value = 8; value = Tag.new(9) }
            end
          end
          test(true)
          CRYSTAL
      end
    end
  end

  describe "#read_payload" do
    it "selects on the earlier tag and copies matching scalar fields to a delayed argument" do
      source = <<-'CRYSTAL'
        struct Red
          def initialize(@number : Int32)
          end
          def number : Int32
            @number
          end
        end
        struct Blue
          def initialize(@number : Int32)
          end
          def number : Int32
            @number
          end
        end
        def show(value : Red, order : Int32) : Nil
          puts "red"
          puts value.number
        end
        def show(value : Blue, order : Int32) : Nil
          puts "blue"
          puts value.number
        end
        def check(flag : Bool) : Nil
          value = flag ? Red.new(1) : Blue.new(2)
          show(value, (value = Blue.new(8); 0))
        end
        check(true)
        check(false)
        CRYSTAL
      expected = "red\n8\nblue\n8\n"
      run_managed_source(source).should eq(expected)
      run_managed_source(source, release: true).should eq(expected)
    end

    context "at the boundary" do
      it "uses a compatible reference field on a read-only receiver" do
        source = <<-'CRYSTAL'
          struct Red
            def initialize(@label : String)
            end
            def read(order : Int32) : String
              @label
            end
          end
          struct Blue
            def initialize(@label : String)
            end
            def read(order : Int32) : String
              @label
            end
          end
          def check(flag : Bool) : Nil
            value = flag ? Red.new("old") : Blue.new("other")
            puts value.read((value = Blue.new("new"); 0))
          end
          check(true)
          CRYSTAL
        run_managed_source(source).should eq("new\n")
        run_managed_source(source, release: true).should eq("new\n")
      end
    end

    context "just past the boundary" do
      it "rejects a byte reinterpretation across different scalar widths" do
        source = <<-'CRYSTAL'
          def report(value : Int32, order : Int32) : Nil
            puts value
          end
          def report(value : Int64, order : Int32) : Nil
            puts value
          end
          def check(flag : Bool) : Nil
            value = flag ? 1 : 2_i64
            report(value, (value = 8_i64; 0))
          end
          check(true)
          CRYSTAL
        error = expect_raises(ManagedCompilationError, /refusal\.cr:9:/) { compile_refusal(source) }
        (error.message || "").should contain("wasm32-gc does not support a delayed read")
        delayed_error(source).should contain("(Int32 | Int64)")
      end

      it "refuses a receiver with an extra field even when the first field matches" do
        source = <<-'CRYSTAL'
          struct Red
            def initialize(@number : Int32)
            end
            def read(order : Int32) : Int32
              @number
            end
          end
          struct Blue
            def initialize(@number : Int32, @extra : Int32)
            end
            def read(order : Int32) : Int32
              @number + @extra
            end
          end
          def check(flag : Bool) : Nil
            value = flag ? Red.new(1) : Blue.new(2, 3)
            puts value.read((value = Blue.new(8, 9); 0))
          end
          check(true)
          CRYSTAL
        error = delayed_error(source)
        error.should contain("refusal.cr:17:8")
        error.should contain("(Blue | Red)")
      end

      it "refuses a narrowed handler result replaced by a scalar during cleanup" do
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
            def number : Int32
              @number
            end
          end
          def pick(flag : Bool) : Int32
            value = flag ? Tag.new(1) : 5
            result = begin
              if value.is_a?(Tag)
                value
              else
                Tag.new(2)
              end
            ensure
              value = 9
            end
            result.number
          end
          puts pick(true)
          CRYSTAL
        error = delayed_error(source)
        error.should contain("refusal.cr:11:5")
        error.should contain("a delayed read of Tag")
      end

      it "refuses a narrowed argument cleared while choosing a later overload" do
        source = <<-'CRYSTAL'
          struct Tag
            def initialize(@number : Int32)
            end
            def number : Int32
              @number
            end
          end
          def show(value : Tag, order : Int32) : Nil
            puts value.number
          end
          def show(value : Tag, order : String) : Nil
            puts value.number
          end
          def check(flag : Bool) : Nil
            value = flag ? Tag.new(4) : nil
            if value
              show(value, (value = nil; flag ? 1 : "s"))
            end
          end
          check(true)
          CRYSTAL
        error = delayed_error(source)
        error.should contain("refusal.cr:17:10")
        error.should contain("a delayed read of Tag")
      end

      it "refuses dissimilar fields and a write that would target a rebuilt copy" do
        delayed_error(<<-'CRYSTAL').should contain("across a possible replacement")
          struct Small
            def initialize(@value : Int32)
            end
            def read(order : Int32) : Int32
              @value
            end
          end
          struct Large
            def initialize(@value : Int64)
            end
            def read(order : Int32) : Int32
              5
            end
          end
          def check(flag : Bool) : Nil
            value = flag ? Small.new(1) : Large.new(2_i64)
            puts value.read((value = Large.new(8_i64); 0))
          end
          check(true)
          CRYSTAL
        delayed_error(<<-'CRYSTAL').should contain("Color")
          abstract struct Color
            def initialize(@number : Int32)
            end
            def number : Int32
              @number
            end
          end
          struct Red < Color
            def bump(order : Int32) : Int32
              @number += 1
              @number
            end
          end
          struct Blue < Color
            def bump(order : Int32) : Int32
              @number += 10
              @number
            end
          end
          def check(flag : Bool) : Nil
            value = flag ? Red.new(1) : Blue.new(2)
            puts value.bump((value = Blue.new(8); 0))
            puts value.number
          end
          check(true)
          CRYSTAL
      end
    end
  end
end
