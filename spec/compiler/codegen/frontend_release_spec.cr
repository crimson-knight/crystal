require "../../spec_helper"

# The WASI compiler runs in its own process in Fork CI. These controls keep
# the native caller and its incremental cache covered in the compiler suite.
describe Crystal::Compiler do
  describe "#compile_configure_program" do
    it "runs the configured native program and refreshes its cached source on replacement" do
      with_tempfile("frontend-host-control") do |dir|
        Dir.mkdir_p(dir)
        path = File.join(dir, "main.cr")
        binary = File.join(dir, "app")
        compiler = create_spec_compiler
        compiler.incremental = true
        compiler.n_threads = 2
        {"first", "second"}.each do |text|
          File.write(path, "puts #{text.to_json}\n")
          source = Crystal::Compiler::Source.new(path, File.read(path))
          compiler.compile_configure_program(source, binary) do |program|
            program.has_flag?("frontend_no_fibers").should be_false
          end
          Process.capture(binary).should eq("#{text}\n")
        end
      end
    end

    context "at the boundary of a two-part release" do
      it "retains native partitioning even when the frontend flags are absent" do
        with_tempfile("frontend-native-parts") do |dir|
          Dir.mkdir_p(dir)
          path = File.join(dir, "main.cr")
          binary = File.join(dir, "app")
          File.write(path, "puts 42\n")
          compiler = create_spec_compiler
          compiler.release!
          compiler.n_threads = 2
          compiler.release_units = 2
          compiler.compile_configure_program(Crystal::Compiler::Source.new(path, File.read(path)), binary) do |program|
            program.has_flag?("release").should be_true
          end
          Process.capture(binary).should eq("42\n")
          cache = Crystal::CacheDir.instance.directory_for(path)
          objects = Dir.children(cache).select(&.ends_with?(".o"))
          {% if LibLLVM::IS_LT_170 || !(flag?(:darwin) || (flag?(:linux) && !flag?(:android))) %}
            objects.size.should eq(1)
          {% else %}
            {% unless flag?(:without_mt) %}
              unless LLVM.multithreaded?
                objects.size.should eq(1)
                next
              end
            {% end %}
            objects.select(&.matches?(/\.p[01]of2\.o$/)).size.should eq(2)
          {% end %}
        end
      end
    end

    context "just past the boundary of a valid source" do
      it "rejects a malformed edit before publishing an executable" do
        with_tempfile("frontend-invalid-host") do |dir|
          Dir.mkdir_p(dir)
          binary = File.join(dir, "bad")
          source = Crystal::Compiler::Source.new(File.join(dir, "main.cr"), ")\n")
          compiler = create_spec_compiler
          expect_raises(Crystal::SyntaxException, "unexpected token") do
            compiler.compile_configure_program(source, binary) { }
          end
          File.exists?(binary).should be_false
        end
      end
    end
  end
end
