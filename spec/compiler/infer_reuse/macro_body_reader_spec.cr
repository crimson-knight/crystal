# crystal: strict
require "../../spec_helper"

private def physical_method(name : String) : Crystal::Def
  parse("def #{name}; 7; end", filename: "body.cr").as(Crystal::Def)
end

private def assert_editor_consumer(program : Crystal::Program, consumer : Crystal::InferReuse::SourceRecord, rule : String) : Nil
  Fiber.current.crystal_macro_body_reads.should be(consumer), rule
  consumer.blocked_reason.should be_nil, rule
  consumer.list_of_def_body_reads.map(&.name).should eq(["before"]), rule
  program.@host_compiler.should be_nil
  program.compiled_macros_cache.should be_empty
  Crystal::VirtualFile.current_program_files.should be(program.virtual_files)
end

describe Crystal::Def do
  describe "#body" do
    it "records an actual body read and leaves its identity intact" do
      declaration = physical_method("observed")
      record = Crystal::InferReuse::SourceRecord.new
      body = declaration.body
      record.list_of_def_body_reads.should be_empty
      Crystal::InferReuse.with_macro_body_reads(record) do
        declaration.name.should eq("observed")
        record.list_of_def_body_reads.should be_empty
        declaration.body.should be(body)
        record.list_of_def_body_reads.map(&.name).should eq(["observed"])
        declaration.body.should be(body)
      end
      record.list_of_def_body_reads.size.should eq(1_u8)
      record.blocked_reason.should be_nil
    end

    context "at the boundary of a deferred read" do
      it "records the physical source for a later reader of a cached listing" do
        producer = Crystal::InferReuse::SourceRecord.new
        consumer = Crystal::InferReuse::SourceRecord.new
        declaration = physical_method("deferred")
        view = declaration.for_macro_listing(producer)
        view.location = nil
        view.end_location = nil
        producer.list_of_def_body_reads.should be_empty
        view.body.should be(declaration.body)
        view.lazy_body?.should be_false
        producer.list_of_def_body_reads.map(&.name).should eq(["deferred"])
        consumer.list_of_def_body_reads.should be_empty
        Crystal::InferReuse.with_macro_body_reads(consumer) { view.body }
        consumer.blocked_reason.should be_nil
        consumer.list_of_def_body_reads.map(&.name).should eq(["deferred"])
        consumer.list_of_def_body_reads.should eq(producer.list_of_def_body_reads)
      end

      it "records both consumers on the first access in another evaluation" do
        producer = Crystal::InferReuse::SourceRecord.new
        consumer = Crystal::InferReuse::SourceRecord.new
        declaration = physical_method("shared")
        view = declaration.for_macro_listing(producer)
        view.lazy_body?.should be_true
        Crystal::InferReuse.with_macro_body_reads(consumer) { view.body }
        view.lazy_body?.should be_false
        producer.list_of_def_body_reads.map(&.name).should eq(["shared"])
        consumer.list_of_def_body_reads.should eq(producer.list_of_def_body_reads)
      end
    end

    context "just past the boundary of a physical source" do
      it "refuses a missing span only when the body is read" do
        declaration = Crystal::Def.new("absent")
        record = Crystal::InferReuse::SourceRecord.new
        Crystal::InferReuse.with_macro_body_reads(record) do
          declaration.name.should eq("absent")
          record.blocked_reason.should be_nil
          declaration.body
        end
        record.list_of_def_body_reads.should be_empty
        record.blocked_reason.should eq("a macro read the body of method 'absent', which has no source lines (`body` at )")
      end
    end
  end

  describe "#body_independent_of_hooks?" do
    it "accepts the original declaration with no hook" do
      physical_method("plain").body_independent_of_hooks?.should be_true
    end

    context "at the boundary of the first hook" do
      it "refuses the declaration as soon as an empty expansion runs" do
        method = physical_method("once")
        method.hook_expansions.should be_nil
        method.body_independent_of_hooks?.should be_true
        method.add_hook_expansion(Crystal::Nop.new)
        method.body_independent_of_hooks?.should be_false
      end
    end

    context "just past the boundary of the last retained expansion" do
      it "still refuses a method after its expansion list is emptied" do
        method = physical_method("cleared")
        method.add_hook_expansion(Crystal::Nop.new)
        list = method.hook_expansions || fail "missing expansion"
        list.size.should eq(1_u8)
        list.clear
        method.hook_expansions.should be(list)
        method.body_independent_of_hooks?.should be_false
      end
    end
  end
end

describe Crystal::InferReuse do
  describe ".with_macro_body_reads" do
    it "restores the two outer reads across failed, cold and cached helper compiles" do
      with_tempdir("macro-body-helper") do
        accepted = physical_method("before")
        following = physical_method("after")
        consumer = Crystal::InferReuse::SourceRecord.new
        tool = File.join(Dir.current, "number.cr")
        program = Crystal::Program.new
        program.compiler = Crystal::Compiler.new
        File.write(tool, "MissingNestedNumber\n")
        Crystal::InferReuse.with_macro_body_reads(consumer) do
          accepted.body
          expect_raises(Crystal::TypeException, "undefined constant MissingNestedNumber") do
            program.macro_compile(tool)
          end
          Fiber.current.crystal_macro_body_reads.should be(consumer)
          consumer.blocked_reason.should be_nil
          consumer.list_of_def_body_reads.map(&.name).should eq(["before"])

          File.write(tool, "puts 7\n")
          {false, true}.each do |warm|
            program.macro_compile(tool).reused.should eq(warm)
            Fiber.current.crystal_macro_body_reads.should be(consumer)
            consumer.blocked_reason.should be_nil
            consumer.list_of_def_body_reads.map(&.name).should eq(["before"])
          end
          following.body
        end
        consumer.list_of_def_body_reads.map(&.name).should eq(["before", "after"])
        Fiber.current.crystal_macro_body_reads.should be_nil
      end
    end

    cases = File.read(File.join(__DIR__, "macro_body_cases.tsv")).lines
    editor_cases = cases.select(&.starts_with?("frontend\t"))
    editor_cases.each do |line|
      _, rule, event, source = line.split('\t')
      it rule do
        with_tempdir("frontend-body-reader") do
          tool = File.join(Dir.current, "number.cr")
          consumer = Crystal::InferReuse::SourceRecord.new
          program = Crystal::Program.new
          compiler = create_spec_compiler
          compiler.n_threads = 2
          program.compiler = compiler
          program.frontend_check = true
          program.enforce_frontend_input_limits = true
          program.infer_reuse_record = consumer
          before = physical_method("before")
          after = physical_method("after")
          previous = Fiber.current.crystal_macro_body_reads
          previous_files = Crystal::VirtualFile.current_program_files
          begin
            Crystal::VirtualFile.current_program_files = program.virtual_files
            Crystal::InferReuse.with_macro_body_reads(consumer) do
              before.body
              consumer.list_of_def_body_reads.map(&.name).should eq(["before"])
              File.write(tool, source) unless event == "missing"
              case event
              when "success"
                program.macro_run(tool, [] of String).stdout.should eq("7\n")
              when "failure"
                expect_raises(Crystal::TypeException, "undefined constant MissingFrontendNumber") do
                  program.macro_run(tool, [] of String)
                end
              when "missing"
                expect_raises(File::NotFoundError) { program.macro_run(tool, [] of String) }
              else
                fail "Unknown editor helper case: #{event}"
              end
              assert_editor_consumer(program, consumer, rule)

              File.write(tool, "puts 8\n")
              program.macro_run(tool, [] of String).stdout.should eq("8\n")
              assert_editor_consumer(program, consumer, rule)
              after.body
            end
            consumer.list_of_def_body_reads.map(&.name).should eq(["before", "after"])
            Fiber.current.crystal_macro_body_reads.should be(previous)
          ensure
            Crystal::VirtualFile.current_program_files = previous_files
          end
        end
      end
    end

    # This third route calls the host's result-free build API directly. It
    # knows nothing about the native and editor helper implementations.
    synthetic_cases = cases.select(&.starts_with?("synthetic\t"))
    synthetic_cases.each do |line|
      _, rule, lifetime, source = line.split('\t')
      it "#{rule} with a #{lifetime} cache" do
        with_tempdir("third-helper") do
          caller = Crystal::Program.new
          caller.compiler = create_spec_compiler
          host = caller.host_compiler
          host.straight_through = lifetime == "temporary"
          helper = Crystal::Compiler::Source.new(File.join(Dir.current, "helper.cr"), source)
          output = File.join(Dir.current, "helper")
          consumer = Crystal::InferReuse::SourceRecord.new
          previous = Fiber.current.crystal_macro_body_reads
          previous_files = Crystal::VirtualFile.current_program_files
          before = physical_method("before")
          after = physical_method("after")
          begin
            Crystal::InferReuse.with_macro_body_reads(consumer) do
              before.body
              consumer.list_of_def_body_reads.map(&.name).should eq(["before"])
              host.build(helper, output)
              Process.capture(output).should eq("9\n")
              Fiber.current.crystal_macro_body_reads.should be(consumer), rule
              consumer.blocked_reason.should be_nil, rule
              consumer.list_of_def_body_reads.map(&.name).should eq(["before"]), rule
              after.body
            end
            consumer.list_of_def_body_reads.map(&.name).should eq(["before", "after"])
            Fiber.current.crystal_macro_body_reads.should be(previous)
          ensure
            Crystal::VirtualFile.current_program_files = previous_files
          end
        end
      end
    end

    it "restores the surrounding consumer after a nested call and a disabled evaluation" do
      parent = Crystal::InferReuse::SourceRecord.new
      child = Crystal::InferReuse::SourceRecord.new
      first = physical_method("before")
      last = physical_method("after")
      nested = physical_method("nested")
      ignored = physical_method("ignored")
      answer = Crystal::InferReuse.with_macro_body_reads(parent) do
        first.body
        Crystal::InferReuse.with_macro_body_reads(child) do
          Crystal::InferReuse.with_macro_body_reads(nil) { ignored.body }
          child.list_of_def_body_reads.should be_empty
          nested.body
        end
        parent.list_of_def_body_reads.map(&.name).should eq(["before"])
        last.body
      end
      answer.should be(last.body)
      ignored.body
      parent.list_of_def_body_reads.map(&.name).should eq(["before", "after"])
      child.list_of_def_body_reads.map(&.name).should eq(["nested"])
      Fiber.current.crystal_macro_body_reads.should be_nil
    end

    context "at the boundary of a fiber switch" do
      it "keeps two active evaluations separate until they both return" do
        parent = Crystal::InferReuse::SourceRecord.new
        child = Crystal::InferReuse::SourceRecord.new
        left = physical_method("left")
        right = physical_method("right")
        other = physical_method("other")
        ready = Channel(Nil).new
        resume = Channel(Nil).new
        done = Channel(Nil).new
        Crystal::InferReuse.with_macro_body_reads(parent) do
          spawn do
            other.body
            Crystal::InferReuse.with_macro_body_reads(child) do
              ready.send(nil)
              resume.receive
              right.body
            end
            done.send(nil)
          end
          ready.receive
          left.body
          resume.send(nil)
          done.receive
          Fiber.current.crystal_macro_body_reads.should be(parent)
        end
        parent.list_of_def_body_reads.map(&.name).should eq(["left"])
        child.list_of_def_body_reads.map(&.name).should eq(["right"])
      end
    end

    context "just past the boundary of a successful expansion" do
      it "restores the consumer when a macro raises and keeps the original exception" do
        parent = Crystal::InferReuse::SourceRecord.new
        child = Crystal::InferReuse::SourceRecord.new
        original = Exception.new("macro error")
        Crystal::InferReuse.with_macro_body_reads(parent) do
          error = expect_raises(Exception, "macro error") do
            Crystal::InferReuse.with_macro_body_reads(child) { raise original }
          end
          error.should be(original)
          Fiber.current.crystal_macro_body_reads.should be(parent)
        end
        Fiber.current.crystal_macro_body_reads.should be_nil
      end
    end
  end
end
