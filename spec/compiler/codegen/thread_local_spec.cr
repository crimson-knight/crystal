{% skip_file if flag?(:openbsd) || (flag?(:win32) && flag?(:gnu)) %}

require "../../spec_helper"

describe "Codegen: thread local" do
  it "works with class variables" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Foo
      @[ThreadLocal]
      @@var = 123

      def self.var
        @@var
      end

      def self.var=(@@var)
      end
    end

    Thread.new { Foo.var = 456 }.join

    Foo.var
    CRYSTAL
  end

  it "isolates a guarded class variable write between threads (#534)" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Example
      @@ready = true
      @@flag = 0

      def self.mark(value : Int32)
        @[ThreadLocal]
        @@flag = value if @@ready
        @@flag
      end

      def self.flag
        @@flag
      end
    end

    Example.mark(123)
    worker = 0
    Thread.new { worker = Example.mark(456) }.join
    worker == 456 ? Example.flag : 0
    CRYSTAL
  end

  it "isolates a class variable write after macro code that expands to nothing (#534)" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Example
      @@flag = 0

      def self.mark(value : Int32)
        @[ThreadLocal]
        {% if flag?(:missing_flag) %}
          puts "mark"
        {% end %}
        @@flag = value
        @@flag
      end

      def self.flag
        @@flag
      end
    end

    Example.mark(123)
    worker = 0
    Thread.new { worker = Example.mark(456) }.join
    worker == 456 ? Example.flag : 0
    CRYSTAL
  end

  it "isolates an inherited class variable that is used before its parent marks it (#534)" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Parent
      @@flag = 0

      def self.flag
        @@flag
      end

      def self.store(value : Int32)
        @@flag = value
      end

      def self.mark(value : Int32)
        @[ThreadLocal]
        @@flag = value
      end
    end

    class Child < Parent
    end

    Child.store(123)
    Parent.mark(1)
    worker = 0
    Thread.new { Child.store(456); worker = Child.flag }.join
    worker == 456 ? Child.flag : 0
    CRYSTAL
  end

  # The compiler refuses this, with an annotated declaration too (see the
  # examples below): https://github.com/crimson-knight/crystal/issues/543
  pending "isolates a class variable that one call reaches in a parent and a child (#543)" do
    run(<<-CRYSTAL).to_i.should eq(1)
    require "prelude"

    class Parent
      @@flag = 0

      def flag
        @@flag
      end

      def mark(value : Int32)
        @[ThreadLocal]
        @@flag = value
      end
    end

    class Child < Parent
    end

    list_of_examples = [Parent.new, Child.new]
    list_of_examples.each &.mark(1)
    Thread.new { list_of_examples.each &.mark(2) }.join
    list_of_examples.sum(&.flag) == 2 ? 1 : 0
    CRYSTAL
  end

  context "with a class variable that one call reaches in a parent and a child (#543)" do
    {
      "an instance method that reads it"       => {"def flag; @@flag; end", "list_of_examples.each &.flag"},
      "an instance method that writes it"      => {"def flag; @@flag = 2; end", "list_of_examples.each &.flag"},
      "an instance method that points to it"   => {"def flag; pointerof(@@flag); end", "list_of_examples.each &.flag"},
      "a class method that reads it"           => {"def self.flag; @@flag; end", "list_of_examples.each &.class.flag"},
      "a class method that writes it"          => {"def self.flag; @@flag = 2; end", "list_of_examples.each &.class.flag"},
      "a method and only the child is marked"  => {"def flag; @@flag; end", "Child.mark; list_of_examples.each &.flag"},
      "a method and only the parent is marked" => {"def flag; @@flag; end", "list_of_examples.each &.flag; Parent.mark"},
    }.each do |title, (method, calls)|
      it "names the class variable and its place for #{title}" do
        code = <<-CRYSTAL
          require "prelude"

          class Parent
            #{title.ends_with?("marked") ? "" : "@[ThreadLocal]"}
            @@flag = 0

            #{method}

            def self.mark
              @[ThreadLocal]
              @@flag = 1
            end
          end

          class Child < Parent
          end

          list_of_examples = [Parent.new, Child.new]
          #{calls}
          CRYSTAL
        error = expect_raises(Crystal::TypeException) { codegen(code) }
        error.message.should eq("thread local class variable @@flag can't be reached by one call on Parent and its subclasses yet: call each class on its own")
        {error.line_number, error.column_number}.should eq({7, method.index!("@@flag") + 3})
      end
    end

    it "accepts a call on each class" do
      run(<<-CRYSTAL).to_i.should eq(12)
        require "prelude"

        class Parent
          @[ThreadLocal]
          @@flag = 0

          def self.flag=(@@flag)
          end

          def self.flag
            @@flag
          end
        end

        class Child < Parent
        end

        Parent.flag = 10
        Child.flag = 2
        Parent.flag &+ Child.flag
        CRYSTAL
    end

    it "accepts one call when the first value needs code, which is read through a function" do
      run(<<-CRYSTAL).to_i.should eq(12)
        require "prelude"

        class Parent
          def flag
            @@flag
          end

          def flag=(@@flag)
          end
        end

        class Child < Parent
        end

        list_of_examples = [Parent.new, Child.new]
        list_of_examples[0].flag = [10]
        list_of_examples[1].flag = [2]

        class Parent
          @[ThreadLocal]
          @@flag : Array(Int32) = [1, 2, 3]
        end

        list_of_examples.sum(&.flag.sum)
        CRYSTAL
    end
  end

  it "works with class variable in main thread" do
    run(<<-CRYSTAL).to_i.should eq(123)
    require "prelude"

    class Foo
      @[ThreadLocal]
      @@a = 123

      def self.a
        @@a
      end
    end

    Foo.a
    CRYSTAL
  end

  it "compiles with class variable referenced from initializer" do
    run(<<-CRYSTAL)
    require "prelude"

    class Foo
      @[ThreadLocal]
      @@x : Foo?
      @@x = nil

      def self.x
        @@x ||= new
      end

      def initialize
        Foo.x
      end
    end

    0
    CRYSTAL
  end

  # An uppercase class variable is deprecated, and still compiles.
  it "keeps a class variable apart from the constant of the same name (#573)" do
    run(<<-CRYSTAL).to_string.should eq("[1, 2, 0] 3")
    require "prelude"

    class Foo
      X = [1, 2, ARGV.size]
      @[ThreadLocal]
      @@X : Int32 = 3 + ARGV.size

      def self.both : String
        "\#{X} \#{@@X}"
      end
    end

    Foo.both
    CRYSTAL
  end
end

# The annotation reaches the write only if the entire group is selected.
private def grouped_access(read : String, calls : String, tag : String = "@[ThreadLocal]") : String
  <<-CRYSTAL
    require "prelude"

    class Parent
      @@flag = 0

      def flag
        #{read}
      end

      def self.mark(value : Int32)
        #{tag}
        (saved = value; @@flag = saved)
      end
    end

    class Child < Parent
    end

    Parent.mark(123)
    Child.mark(456)
    #{calls}
    CRYSTAL
end

private VIRTUAL_READ  = "[Parent.new, Child.new].sum(&.flag)"
private VIRTUAL_ERROR = "thread local class variable @@flag can't be reached by one call on Parent and its subclasses yet: call each class on its own"

private def deferred_grouped_access(calls : String, tag : String = "@[ThreadLocal]") : String
  code = grouped_access("@@flag", <<-CRYSTAL, tag)
    def step0
      #{calls}
    end
    {% for index in 1..10 %}
      def step{{index}}
        step{{index - 1}}
      end
    {% end %}
    puts step10
    CRYSTAL
  with_temp_executable("deferred_grouped_access") do |path|
    compiler = create_spec_compiler
    compiler.resident_ir_megabytes = 1
    compiler.compile(Crystal::Compiler::Source.new("grouped.cr", code), path)
    compiler.last_module_spill.should_not(be_nil).deferred_fun_count.should be > 0
    Process.capture(path)
  end
end

describe Crystal::CodeGenVisitor do
  describe "#read_class_var" do
    it "reads the value selected by a group" do
      run(grouped_access("@@flag", "Parent.new.flag")).to_i.should eq(123)
    end

    context "at the boundary with two concrete receivers" do
      it "keeps their values separate" do
        run(grouped_access("@@flag", "Parent.new.flag &+ Child.new.flag")).to_i.should eq(579)
      end
    end

    context "just past the boundary with one virtual read" do
      it "locates the read of the grouped target" do
        error = expect_raises(Crystal::TypeException, VIRTUAL_ERROR) { codegen(grouped_access("@@flag", VIRTUAL_READ)) }
        {error.line_number, error.column_number}.should eq({7, 5})
      end
    end
  end

  describe "#read_class_var_ptr" do
    it "takes the address of the selected variable" do
      run(grouped_access("pointerof(@@flag).value", "Child.new.flag")).to_i.should eq(456)
    end

    context "at the boundary with a shared virtual target" do
      it "takes the address for either concrete type" do
        run(grouped_access("pointerof(@@flag).value", VIRTUAL_READ, "")).to_i.should eq(579)
      end
    end

    context "just past the boundary with a thread local target" do
      it "locates the address expression" do
        error = expect_raises(Crystal::TypeException, VIRTUAL_ERROR) { codegen(grouped_access("pointerof(@@flag).value", VIRTUAL_READ)) }
        {error.line_number, error.column_number}.should eq({7, 15})
      end
    end
  end

  describe "#target_def_fun" do
    it "calls the method in each thread with its own grouped target" do
      run(grouped_access("@@flag", "Thread.new { Parent.mark(7) }.join; Parent.new.flag")).to_i.should eq(123)
    end

    context "at the boundary with a shared write through the receiver" do
      it "generates the setter for both types" do
        run(grouped_access("@@flag = 1", VIRTUAL_READ, "")).to_i.should eq(2)
      end
    end

    context "just past the boundary when the group selected the variable" do
      it "reports the write while generating the method" do
        expect_raises(Crystal::TypeException, VIRTUAL_ERROR) { codegen(grouped_access("@@flag = 1", VIRTUAL_READ)) }
      end
    end
  end

  describe "#generate_deferred_funs" do
    it "generates a deferred read of the marked variable" do
      deferred_grouped_access("Parent.new.flag").should eq("123\n")
    end

    context "at the boundary before the group is annotated" do
      it "generates a deferred virtual read" do
        deferred_grouped_access(VIRTUAL_READ, "").should eq("579\n")
      end
    end

    context "just past the boundary after the group is annotated" do
      it "refuses the deferred virtual read" do
        expect_raises(Crystal::TypeException, VIRTUAL_ERROR) { deferred_grouped_access(VIRTUAL_READ) }
      end
    end
  end
end
