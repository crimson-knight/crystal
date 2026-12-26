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
