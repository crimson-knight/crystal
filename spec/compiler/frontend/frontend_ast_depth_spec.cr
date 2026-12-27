require "../spec_helper"

private def unlocated_chain(operators : UInt8) : Crystal::ASTNode
  node : Crystal::ASTNode = Crystal::BoolLiteral.new(true)
  operators.times { node = Crystal::And.new(node, Crystal::BoolLiteral.new(true)) }
  node
end

describe Crystal::FrontendAstDepth do
  describe ".check" do
    it "checks a single syntax node" do
      Crystal::FrontendAstDepth.check(Crystal::Nop.new, "empty.cr").should be_nil
    end

    it "counts declared paths even when the generic visitor walks only their bodies" do
      declared = Crystal::Path.new("HeldName")
      declared.location = Crystal::Location.new("declaration.cr", 4, 7)
      list_of_declarations = [
        Crystal::ClassDef.new(declared),
        Crystal::ModuleDef.new(declared),
        Crystal::AnnotationDef.new(declared),
        Crystal::LibDef.new(declared),
        Crystal::EnumDef.new(declared),
        Crystal::Alias.new(declared, Crystal::Nop.new),
      ] of Crystal::ASTNode
      list_of_declarations.each do |declaration|
        edge = declaration
        126_u8.times { edge = Crystal::Expressions.new([edge] of Crystal::ASTNode) }
        Crystal::FrontendAstDepth.check(edge, "entry.cr").should be_nil
        excessive = Crystal::Expressions.new([edge] of Crystal::ASTNode)
        error = expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds 128)") do
          Crystal::FrontendAstDepth.check(excessive, "entry.cr")
        end
        error.filename.should eq("declaration.cr")
        error.line_number.should eq(4)
        error.column_number.should eq(7)
        Crystal::FrontendAstDepth.check(edge, "entry.cr").should be_nil
      end
    end

    context "at the boundary of the nesting limit" do
      it "checks two complete branches without carrying the first child's depth" do
        branches = [unlocated_chain(126_u8), unlocated_chain(126_u8)] of Crystal::ASTNode
        Crystal::FrontendAstDepth.check(Crystal::Expressions.new(branches), "wide.cr").should be_nil
        Crystal::FrontendAstDepth.check(unlocated_chain(127_u8), "edge.cr").should be_nil
      end
    end

    context "just past the boundary of 128 nodes" do
      it "uses the fallback filename when the offending child lacks a location" do
        error = expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds 128)") do
          Crystal::FrontendAstDepth.check(unlocated_chain(128_u8), "fallback.cr")
        end
        error.filename.should eq("fallback.cr")
        error.line_number.should eq(1)
        error.column_number.should eq(1)
        Crystal::FrontendAstDepth.check(unlocated_chain(127_u8), "recovered.cr").should be_nil
      end

      it "bounds a deep, iteratively parsed chain and retains its own source" do
        parsed = parse("\n" + "true && " * 4096 + "true", filename: "original.cr")
        error = expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds 128)") do
          Crystal::FrontendAstDepth.check(parsed, "fallback.cr")
        end
        error.filename.should eq("original.cr")
        error.line_number.should eq(2)
        error.column_number.should be > 1
      end
    end
  end
end

describe Crystal::SemanticVisitor do
  describe "#visit" do
    it "leaves ordinary native syntax above the frontend limit unchanged" do
      with_tempfile("main.cr", "dep.cr") do |entry, dep|
        File.write(dep, "true && " * 128 + "true\n")
        program = Crystal::Program.new
        program.enforce_frontend_input_limits?.should be_false
        node = parse(%(require "./dep"), filename: entry)
        program.semantic(program.normalize(node))
        program.requires.includes?(dep).should be_true
      end
    end

    context "at the boundary of a fresh frontend read" do
      it "keeps the native parser cache empty while checking valid current bytes" do
        with_tempfile("main.cr", "dep.cr") do |entry, dep|
          File.write(dep, "true && " * 127 + "true\n")
          program = Crystal::Program.new
          compiler = create_spec_compiler
          compiler.incremental = true
          program.compiler = compiler
          program.enforce_frontend_input_limits = true
          compiler.parse_cache.size.should eq(0)
          node = parse(%(require "./dep"), filename: entry)
          program.semantic(program.normalize(node))
          program.requires.includes?(dep).should be_true
          compiler.parse_cache.size.should eq(0)
        end
      end
    end

    context "just past the boundary of an accepted cached source" do
      it "reports the changed file before using an older pre-parsed tree" do
        with_tempfile("main.cr", "dep.cr") do |entry, dep|
          program = Crystal::Program.new
          program.enforce_frontend_input_limits = true
          stale = parse("true", filename: dep)
          program.pre_parsed_files = {dep => stale} of String => Crystal::ASTNode
          File.write(dep, "\xff")
          node = parse(%(require "./dep"), filename: entry)
          error = expect_raises(Crystal::TypeException, "while requiring") do
            program.semantic(program.normalize(node))
          end
          cause = error.inner
          cause.should be_a(Crystal::SyntaxException)
          cause.try(&.message).should eq("malformed UTF-8 source")
          cause.try(&.true_filename).should eq(dep)
        end
      end
    end
  end
end

describe Crystal::Compiler do
  describe "#parse" do
    it "keeps the original native limit when the embedding caller leaves checking off" do
      with_tempfile("main.cr", "out") do |entry, output|
        compiler = create_spec_compiler
        compiler.no_codegen = true
        compiler.prelude = "empty"
        source = Crystal::Compiler::Source.new(entry, "true && " * 128 + "true")
        compiler.compile(source, output).program.enforce_frontend_input_limits?.should be_false
      end
    end

    it "keeps unchecked prefetch out of a bounded incremental compile" do
      with_tempfile("main.cr", "dependency.cr", "out") do |entry, dependency, output|
        File.write(dependency, "true\n")
        File.write(entry, %(require "./dependency"\n))
        compiler = create_spec_compiler
        compiler.incremental = true
        compiler.no_codegen = true
        compiler.prelude = "empty"
        source = Crystal::Compiler::Source.new(entry, File.read(entry))
        result = compiler.compile_configure_program(source, output) { |program| program.enforce_frontend_input_limits = true }
        result.program.requires.includes?(dependency).should be_true
        result.program.pre_parsed_files.should be_nil
        compiler.parse_cache.size.should eq(0)
      end
    end

    context "at the boundary of a configured entry" do
      it "checks each root before adding the prelude and the other entries" do
        with_tempfile("main.cr", "second.cr", "out") do |entry, second, output|
          compiler = create_spec_compiler
          compiler.no_codegen = true
          compiler.prelude = "empty"
          sources = [Crystal::Compiler::Source.new(entry, ""), Crystal::Compiler::Source.new(second, "true && " * 127 + "true")]
          result = compiler.compile_configure_program(sources, output) { |program| program.enforce_frontend_input_limits = true }
          result.program.requires.includes?(entry).should be_true
          result.program.requires.includes?(second).should be_true
        end
      end
    end

    context "just past the boundary of a configured entry" do
      it "rejects the second root before normalization and recovers after its depth changes" do
        with_tempfile("main.cr", "second.cr", "out") do |entry, second, output|
          compiler = create_spec_compiler
          compiler.no_codegen = true
          compiler.prelude = "empty"
          sources = [Crystal::Compiler::Source.new(entry, "true"), Crystal::Compiler::Source.new(second, "true && " * 128 + "true")]
          error = expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds 128)") do
            compiler.compile_configure_program(sources, output) { |program| program.enforce_frontend_input_limits = true }
          end
          error.filename.should eq(second)
          error.line_number.should eq(1)
          sources[1] = Crystal::Compiler::Source.new(second, "false")
          result = compiler.compile_configure_program(sources, output) { |program| program.enforce_frontend_input_limits = true }
          result.program.requires.includes?(second).should be_true
        end
      end

      it "rejects malformed embedded bytes in a comment and accepts the repaired source" do
        with_tempfile("main.cr", "out") do |entry, output|
          compiler = create_spec_compiler
          compiler.no_codegen = true
          compiler.prelude = "empty"
          malformed = Crystal::Compiler::Source.new(entry, "# \xff\ntrue")
          error = expect_raises(Crystal::SyntaxException, "malformed UTF-8 source") do
            compiler.compile_configure_program(malformed, output) { |program| program.enforce_frontend_input_limits = true }
          end
          error.filename.should eq(entry)
          error.line_number.should eq(1)
          error.column_number.should eq(1)
          repaired = Crystal::Compiler::Source.new(entry, "# π\ntrue")
          result = compiler.compile_configure_program(repaired, output) { |program| program.enforce_frontend_input_limits = true }
          result.program.requires.includes?(entry).should be_true
        end
      end
    end
  end
end

describe Crystal::FrontendAstDepth do
  describe ".parse" do
    it "parses a native source exactly once when the host leaves checking off" do
      root = unlocated_chain(128_u8)
      count = 0_u8
      parsed = Crystal::FrontendAstDepth.parse("true", "native.cr", enforces_limits: false) do
        count += 1_u8
        root
      end
      parsed.should be(root)
      count.should eq(1_u8)
    end

    context "at the boundary of a checked root" do
      it "accepts empty input and a full root before adding the prelude" do
        empty = Crystal::Nop.new
        Crystal::FrontendAstDepth.parse("", "empty.cr", enforces_limits: true) { empty }.should be(empty)
        root = unlocated_chain(127_u8)
        Crystal::FrontendAstDepth.parse("true", "edge.cr", enforces_limits: true) { root }.should be(root)
      end
    end

    context "just past the boundary of a checked root" do
      it "checks source bytes before calling the parser and depth before returning its result" do
        count = 0_u8
        invalid = expect_raises(Crystal::SyntaxException, "malformed UTF-8 source") do
          Crystal::FrontendAstDepth.parse("\xff", "bad.cr", enforces_limits: true) do
            count += 1_u8
            Crystal::Nop.new
          end
        end
        count.should eq(0_u8)
        invalid.filename.should eq("bad.cr")
        deep = expect_raises(Crystal::SyntaxException, "syntax nesting too deep (exceeds 128)") do
          Crystal::FrontendAstDepth.parse("true", "deep.cr", enforces_limits: true) do
            count += 1_u8
            unlocated_chain(128_u8)
          end
        end
        count.should eq(1_u8)
        deep.filename.should eq("deep.cr")
        root = Crystal::Nop.new
        Crystal::FrontendAstDepth.parse("", "fixed.cr", enforces_limits: true) { root }.should be(root)
      end
    end
  end
end
