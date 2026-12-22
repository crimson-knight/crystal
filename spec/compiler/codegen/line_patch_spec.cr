require "../../spec_helper"

# A program whose `Model` module holds a plain method, a method with a
# block and a proc, a method made by a macro, and a method that raises.
private MODEL_SOURCE = <<-CRYSTAL
  # Comment line one.
  # Comment line two.
  # Comment line three.
  class Model
    def initialize(@base : Int32)
    end

    def total : Int32
      sum = @base
      [1, 2, 3].each do |step|
        sum &+= step
      end
      adder = ->(value : Int32) { value &+ @base }
      adder.call(sum)
    end

    define_reader answer, 42

    def narrow(value : Int32 | String) : Int32
      value.as(Int32)
    end

    def boom : Int32
      raise "boom in the model" if @base > 100
      @base
    end
  end
  CRYSTAL

private LIST_OF_SOURCES = {
  "macros.cr" => <<-CRYSTAL,
    macro define_reader(name, value)
      def {{name}} : Int32
        result = {{value}} &+ @base
        raise "raised inside generated answer" if @base < 0
        result
      end
    end
    CRYSTAL
  "model.cr"     => MODEL_SOURCE,
  "bystander.cr" => <<-CRYSTAL,
    class Bystander
      def answer
        ARGV.size &+ 7
      end
    end
    CRYSTAL
  "program.cr" => <<-CRYSTAL,
    require "./macros"
    require "./model"
    require "./bystander"

    mode = ARGV[0]? || ""
    model = Model.new(mode == "boom" ? 1000 : (mode == "macro" ? -1 : 0))
    puts model.total
    puts model.answer
    puts model.narrow(mode == "cast" ? "text" : 3)
    puts model.boom
    puts Bystander.new.answer
    CRYSTAL
}

private EXPECTED_OUTPUT = "6\n42\n3\n0\n7\n"

private class LinePatchProgram
  getter directory : String
  @edit_count = 0

  def initialize(@directory : String)
    Dir.mkdir_p(@directory)
    LIST_OF_SOURCES.each { |name, source| File.write(File.join(@directory, name), source) }
  end

  def program : String
    File.join(@directory, "program.cr")
  end

  def executable : String
    File.join(@directory, "program")
  end

  def cache_directory : String
    Crystal::CacheDir.instance.directory_for(program)
  end

  def edit(name : String, before : String, after : String) : Nil
    path = File.join(@directory, name)
    source = File.read(path)
    raise "#{name} does not hold #{before.inspect}" unless source.includes?(before)

    File.write(path, source.sub(before, after))
    @edit_count += 1
    File.touch(path, Time.utc + (@edit_count * 5).seconds)
  end

  # The line of *text* in the file named *name*.
  def line_of(name : String, text : String) : Int32
    index = File.read(File.join(@directory, name)).lines.index(&.includes?(text)) || raise "#{name} does not hold #{text.inspect}"
    index + 1
  end

  def build(*, verify : Bool = false, line_patch : Bool = true, resident_modules : Int32 = 0) : {Crystal::IrSkip::Stats, Crystal::Compiler}
    compiler = Crystal::Compiler.new
    compiler.incremental = true
    compiler.n_threads = 2
    # With a limit, IR generation spills modules to disk in parts, and the
    # object of a module holds one line table per part.
    compiler.resident_modules = resident_modules
    compiler.line_patch = line_patch
    compiler.dsymutil = true
    ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
    previous_verify = ENV["CRYSTAL_LINE_PATCH_VERIFY"]?
    ENV["CRYSTAL_LINE_PATCH_VERIFY"] = verify ? "1" : nil
    begin
      compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
    ensure
      ENV["CRYSTAL_LINE_PATCH_VERIFY"] = previous_verify
    end
    {compiler.last_ir_skip_stats || raise("the build kept no keys"), compiler}
  end

  def output : String
    Process.capture(executable)
  end

  # What the program prints on its standard error in *mode*: `boom` makes
  # `Model#boom` raise, `cast` makes the cast in `Model#narrow` fail.
  def error_output(mode : String) : String
    error = IO::Memory.new
    Process.run(executable, [mode], output: Process::Redirect::Close, error: error)
    error.to_s
  end
end

private def patched?(stats : Crystal::IrSkip::Stats, module_name : String) : Bool
  stats.list_of_patched_units.includes?(module_name)
end

private def regenerated?(stats : Crystal::IrSkip::Stats, module_name : String) : Bool
  stats.list_of_regenerated_units.any?(&.starts_with?("#{module_name}: "))
end

private def with_line_patch_program(name : String, & : LinePatchProgram ->) : Nil
  with_tempfile(name) do |directory|
    line_patch_program = LinePatchProgram.new(directory)
    stats, _ = line_patch_program.build
    stats.skipped_units.should eq(0)
    line_patch_program.output.should eq(EXPECTED_OUTPUT)
    yield line_patch_program
  end
end

# The backtrace names `model.cr` at the line of the `raise` in `Model#boom`,
# and a failing cast names the line of the cast.
private def expect_exact_backtrace(line_patch_program : LinePatchProgram) : Nil
  {% if flag?(:darwin) || flag?(:linux) %}
    line = line_patch_program.line_of("model.cr", %(raise "boom in the model"))
    backtrace = line_patch_program.error_output("boom")
    backtrace.should contain("boom in the model")
    backtrace.should contain("model.cr:#{line}:")
  {% end %}
  cast_line = line_patch_program.line_of("model.cr", "value.as(Int32)")
  cast_message = line_patch_program.error_output("cast")
  cast_message.should contain("Cast from String to Int32 failed, at #{line_patch_program.directory}/model.cr:#{cast_line}:")
end

private def expect_macro_backtrace(recipient : LinePatchProgram, donor : LinePatchProgram, line : Int32) : Nil
  {% if flag?(:darwin) || flag?(:linux) %}
    recipient.line_of("model.cr", "define_reader answer, 42").should eq(line)
    trace = recipient.error_output("macro")
    trace.should contain("raised inside generated answer")
    trace.should contain("./model.cr:#{line}:3 in 'answer'")
    trace.should_not contain(donor.directory)
  {% end %}
end

# Stop at the public configuration callback. The skip decision immediately
# after it needs the effective state, including the exact marker contents.
private def portable_configuration(marker : String?, incremental : Bool = true) : {Bool, String}
  with_tempdir do
    source = Crystal::Compiler::Source.new(File.expand_path("program.cr"), "1")
    compiler = Crystal::Compiler.new
    compiler.incremental = incremental
    local = Crystal::CacheDir.instance.directory_for(source.filename)
    path = File.join(local, Crystal::PrebuiltCache::PORTABLE_PATHS_MARKER)
    File.write(path, marker) if marker
    begin
      compiler.compile_configure_program(source, "app") do |program|
        return {program.portable_cache_paths?, compiler.build_shape_identity}
      end
    ensure
      File.delete?(path) if marker
    end
  end
  raise "missing program configuration callback"
end

describe Crystal::Compiler do
  describe "#compile_configure_program" do
    it "keeps the original paths when the marker is absent" do
      portable_configuration(nil)[0].should be_false
    end

    context "at the boundary of a complete marker" do
      it "enables portable paths for an incremental edit" do
        portable_configuration("1\n")[0].should be_true
      end
    end

    context "just past the boundary of a complete marker" do
      it "ignores empty, truncated, unknown and oversized markers" do
        {"", "1", "2\n", "1\nx"}.each do |marker|
          portable_configuration(marker)[0].should be_false
        end
      end
    end
  end

  describe "#build_shape_identity" do
    it "keeps an ordinary build distinct from a portable build" do
      portable_configuration(nil)[1].should_not eq(portable_configuration("1\n")[1])
    end

    context "at the boundary of incremental reuse" do
      it "includes the selected path policy" do
        portable_configuration("1\n")[1].should contain("|portable_paths=true")
      end
    end

    context "just past the boundary of incremental reuse" do
      it "leaves the marker out of an ordinary nonincremental build" do
        portable_configuration("1\n", incremental: false)[1].should_not contain("|portable_paths=")
      end
    end
  end
end

private def portable_debug_file(filename : String) : {String, String}
  result = semantic("1", inject_primitives: true)
  result.program.portable_cache_paths = true
  result.program.portable_project_root = "/project"
  visitor = Crystal::CodeGenVisitor.new(result.program, result.node, single_module: true, debug: Crystal::Debug::None)
  visitor.file_and_dir(filename)
end

describe Crystal::CodeGenVisitor do
  describe "#file_and_dir" do
    it "emits a project-relative debug directory" do
      portable_debug_file("/project/src/main.cr").should eq({"main.cr", "src"})
    end

    context "at the boundary of the project directory" do
      it "retains the current directory for a top-level source" do
        portable_debug_file("/project/main.cr").should eq({"main.cr", "."})
      end
    end

    context "just past the boundary of the project directory" do
      it "keeps the complete sibling directory" do
        portable_debug_file("/project2/main.cr").should_not eq({"main.cr", "."})
        portable_debug_file("/project2/main.cr").should eq({"main.cr", "/project2"})
      end
    end
  end
end

# Hold the AST constant while changing just the location carried by a cast.
private def prebuilt_walk(root : String, *, line : Int32 = 1, upcast : Bool = false, portable : Bool = true) : Crystal::IrSkip::Walk
  program = Crystal::Program.new
  program.portable_cache_paths = portable
  program.portable_project_root = root
  cast = Crystal::Cast.new(Crystal::NilLiteral.new, Crystal::Nop.new)
  cast.upcast = upcast
  cast.location = Crystal::Location.new("#{root}/model.cr", line, 1)
  walker = Crystal::IrSkip::KeyWalker.new(program, Crystal::IrSkip::TypeDescriptors.new(program), nil, false)
  walker.walk("narrow", Crystal::Def.new("narrow", body: cast), program.int32)
end

describe Crystal::IrSkip::KeyWalker do
  describe "#walk" do
    it "produces the same portable line key across app roots" do
      first = prebuilt_walk("/a")
      first.blocker.should be_nil
      first.line_key.should eq(prebuilt_walk("/b").line_key)
    end

    context "at the boundary of a source location" do
      it "keeps the same key for the same line" do
        prebuilt_walk("/a", line: 1).line_key.should eq(prebuilt_walk("/a").line_key)
      end
    end

    context "just past the boundary of a source location" do
      it "distinguishes the next line and ordinary absolute locations" do
        prebuilt_walk("/a", line: 2).line_key.should_not eq(prebuilt_walk("/a").line_key)
        prebuilt_walk("/a", portable: false).line_key.should_not eq(prebuilt_walk("/b", portable: false).line_key)
      end
    end
  end

  describe "#visit" do
    it "keeps the cast code key stable across a line-only edit" do
      prebuilt_walk("/a").code_key.should eq(prebuilt_walk("/a", line: 2).code_key)
    end

    context "at the boundary of a non-raising cast" do
      it "shares an upcast across roots" do
        prebuilt_walk("/a", upcast: true).code_key.should eq(prebuilt_walk("/b", upcast: true).code_key)
      end
    end

    context "just past the boundary of a non-raising cast" do
      it "keeps the runtime filename in the code key for a checked cast" do
        prebuilt_walk("/a").code_key.should_not eq(prebuilt_walk("/b").code_key)
      end
    end
  end
end

describe "Code gen: patching the lines of modules whose source only moved" do
  describe Crystal::LinePatch::LineMap do
    it "maps lines around an insertion and a deletion" do
      list_of_old = [1_u64, 2_u64, 3_u64, 4_u64, 5_u64]
      list_of_new = [1_u64, 9_u64, 9_u64, 2_u64, 3_u64, 5_u64]
      map = Crystal::LinePatch::LineMap.diff(list_of_old, list_of_new) || raise "no map"
      map.map?(1).should eq(1)
      map.map?(2).should eq(4)
      map.map?(3).should eq(5)
      map.map?(4).should be_nil
      map.map?(5).should eq(6)
      map.unmap?(2).should be_nil
      map.unmap?(6).should eq(5)
      map.map?(0).should eq(0)
    end
  end

  describe Crystal::LinePatch::Maps do
    describe "#changed?" do
      it "resolves a portable top-level file with and without DWARF's current directory" do
        old = {"./model.cr" => [1_u64, 2_u64]}
        current = {"./model.cr" => [3_u64, 1_u64, 2_u64]}
        maps = Crystal::LinePatch::Maps.compute(old, current)
        maps.changed?("model.cr").should be_false
        maps.runtime_paths = {"/recipient/model.cr" => "./model.cr"}
        {"model.cr", "./model.cr"}.each do |path|
          maps.changed?(path).should be_true
          line_map = maps.map_of?(path) || raise "missing portable line map"
          line_map.map?(2).should eq(3)
        end
        maps.changed?("other/model.cr").should be_false
        maps.changed?("unknown.cr").should be_false
        maps.map_of?("unknown.cr").should be_nil
      end

      context "at the boundary of a root filename" do
        it "matches the current directory only in portable mode" do
          maps = Crystal::LinePatch::Maps.new({"./a.cr" => nil} of String => Crystal::LinePatch::LineMap?)
          maps.runtime_paths = {} of String => String
          maps.changed?("a.cr").should be_true
        end
      end

      context "just past the boundary of a root filename" do
        it "does not collapse a subdirectory to a root file" do
          maps = Crystal::LinePatch::Maps.new({"./a.cr" => nil} of String => Crystal::LinePatch::LineMap?)
          maps.runtime_paths = {} of String => String
          maps.changed?("lib/a.cr").should be_false
        end
      end
    end

    describe "#each_message_path" do
      it "yields the original absolute path for ordinary builds" do
        maps = Crystal::LinePatch::Maps.compute({"/a.cr" => [1_u64]}, {"/a.cr" => [2_u64]})
        paths = [] of {String, String}
        maps.each_message_path { |path, key| paths << {path, key} }
        paths.should eq([{"/a.cr", "/a.cr"}])
      end

      context "at the boundary of the message lookup" do
        it "pairs the recipient with the portable key" do
          maps = Crystal::LinePatch::Maps.new
          maps.runtime_paths = {"/b/a.cr" => "./a.cr"}
          paths = [] of {String, String}
          maps.each_message_path { |path, key| paths << {path, key} }
          paths.should eq([{"/b/a.cr", "./a.cr"}])
        end
      end

      context "just past the boundary of the message lookup" do
        it "never substitutes a relative suffix for a missing runtime path" do
          maps = Crystal::LinePatch::Maps.compute({"./a.cr" => [1_u64]}, {"./a.cr" => [2_u64]})
          maps.runtime_paths = {} of String => String
          paths = [] of String
          maps.each_message_path { |path, _| paths << path }
          paths.should be_empty
        end
      end
    end
  end

  describe "#patch" do
    it "keeps recipient backtraces and cast locations after a prebuilt seed and a shifted macro call" do
      with_tempfile("prebuilt-line-patch") do |root|
        Dir.mkdir_p(root)
        parent = File.realpath(root)
        donor = LinePatchProgram.new(File.join(parent, "donor"))
        recipient = LinePatchProgram.new(File.join(parent, "recipient"))
        bundle = File.join(parent, "bundle")
        local = donor.cache_directory
        File.write(File.join(local, Crystal::PrebuiltCache::PORTABLE_PATHS_MARKER), "1\n")
        Dir.cd(donor.directory) { donor.build }
        link = Crystal::LinkRecord.read?(local) || raise "missing donor link"
        flags = File.read(File.join(local, "bc_flags.o0"))
        key = Crystal::PrebuiltCache::Key.new("test", "a" * 64, "b" * 64, "native", "c" * 64, "d" * 40, "21.1.8")
        cache = Crystal::PrebuiltCache.new(key, 1, flags, Crystal::PrebuiltCache::MODE_MULTI_MODULE, "bc_flags.o0")
        cache.export(local, bundle, link.list_of_object_names)
        pin = Crystal::PrebuiltCache.sha256(File.join(bundle, "manifest.json"))
        cache.seed(bundle, recipient.cache_directory, pin).should be > 0

        Dir.cd(recipient.directory) do
          macro_line = recipient.line_of("model.cr", "define_reader answer, 42")
          seeded, _ = recipient.build
          seeded.skipped_units.should be > 0
          recipient.output.should eq(EXPECTED_OUTPUT)
          expect_exact_backtrace(recipient)
          expect_macro_backtrace(recipient, donor, macro_line)
          recipient.error_output("cast").should_not contain(donor.directory)
          recipient.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n# Inserted.\n")
          shifted, _ = recipient.build
          patched?(shifted, "Model").should be_true
          shifted.shifted_functions.should be > 0
          recipient.output.should eq(EXPECTED_OUTPUT)
          expect_exact_backtrace(recipient)
          expect_macro_backtrace(recipient, donor, macro_line + 1)
        end
      end
    end

    context "at the boundary of encodable line numbers" do
      it "keeps the object of a module shifted down and patches its lines" do
        with_line_patch_program("line_patch_down") do |line_patch_program|
          line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n# Added one.\n# Added two.\n# Added three.\n")
          stats, _ = line_patch_program.build

          patched?(stats, "Model").should be_true
          regenerated?(stats, "Model").should be_false
          regenerated?(stats, "Bystander").should be_false
          stats.shifted_functions.should be > 0
          line_patch_program.output.should eq(EXPECTED_OUTPUT)
          expect_exact_backtrace(line_patch_program)
        end
      end
    end

    context "just past the boundary of encodable line numbers" do
      it "generates a module whose patch the patcher refuses" do
        with_line_patch_program("line_patch_refused_object") do |line_patch_program|
          # `Model` starts at line 250: ten more lines move its declarations past
          # 255, which `DW_FORM_data1` cannot hold.
          line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n" + "#\n" * 246)
          line_patch_program.build
          line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n" + "#\n" * 10)
          stats, _ = line_patch_program.build

          patched?(stats, "Model").should be_false
          regenerated?(stats, "Model").should be_true
          stats.patch_refusals_by_cause.keys.any?(&.includes?("DW_FORM_data1")).should be_true
          line_patch_program.output.should eq(EXPECTED_OUTPUT)
          expect_exact_backtrace(line_patch_program)
        end
      end
    end
  end

  it "keeps the object of a module shifted up and patches its lines" do
    with_line_patch_program("line_patch_up") do |line_patch_program|
      line_patch_program.edit("model.cr", "# Comment line two.\n# Comment line three.\n", "")
      stats, _ = line_patch_program.build

      patched?(stats, "Model").should be_true
      regenerated?(stats, "Model").should be_false
      line_patch_program.output.should eq(EXPECTED_OUTPUT)
      expect_exact_backtrace(line_patch_program)

      # And back down: the patched object is patched again.
      line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n# Comment line two.\n# Comment line three.\n")
      stats, _ = line_patch_program.build
      patched?(stats, "Model").should be_true
      line_patch_program.output.should eq(EXPECTED_OUTPUT)
      expect_exact_backtrace(line_patch_program)
    end
  end

  it "patches the lines of a block and a proc inside a shifted function, as a fresh build writes them" do
    with_line_patch_program("line_patch_block_proc") do |line_patch_program|
      # Lines move inside `total` too: between its block and its proc.
      line_patch_program.edit("model.cr", "    end\n    adder", "    end\n\n\n    adder")
      stats, compiler = line_patch_program.build(verify: true)

      patched?(stats, "Model").should be_true
      verification = compiler.last_line_patch_verification || raise "nothing was verified"
      verification[0].should be > 0
      verification[1].should be_empty
      line_patch_program.output.should eq(EXPECTED_OUTPUT)
    end
  end

  it "patches a method a macro made in a shifted region" do
    with_line_patch_program("line_patch_macro") do |line_patch_program|
      line_patch_program.edit("model.cr", "  define_reader answer, 42\n", "\n\n  define_reader answer, 42\n")
      stats, compiler = line_patch_program.build(verify: true)

      patched?(stats, "Model").should be_true
      verification = compiler.last_line_patch_verification || raise "nothing was verified"
      verification[1].should be_empty
      line_patch_program.output.should eq(EXPECTED_OUTPUT)
    end
  end

  it "patches an object built from parts, each with a line table of its own" do
    with_tempfile("line_patch_parts") do |directory|
      line_patch_program = LinePatchProgram.new(directory)
      line_patch_program.build(resident_modules: 1)
      line_patch_program.output.should eq(EXPECTED_OUTPUT)
      Dir.glob(File.join(line_patch_program.cache_directory, "M-odel*.part1.bc")).should_not be_empty

      # Sixty lines: every row of the parts after the first moves by more
      # than a special opcode holds, and the first part's table grows.
      line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n" + "#\n" * 60)
      stats, compiler = line_patch_program.build(verify: true, resident_modules: 1)

      patched?(stats, "Model").should be_true
      stats.patch_refusals_by_cause.should be_empty
      verification = compiler.last_line_patch_verification || raise "nothing was verified"
      verification[1].should be_empty
      line_patch_program.output.should eq(EXPECTED_OUTPUT)

      line_patch_program.edit("model.cr", "#\n" * 30, "")
      stats, _ = line_patch_program.build(resident_modules: 1)
      patched?(stats, "Model").should be_true
      expect_exact_backtrace(line_patch_program)
    end
  end

  it "generates a module whose positions are on an edited line" do
    with_line_patch_program("line_patch_refused_position") do |line_patch_program|
      # The same code, with another column on the edited line.
      line_patch_program.edit("model.cr", "    sum = @base\n", "    sum =   @base\n")
      stats, _ = line_patch_program.build

      patched?(stats, "Model").should be_false
      regenerated?(stats, "Model").should be_true
      stats.unshifted_functions_by_cause["a position on an edited line"]?.should_not be_nil
      line_patch_program.output.should eq(EXPECTED_OUTPUT)
    end
  end

  it "regenerates moved modules as before when line patching is off" do
    with_line_patch_program("line_patch_off") do |line_patch_program|
      line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n# Added.\n")
      stats, _ = line_patch_program.build(line_patch: false)

      patched?(stats, "Model").should be_false
      regenerated?(stats, "Model").should be_true
      line_patch_program.output.should eq(EXPECTED_OUTPUT)
    end
  end

  describe "the main module" do
    it "patches the main module's object when only lines of the top-level code moved" do
      with_line_patch_program("line_patch_main") do |line_patch_program|
        line_patch_program.edit("program.cr", "require \"./bystander\"\n", "require \"./bystander\"\n\n# Added one.\n# Added two.\n")
        stats, _ = line_patch_program.build

        stats.main_module_outcome.should eq("lines moved, cached object patched")
        line_patch_program.output.should eq(EXPECTED_OUTPUT)
        {% if flag?(:darwin) || flag?(:linux) %}
          line = line_patch_program.line_of("program.cr", "puts model.boom")
          line_patch_program.error_output("boom").should contain("program.cr:#{line}:")
        {% end %}

        # Unchanged since: the patched object is reused as it is.
        line_patch_program.edit("bystander.cr", "ARGV.size &+ 7", "ARGV.size &+ 7 ")
        stats, _ = line_patch_program.build
        stats.main_module_outcome.should be_nil
        line_patch_program.output.should eq(EXPECTED_OUTPUT)
      end
    end

    it "patches the main module's object as a fresh build writes it" do
      with_line_patch_program("line_patch_main_verify") do |line_patch_program|
        line_patch_program.edit("program.cr", "mode = ARGV[0]? || \"\"\n", "\n\nmode = ARGV[0]? || \"\"\n")
        stats, compiler = line_patch_program.build(verify: true)

        stats.main_module_outcome.to_s.should start_with("compiled for verification")
        verification = compiler.last_line_patch_verification || raise "nothing was verified"
        verification[1].should be_empty
        line_patch_program.output.should eq(EXPECTED_OUTPUT)
      end
    end

    it "keeps the main module's object when an edit elsewhere adds types" do
      with_line_patch_program("line_patch_main_new_type") do |line_patch_program|
        # A new class, and a tuple type the program had not used: new type
        # ids, a new entry of `~metaclass` and of the class name map, all of
        # them in the type tables module.
        line_patch_program.edit("bystander.cr", "class Bystander\n",
          "class Badge\n  def initialize(@n : Int32)\n  end\n\n  def n\n    @n\n  end\nend\n\nclass Bystander\n")
        line_patch_program.edit("bystander.cr", "ARGV.size &+ 7",
          "Badge.new(ARGV.size).n &+ {ARGV.size, 'b', 2.5_f32}[0] &+ 7")
        stats, _ = line_patch_program.build

        stats.main_module_outcome.should be_nil
        line_patch_program.output.should eq(EXPECTED_OUTPUT)
      end
    end

    it "compiles the main module when a position of its code is on an edited line" do
      with_line_patch_program("line_patch_main_edited") do |line_patch_program|
        line_patch_program.edit("program.cr", "puts Bystander.new.answer", "\nputs Bystander.new.answer &+ 1")
        stats, _ = line_patch_program.build

        stats.main_module_outcome.to_s.should start_with("compiled: a position on an edited line")
        line_patch_program.output.should eq("6\n42\n3\n0\n8\n")
      end
    end
  end

  describe "verification" do
    it "passes when the patched objects match the fresh ones" do
      with_line_patch_program("line_patch_verify") do |line_patch_program|
        line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n# Added.\n")
        stats, compiler = line_patch_program.build(verify: true)

        stats.skipped_units.should eq(0)
        verification = compiler.last_line_patch_verification || raise "nothing was verified"
        verification[0].should be > 0
        verification[1].should be_empty
        line_patch_program.output.should eq(EXPECTED_OUTPUT)
      end
    end

    it "fails the build when a patched object differs from the fresh one" do
      with_line_patch_program("line_patch_verify_failure") do |line_patch_program|
        # The cached object of `Model` gets other machine code, behind a
        # record that still describes it: what a patch from a wrong object
        # looks like.
        cache_directory = line_patch_program.cache_directory
        object_filename = Dir.glob(File.join(cache_directory, "M-odel*.o")).first
        record_filename = object_filename.rchop(".o") + ".hash"
        record = Crystal::CachedObjectRecord.read?(record_filename) || raise "no record"
        manifest = Crystal::IrSkip::Manifest.load?(cache_directory, nil) || raise "no manifest"
        bytes = File.read(object_filename).to_slice.dup
        text = Crystal::LinePatch::ObjectFile.parse(bytes).section?(Crystal::LinePatch::SectionKind::Text) || raise "no code"
        bytes[text.file_offset] = bytes[text.file_offset] ^ 0xff_u8
        File.write(object_filename, bytes)
        Crystal::CachedObjectRecord.write(record_filename, manifest.units_by_name["Model"].list_of_part_hashes, [object_filename])
        record.module_hash.should_not be_empty

        line_patch_program.edit("model.cr", "# Comment line one.\n", "# Comment line one.\n# Added.\n")
        error = expect_raises(Crystal::CompilerError, "Line patch verification failed") do
          line_patch_program.build(verify: true)
        end
        error.message.to_s.should contain("Model: the machine code differs")
      end
    end
  end
end
