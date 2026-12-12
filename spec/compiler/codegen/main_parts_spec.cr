require "../../spec_helper"

# A program whose top-level code passes `Registry#draw` a long block, as an
# Amber app's `config/routes.cr` does: each `route` makes a proc and adds it
# with the receiver of `with ... yield`, and a variable of the file counts
# the routes. The block of the second `draw` raises when the program is
# started with `boom`, inside a `begin ... rescue`.
private ROUTE_COUNT = 48

private def routes_source(list_of_paths : Array(String)) : String
  String.build do |io|
    list_of_paths.each_with_index do |path, index|
      io << "    route " << path.inspect << ", " << index << "\n"
      io << "    count &+= 1\n" if index % 5 == 0
    end
  end
end

private def list_of_initial_paths : Array(String)
  Array.new(ROUTE_COUNT) { |index| "/r#{index}" }
end

private def registry_source : String
  <<-CRYSTAL
    class Registry
      getter list_of_entries = [] of String

      def draw(name : String, &)
        with self yield
        @list_of_entries << "drawn \#{name}"
      end

      def add(path : String, handler : Proc(Int32, Int32)) : Nil
        @list_of_entries << "\#{path}=\#{handler.call(2)}"
      end

      def fail_on(mode : String) : Nil
        raise "failed in \#{mode}" if ARGV[0]? == mode
      end
    end

    macro route(path, factor)
      %handler = ->(value : Int32) { value &* {{factor}} }
      %label = {{path}}
      add(%label, %handler)
    end
    CRYSTAL
end

private def program_source(list_of_paths : Array(String), inserted : Bool) : String
  <<-CRYSTAL
    require "./registry"

    count = 0
    registry = Registry.new
    registry.draw("main") do
    #{inserted ? %(    add("/inserted", ->(value : Int32) { value &* 0 })\n) : ""}#{routes_source(list_of_paths)}
      maybe = ARGV[0]? == "nil" ? nil : "kept"
      add(maybe || "none", ->(value : Int32) { value })
    end
    begin
      registry.draw("guarded") do
    #{routes_source(list_of_paths.map { |path| "/guarded#{path}" })}
        fail_on("boom")
    #{routes_source(list_of_paths.map { |path| "/after#{path}" })}
      end
    rescue error
      puts "rescued: \#{error.message}"
    end
    puts registry.list_of_entries.join(",")
    puts count
    CRYSTAL
end

# The output a program of *list_of_paths* prints, computed in Crystal.
private def expected_output(list_of_paths : Array(String), *, boom : Bool = false, inserted : Bool = false) : String
  list_of_entries = [] of String
  list_of_entries << "/inserted=0" if inserted
  count = 0
  add_routes = ->(list_of_drawn : Array(String)) do
    list_of_drawn.each_with_index do |path, index|
      list_of_entries << "#{path}=#{index * 2}"
      count += 1 if index % 5 == 0
    end
  end
  add_routes.call(list_of_paths)
  list_of_entries << "kept=2"
  list_of_entries << "drawn main"
  add_routes.call(list_of_paths.map { |path| "/guarded#{path}" })
  rescued = nil
  if boom
    rescued = "rescued: failed in boom\n"
  else
    add_routes.call(list_of_paths.map { |path| "/after#{path}" })
    list_of_entries << "drawn guarded"
  end
  "#{rescued}#{list_of_entries.join(",")}\n#{count}\n"
end

private class MainPartsProgram
  getter directory : String
  getter list_of_paths : Array(String)
  getter? inserted = false
  @edit_count = 0

  def initialize(@directory : String)
    Dir.mkdir_p(@directory)
    @list_of_paths = list_of_initial_paths
    File.write(File.join(@directory, "registry.cr"), registry_source)
    write_program
  end

  def inserted=(@inserted : Bool) : Bool
    write_program
    @inserted
  end

  def program : String
    File.join(@directory, "program.cr")
  end

  def executable : String
    File.join(@directory, "program")
  end

  def list_of_paths=(@list_of_paths : Array(String)) : Array(String)
    write_program
    @list_of_paths
  end

  private def write_program : Nil
    File.write(program, program_source(@list_of_paths, @inserted))
    @edit_count += 1
    File.touch(program, Time.utc + (@edit_count * 5).seconds)
  end

  def build(*, parts : Bool = true, single_module : Bool = false) : Crystal::Compiler
    compiler = Crystal::Compiler.new
    compiler.incremental = !single_module
    compiler.single_module = single_module
    compiler.n_threads = 2
    ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
    with_env("CRYSTAL_MAIN_PART_NODES", "50") do
      with_env("CRYSTAL_MAIN_PARTS", parts ? nil : "0") do
        compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
      end
    end
    compiler
  end

  def output(list_of_arguments : Array(String) = [] of String) : String
    Process.capture([executable] + list_of_arguments)
  end

  # The object files of the parts in the cache, by name, with their
  # modification times.
  def part_objects : Hash(String, Time)
    cache_directory = Crystal::CacheDir.instance.directory_for(program)
    Dir.glob(File.join(cache_directory, "126main126*.o")).to_h do |path|
      {File.basename(path), File.info(path).modification_time}
    end
  end
end

private def with_env(name : String, value : String?, &)
  previous = ENV[name]?
  ENV[name] = value
  begin
    yield
  ensure
    ENV[name] = previous
  end
end

private def with_main_parts_program(name : String, & : MainPartsProgram ->) : Nil
  with_tempfile(name) do |directory|
    yield MainPartsProgram.new(directory)
  end
end

describe "Code gen: top-level code in parts" do
  it "runs a long block of top-level code in parts, as it runs in the main function" do
    with_main_parts_program("main_parts_run") do |main_parts_program|
      main_parts_program.build
      main_parts_program.part_objects.size.should be > 4
      main_parts_program.output.should eq(expected_output(main_parts_program.list_of_paths))
      main_parts_program.output(["boom"]).should eq(expected_output(main_parts_program.list_of_paths, boom: true))
      main_parts_program.output(["nil"]).should contain("none=2")
    end
  end

  it "keeps top-level code in the main function when parts are off" do
    with_main_parts_program("main_parts_off") do |main_parts_program|
      main_parts_program.build(parts: false)
      main_parts_program.part_objects.should be_empty
      main_parts_program.output.should eq(expected_output(main_parts_program.list_of_paths))
    end
  end

  it "compiles only the part of an edited statement" do
    with_main_parts_program("main_parts_edit") do |main_parts_program|
      main_parts_program.build
      list_of_paths = main_parts_program.list_of_paths.dup
      list_of_paths[ROUTE_COUNT // 2] = "/edited"
      main_parts_program.list_of_paths = list_of_paths
      compiler = main_parts_program.build

      list_of_compiled = compiler.main_part_outcomes.select { |name, outcome| outcome.starts_with?("compiled") && !name.includes?("index") }
      # The edited route is in one part of each of the three blocks, and
      # the index part of each block calls it under its new name.
      list_of_compiled.size.should be <= 3, compiler.main_part_outcomes.inspect
      compiler.main_module_outcome.to_s.should_not start_with("compiled")
      main_parts_program.part_objects.size.should be > 4
      main_parts_program.output.should eq(expected_output(list_of_paths))
    end
  end

  it "patches the parts below a statement added at the top" do
    with_main_parts_program("main_parts_insert") do |main_parts_program|
      main_parts_program.build
      list_of_paths = main_parts_program.list_of_paths
      main_parts_program.inserted = true
      compiler = main_parts_program.build

      list_of_compiled = compiler.main_part_outcomes.select { |name, outcome| outcome.starts_with?("compiled") && !name.includes?("index") }
      list_of_patched = compiler.main_part_outcomes.select { |_, outcome| outcome.includes?("patched") }
      list_of_compiled.size.should be <= 3, compiler.main_part_outcomes.inspect
      list_of_patched.size.should be > 0, compiler.main_part_outcomes.inspect
      # The parts are called from an index part whose name comes from the
      # block, so the main module is not compiled again.
      compiler.main_module_outcome.to_s.should_not start_with("compiled")
      compiler.main_part_outcomes.keys.any?(&.includes?("index")).should be_true, compiler.main_part_outcomes.inspect
      main_parts_program.output.should eq(expected_output(list_of_paths, inserted: true))
      main_parts_program.output(["boom"]).should eq(expected_output(list_of_paths, boom: true, inserted: true))
    end
  end

  it "runs a long block of top-level code in parts in single-module mode" do
    with_main_parts_program("main_parts_single_module") do |main_parts_program|
      main_parts_program.build(single_module: true)
      main_parts_program.part_objects.should be_empty
      main_parts_program.output.should eq(expected_output(main_parts_program.list_of_paths))
      main_parts_program.output(["boom"]).should eq(expected_output(main_parts_program.list_of_paths, boom: true))
      main_parts_program.output(["nil"]).should contain("none=2")
    end
  end

  it "emits single-module main parts and non-trivial constant/class-var initializers as noinline" do
    with_env("CRYSTAL_MAIN_PART_NODES", "50") do
      with_env("CRYSTAL_MAIN_PARTS", nil) do
        body = Array.new(30) { |i| "  x = x &+ #{i}" }.join("\n")
        mod = codegen(<<-CRYSTAL, single_module: true)
          def compute(n : Int32) : Int32
            n &+ 1
          end

          def run(&)
            yield
          end

          class Holder
            @@value : Int32 = compute(41)

            def self.value : Int32
              @@value
            end
          end

          class SideEffect
            @@x = 0

            def self.set
              @@x = 3
            end

            def self.x
              @@x
            end
          end

          DYNAMIC = compute(1)
          LITERAL_AFTER_EFFECT = begin
            SideEffect.set
            1 &+ 2
          end
          x = DYNAMIC &+ Holder.value &+ LITERAL_AFTER_EFFECT &+ SideEffect.x
          run do
          #{body}
          end
          x
          CRYSTAL

        part_names = [] of String
        mod.functions.each do |func|
          part_names << func.name if Crystal::CodeGenVisitor::MainParts.part_module_name?(func.name)
        end
        {% if flag?(:win32) || flag?(:wasm32) %}
          part_names.should be_empty
        {% else %}
          part_names.should_not be_empty
          part_names.each do |name|
            func = mod.functions[name]
            func.linkage.should eq(LLVM::Linkage::Internal)
            func.attributes.includes?(LLVM::Attribute::NoInline).should be_true
          end
        {% end %}

        mod.functions["~DYNAMIC:const_init"].attributes.includes?(LLVM::Attribute::NoInline).should be_true
        mod.functions["~LITERAL_AFTER_EFFECT:const_init"].attributes.includes?(LLVM::Attribute::NoInline).should be_true
        mod.functions["~Holder::value:init"].attributes.includes?(LLVM::Attribute::NoInline).should be_true
      end
    end
  end

  it "splits single-module top-level bodies at the threshold and keeps bodies below it inline" do
    part_nodes = Crystal::CodeGenVisitor::MainParts::SMALLEST_PART_NODE_COUNT
    threshold = part_nodes * Crystal::CodeGenVisitor::MainParts::SPLIT_FACTOR

    build_threshold_source = ->(extra_tail_nodes : Int32) do
      # Each `x = x &+ i &+ 1` statement has 7 AST nodes; 14 statements = 98 nodes.
      # Adding 1 or 2 trailing `x` statements (1 node each) hits 99 and 100 exactly.
      statements = Array.new(14) { |i| "  x = x &+ #{i} &+ 1" }
      extra_tail_nodes.times { statements << "  x" }
      <<-CRYSTAL
        def run(&)
          yield
        end

        x = 0
        run do
        #{statements.join("\n")}
        end
        x
        CRYSTAL
    end

    scan_block_nodes = ->(node : Crystal::ASTNode) do
      root = node.as?(Crystal::Expressions) || raise "expected root AST to be Crystal::Expressions, got #{node.class}"
      run_call = root.expressions.find { |expr| expr.is_a?(Crystal::Call) && expr.name == "run" }.as?(Crystal::Call) ||
                 raise "expected a call to `run` in threshold fixture"
      block = run_call.block || raise "expected `run` call in threshold fixture to have a block"
      body = block.body.as?(Crystal::Expressions) || raise "expected `run` block body to be Crystal::Expressions, got #{block.body.class}"
      body.expressions.sum do |statement|
        scan = Crystal::CodeGenVisitor::MainParts::Scan.new
        statement.accept scan
        scan.node_count
      end
    end

    collect_part_names = ->(mod : LLVM::Module) do
      names = [] of String
      mod.functions.each do |func|
        names << func.name if Crystal::CodeGenVisitor::MainParts.part_module_name?(func.name)
      end
      names
    end

    with_env("CRYSTAL_MAIN_PART_NODES", part_nodes.to_s) do
      with_env("CRYSTAL_MAIN_PARTS", nil) do
        below_result = semantic(build_threshold_source.call(1), inject_primitives: true)
        scan_block_nodes.call(below_result.node).should eq(threshold - 1)
        below_mod = below_result.program.codegen(below_result.node, single_module: true)[""].mod
        collect_part_names.call(below_mod).should be_empty

        at_result = semantic(build_threshold_source.call(2), inject_primitives: true)
        scan_block_nodes.call(at_result.node).should eq(threshold)
        at_mod = at_result.program.codegen(at_result.node, single_module: true)[""].mod
        at_parts = collect_part_names.call(at_mod)
        {% if flag?(:win32) || flag?(:wasm32) %}
          at_parts.should be_empty
        {% else %}
          at_parts.should_not be_empty
          at_parts.each do |name|
            func = at_mod.functions[name]
            func.linkage.should eq(LLVM::Linkage::Internal)
            func.attributes.includes?(LLVM::Attribute::NoInline).should be_true
          end
        {% end %}
      end

      with_env("CRYSTAL_MAIN_PARTS", "0") do
        disabled_result = semantic(build_threshold_source.call(2), inject_primitives: true)
        disabled_mod = disabled_result.program.codegen(disabled_result.node, single_module: true)[""].mod
        collect_part_names.call(disabled_mod).should be_empty
      end
    end

    # Upper configuration boundaries: largest safe Int32 multiplication, one past it, and Int32::MAX.
    largest_safe = Int32::MAX // Crystal::CodeGenVisitor::MainParts::SPLIT_FACTOR
    [largest_safe, largest_safe + 1, Int32::MAX].each do |configured_nodes|
      with_env("CRYSTAL_MAIN_PART_NODES", configured_nodes.to_s) do
        with_env("CRYSTAL_MAIN_PARTS", nil) do
          large_result = semantic(build_threshold_source.call(2), inject_primitives: true)
          large_mod = large_result.program.codegen(large_result.node, single_module: true)[""].mod
          collect_part_names.call(large_mod).should be_empty
        end
      end
    end
  end

  it "checks whole-region outlining eligibility in MainParts.outlinable_region?" do
    parse_statements = ->(code : String) do
      node = Crystal::Parser.parse(code)
      node.is_a?(Crystal::Expressions) ? node.expressions : [node]
    end

    # Eligible clean region (including a plain ProcLiteral without blocks, pointerof, or special vars).
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call(<<-CRYSTAL)).should be_true
      x = 1
      fn = ->(v : Int32) { v &+ 1 }
      x = fn.call(x)
      CRYSTAL

    # Excluded shape: nested Block at top level, inside control flow, or inside a ProcLiteral.
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("run { 1 }")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("if cond; run { 1 }; end")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("fn = -> { run { 1 } }")).should be_false

    # Excluded shape: pointerof and out at any depth.
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("a = 1; pointerof(a)")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("a = nil; pointerof(a.@field)")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("if cond; a = 1; pointerof(a); end")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("fn = -> { a = 1; pointerof(a) }")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("LibFoo.bar(out b)")).should be_false

    # Excluded shape: direct $~ / $? writes and reads at any depth.
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call(%(a = 1; $~ = "x"))).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("a = 1; $? = 1")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("a = $~")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("a = $?")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("a = $1")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("if cond; a = $~; end")).should be_false
    Crystal::CodeGenVisitor::MainParts.outlinable_region?(parse_statements.call("fn = -> { $~ = 1 }")).should be_false

    # Excluded shape: callee marked as using special vars, both directly and nested.
    [
      <<-CRYSTAL,
        def set_match(v : Int32) : Nil
          $~ = v
        end

        def run(&)
          yield
        end

        run do
          set_match(1)
        end
        CRYSTAL
      <<-CRYSTAL,
        def set_match(v : Int32) : Nil
          $~ = v
        end

        def run(&)
          yield
        end

        cond = true
        run do
          if cond
            set_match(1)
          end
        end
        CRYSTAL
      <<-CRYSTAL,
        def set_match(v : Int32) : Nil
          $~ = v
        end

        def run(&)
          yield
        end

        run do
          fn = -> { set_match(1) }
          fn.call
        end
        CRYSTAL
    ].each do |source|
      result = semantic(source, inject_primitives: true)
      root = result.node.as?(Crystal::Expressions) || raise "expected Crystal::Expressions root"
      run_call = root.expressions.find { |expr| expr.is_a?(Crystal::Call) && expr.name == "run" }.as?(Crystal::Call) ||
                 raise "expected a call to `run`"
      block = run_call.block || raise "expected `run` to have a block"
      body = block.body
      stmts = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
      Crystal::CodeGenVisitor::MainParts.outlinable_region?(stmts).should be_false
    end
  end

  it "excludes regions with nested blocks from outlining and preserves nested block locals" do
    filler = Array.new(24) { |i| "  acc = acc &+ #{i + 1}" }.join("\n")
    # Covers the nested-block pointerof example and nested StaticArray#to_unsafe.
    source = <<-CRYSTAL
      @[NoInline]
      def touch_buffer(ptr : Int64*, len : Int32) : Int64
        sum = 0_i64
        i = 0
        while i < len
          sum &+= ptr[i]
          i &+= 1
        end
        sum
      end

      @[NoInline]
      def clobber_stack(depth : Int32) : Int64
        scratch = StaticArray(Int64, 256).new { |i| 0x5a5a5a5a5a5a5a5a_i64 ^ depth ^ i }
        value = touch_buffer(scratch.to_unsafe, 256)
        depth > 0 ? clobber_stack(depth - 1) &+ value : value
      end

      def run(&)
        yield
      end

      acc = 0_i64
      barrier = 0
      saved_ptr = Pointer(Int64).null
      saved_buf = Pointer(Int64).null
      run do
      #{filler}
        run do
          nested = 42_i64
          saved_ptr = pointerof(nested)
        end
        run do
          buf = StaticArray[101_i64, 202_i64, 303_i64, 404_i64]
          saved_buf = buf.to_unsafe
        end
        -> { barrier }
        sink = clobber_stack(8)
        puts "\#{saved_ptr.value},\#{saved_buf[0]},\#{saved_buf[1]},\#{saved_buf[2]},\#{saved_buf[3]},\#{acc},\#{sink != 0}"
      end
      CRYSTAL

    expected = "42,101,202,303,404,300,true\n"

    [false, true].each do |single_module|
      with_tempfile("main_parts_nested_block_#{single_module}") do |directory|
        Dir.mkdir_p(directory)
        program_path = File.join(directory, "program.cr")
        executable_path = File.join(directory, "program")
        File.write(program_path, source)

        compiler = Crystal::Compiler.new
        compiler.incremental = !single_module
        compiler.single_module = single_module
        compiler.n_threads = 2
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        with_env("CRYSTAL_MAIN_PART_NODES", "50") do
          with_env("CRYSTAL_MAIN_PARTS", nil) do
            compiler.compile(Crystal::Compiler::Source.new(program_path, source), executable_path)
          end
        end

        unless single_module
          cache_directory = Crystal::CacheDir.instance.directory_for(program_path)
          Dir.glob(File.join(cache_directory, "126main126*.o")).should be_empty
        end

        Process.capture([executable_path]).should eq(expected)
      end
    end

    # Even a plain nested block without pointerof or StaticArray disqualifies outlining.
    with_env("CRYSTAL_MAIN_PART_NODES", "50") do
      with_env("CRYSTAL_MAIN_PARTS", nil) do
        mod = codegen(<<-CRYSTAL, single_module: true)
          def run(&)
            yield
          end

          acc = 0_i64
          run do
          #{filler}
            run do
              acc = acc &+ 1
            end
            acc
          end
          CRYSTAL
        part_names = [] of String
        mod.functions.each do |func|
          part_names << func.name if Crystal::CodeGenVisitor::MainParts.part_module_name?(func.name)
        end
        part_names.should be_empty
      end
    end
  end

  it "excludes regions with pointerof from outlining and preserves stack storage in both modes" do
    filler = Array.new(24) { |i| "  acc = acc &+ #{i + 1}" }.join("\n")
    source = <<-CRYSTAL
      @[NoInline]
      def touch_buffer(ptr : Int64*, len : Int32) : Int64
        sum = 0_i64
        i = 0
        while i < len
          sum &+= ptr[i]
          i &+= 1
        end
        sum
      end

      @[NoInline]
      def clobber_stack(depth : Int32) : Int64
        scratch = StaticArray(Int64, 256).new { |i| 0x5a5a5a5a5a5a5a5a_i64 ^ depth ^ i }
        value = touch_buffer(scratch.to_unsafe, 256)
        depth > 0 ? clobber_stack(depth - 1) &+ value : value
      end

      def run(&)
        yield
      end

      acc = 0_i64
      barrier = 0
      saved_ptr = Pointer(Int64).null
      run do
      #{filler}
        saved_ptr = (taken = 0x1122334455667788_i64; pointerof(taken))
        -> { barrier }
        sink = clobber_stack(8)
        puts "\#{saved_ptr.value},\#{acc},\#{sink != 0}"
      end
      CRYSTAL

    expected = "#{0x1122334455667788_i64},300,true\n"

    [false, true].each do |single_module|
      with_tempfile("main_parts_pointerof_#{single_module}") do |directory|
        Dir.mkdir_p(directory)
        program_path = File.join(directory, "program.cr")
        executable_path = File.join(directory, "program")
        File.write(program_path, source)

        compiler = Crystal::Compiler.new
        compiler.incremental = !single_module
        compiler.single_module = single_module
        compiler.n_threads = 2
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        with_env("CRYSTAL_MAIN_PART_NODES", "50") do
          with_env("CRYSTAL_MAIN_PARTS", nil) do
            compiler.compile(Crystal::Compiler::Source.new(program_path, source), executable_path)
          end
        end

        unless single_module
          cache_directory = Crystal::CacheDir.instance.directory_for(program_path)
          Dir.glob(File.join(cache_directory, "126main126*.o")).should be_empty
        end

        Process.capture([executable_path]).should eq(expected)
      end
    end

    with_env("CRYSTAL_MAIN_PART_NODES", "50") do
      with_env("CRYSTAL_MAIN_PARTS", nil) do
        mod = codegen(<<-CRYSTAL, single_module: true)
          def run(&)
            yield
          end

          acc = 0_i64
          barrier = 0
          saved_ptr = Pointer(Int64).new(0_u64)
          run do
          #{filler}
            saved_ptr = (taken = 0x1122334455667788_i64; pointerof(taken))
            -> { barrier }
            saved_ptr.value &+ acc
          end
          CRYSTAL
        part_names = [] of String
        mod.functions.each do |func|
          part_names << func.name if Crystal::CodeGenVisitor::MainParts.part_module_name?(func.name)
        end
        part_names.should be_empty
      end
    end
  end

  it "preserves value-type locals in eligible outlined regions in both compilation modes" do
    filler = Array.new(24) { |i| "  acc = acc &+ #{i + 1}" }.join("\n")
    source = <<-CRYSTAL
      @[NoInline]
      def touch_buffer(ptr : Int64*, len : Int32) : Int64
        sum = 0_i64
        i = 0
        while i < len
          sum &+= ptr[i]
          i &+= 1
        end
        sum
      end

      @[NoInline]
      def clobber_stack(depth : Int32) : Int64
        scratch = StaticArray(Int64, 256).new { |i| 0x5a5a5a5a5a5a5a5a_i64 ^ depth ^ i }
        value = touch_buffer(scratch.to_unsafe, 256)
        depth > 0 ? clobber_stack(depth - 1) &+ value : value
      end

      def run(&)
        yield
      end

      acc = 0_i64
      barrier = 0
      saved_buf = Pointer(Int64).null
      run do
      #{filler}
        saved_buf = (buf = StaticArray[101_i64, 202_i64, 303_i64, 404_i64]; buf.to_unsafe)
        # Non-outlinable closure closes the preceding outlined part before clobbering the stack.
        -> { barrier }
        sink = clobber_stack(8)
        puts "\#{saved_buf[0]},\#{saved_buf[1]},\#{saved_buf[2]},\#{saved_buf[3]},\#{acc},\#{sink != 0}"
      end
      CRYSTAL

    expected = "101,202,303,404,300,true\n"

    [false, true].each do |single_module|
      with_tempfile("main_parts_value_type_#{single_module}") do |directory|
        Dir.mkdir_p(directory)
        program_path = File.join(directory, "program.cr")
        executable_path = File.join(directory, "program")
        File.write(program_path, source)

        compiler = Crystal::Compiler.new
        compiler.incremental = !single_module
        compiler.single_module = single_module
        compiler.n_threads = 2
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        with_env("CRYSTAL_MAIN_PART_NODES", "50") do
          with_env("CRYSTAL_MAIN_PARTS", nil) do
            compiler.compile(Crystal::Compiler::Source.new(program_path, source), executable_path)
          end
        end

        {% unless flag?(:win32) || flag?(:wasm32) %}
          unless single_module
            cache_directory = Crystal::CacheDir.instance.directory_for(program_path)
            Dir.glob(File.join(cache_directory, "126main126*.o")).should_not be_empty
          end
        {% end %}

        Process.capture([executable_path]).should eq(expected)
      end
    end
  end

  it "excludes regions with special-variable uses from outlining in both compilation modes" do
    filler = Array.new(24) { |i| "  acc = acc &+ #{i + 1}" }.join("\n")
    source = <<-CRYSTAL
      def set_match(value : String) : Nil
        $~ = value
      end

      def set_status(value : Int32) : Nil
        $? = value
      end

      def run(&)
        yield
      end

      acc = 0_i64
      barrier = 0
      run do
      #{filler}
        set_match("matched")
        set_status(42)
        -> { barrier }
        puts "inside:\#{$~},\#{$?},\#{acc}"
      end
      puts "outside:\#{$~},\#{$?}"
      CRYSTAL

    expected = "inside:matched,42,300\noutside:matched,42\n"

    [false, true].each do |single_module|
      with_tempfile("main_parts_special_vars_#{single_module}") do |directory|
        Dir.mkdir_p(directory)
        program_path = File.join(directory, "program.cr")
        executable_path = File.join(directory, "program")
        File.write(program_path, source)

        compiler = Crystal::Compiler.new
        compiler.incremental = !single_module
        compiler.single_module = single_module
        compiler.n_threads = 2
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        with_env("CRYSTAL_MAIN_PART_NODES", "50") do
          with_env("CRYSTAL_MAIN_PARTS", nil) do
            compiler.compile(Crystal::Compiler::Source.new(program_path, source), executable_path)
          end
        end

        unless single_module
          cache_directory = Crystal::CacheDir.instance.directory_for(program_path)
          Dir.glob(File.join(cache_directory, "126main126*.o")).should be_empty
        end

        Process.capture([executable_path]).should eq(expected)
      end
    end

    with_env("CRYSTAL_MAIN_PART_NODES", "50") do
      with_env("CRYSTAL_MAIN_PARTS", nil) do
        mod = codegen(<<-CRYSTAL, single_module: true)
          class Object
            def not_nil!
              self
            end
          end

          def set_match(value : Int32) : Nil
            $~ = value
          end

          def run(&)
            yield
          end

          acc = 0_i64
          barrier = 0
          run do
          #{filler}
            set_match(99)
            -> { barrier }
            acc
          end
          v = $~
          v ? v : 0
          CRYSTAL
        part_names = [] of String
        mod.functions.each do |func|
          part_names << func.name if Crystal::CodeGenVisitor::MainParts.part_module_name?(func.name)
        end
        part_names.should be_empty
      end
    end
  end

  it "keeps special-variable propagation intact in nested yielding blocks in both compilation modes" do
    filler = Array.new(24) { |i| "      acc = acc &+ #{i + 1}" }.join("\n")
    source = <<-CRYSTAL
      def bar(&)
        yield
      end

      def foo(&)
        acc = 0_i64
        bar do
      #{filler}
          $~ = "hey"
          yield acc
        end
      end

      a = nil
      total = 0_i64
      foo do |acc|
        a = $~
        total = acc
      end
      puts "\#{a},\#{total}"
      CRYSTAL

    expected = "hey,300\n"

    [false, true].each do |single_module|
      with_tempfile("main_parts_nested_special_vars_#{single_module}") do |directory|
        Dir.mkdir_p(directory)
        program_path = File.join(directory, "program.cr")
        executable_path = File.join(directory, "program")
        File.write(program_path, source)

        compiler = Crystal::Compiler.new
        compiler.incremental = !single_module
        compiler.single_module = single_module
        compiler.n_threads = 2
        ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
        with_env("CRYSTAL_MAIN_PART_NODES", "50") do
          with_env("CRYSTAL_MAIN_PARTS", nil) do
            compiler.compile(Crystal::Compiler::Source.new(program_path, source), executable_path)
          end
        end

        unless single_module
          cache_directory = Crystal::CacheDir.instance.directory_for(program_path)
          Dir.glob(File.join(cache_directory, "126main126*.o")).should be_empty
        end

        Process.capture([executable_path]).should eq(expected)
      end
    end
  end
end
