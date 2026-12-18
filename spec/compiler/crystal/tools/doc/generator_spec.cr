require "../../../spec_helper"

private ANNOTATION_COLORS = {"Deprecated" => "red", "Experimental" => "lime"}

describe Doc::Generator do
  describe "#must_include_toplevel?" do
    it "returns false if program has nothing" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      generator.must_include_toplevel?(doc_type).should be_false
    end

    it "returns true if program has constant" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      constant = Const.new program, program, "Foo", 1.int32
      constant.add_location Location.new "foo", 1, 1
      program.types[constant.name] = constant

      generator.must_include_toplevel?(doc_type).should be_true
    end

    it "returns false if program has constant which is defined in other place" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      constant = Const.new program, program, "Foo", 1.int32
      constant.add_location Location.new "bar", 1, 1
      program.types[constant.name] = constant

      generator.must_include_toplevel?(doc_type).should be_false
    end

    it "returns true if program has macro" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      a_macro = Macro.new "foo"
      a_macro.location = Location.new "foo", 1, 1
      program.add_macro a_macro

      generator.must_include_toplevel?(doc_type).should be_true
    end

    it "returns false if program has macro which is defined in other place" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      a_macro = Macro.new "foo"
      a_macro.location = Location.new "bar", 1, 1
      program.add_macro a_macro

      generator.must_include_toplevel?(doc_type).should be_false
    end

    it "returns true if program has method" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      a_def = Def.new "foo"
      a_def.location = Location.new "foo", 1, 1
      program.add_def a_def

      generator.must_include_toplevel?(doc_type).should be_true
    end

    it "returns false if program has method which is defined in other place" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      a_def = Def.new "foo"
      a_def.location = Location.new "bar", 1, 1
      program.add_def a_def

      generator.must_include_toplevel?(doc_type).should be_false
    end
  end

  describe "#collect_constants" do
    it "returns empty array when constants are private" do
      program = Program.new
      generator = Doc::Generator.new program, ["foo"]
      doc_type = Doc::Type.new generator, program

      constant = Const.new program, program, "Foo", 1.int32
      constant.private = true
      constant.add_location Location.new "foo", 1, 1
      program.types[constant.name] = constant

      generator.collect_constants(doc_type).should be_empty
    end
  end

  describe "#formatted_summary" do
    ANNOTATION_COLORS.each do |ann, color|
      describe "with a #{ann} annotation, and no docs" do
        it "should generate just the #{ann} tag" do
          program = Program.new
          generator = Doc::Generator.new program, ["."]
          doc_type = Doc::Type.new generator, program

          a_def = Def.new "foo"
          a_def.add_annotation(program.types[ann].as(Crystal::AnnotationType), Annotation.new(Crystal::Path.new(ann), ["lorem ipsum".string] of ASTNode))
          doc_method = Doc::Method.new generator, doc_type, a_def, false
          doc_method.formatted_summary.should eq %(<p><span class="flag #{color}">#{ann.upcase}</span>  lorem ipsum</p>)
        end
      end

      describe "with a #{ann} annotation, and docs" do
        it "should generate both the docs and #{ann} tag" do
          program = Program.new
          generator = Doc::Generator.new program, ["."]
          doc_type = Doc::Type.new generator, program

          a_def = Def.new "foo"
          a_def.doc = "Some Method"
          a_def.add_annotation(program.types[ann].as(Crystal::AnnotationType), Annotation.new(Crystal::Path.new(ann), ["lorem ipsum".string] of ASTNode))
          doc_method = Doc::Method.new generator, doc_type, a_def, false
          doc_method.formatted_summary.should eq %(<p>Some Method</p>\n<p><span class="flag #{color}">#{ann.upcase}</span>  lorem ipsum</p>)
        end
      end
    end

    describe "with no annotation, and no docs" do
      it "should generate nothing" do
        program = Program.new
        generator = Doc::Generator.new program, ["."]
        doc_type = Doc::Type.new generator, program

        a_def = Def.new "foo"
        doc_method = Doc::Method.new generator, doc_type, a_def, false
        doc_method.formatted_summary.should be_nil
      end
    end

    it "should generate the first sentence" do
      program = Program.new
      generator = Doc::Generator.new program, ["."]
      doc_type = Doc::Type.new generator, program

      a_def = Def.new "foo"
      a_def.doc = "Some Method.  Longer description"
      doc_method = Doc::Method.new generator, doc_type, a_def, false
      doc_method.formatted_summary.should eq %(<p>Some Method.</p>)
    end

    it "should generate the first line" do
      program = Program.new
      generator = Doc::Generator.new program, ["."]
      doc_type = Doc::Type.new generator, program

      a_def = Def.new "foo"
      a_def.doc = "Some Method\n\nMore Data"
      doc_method = Doc::Method.new generator, doc_type, a_def, false
      doc_method.formatted_summary.should eq %(<p>Some Method</p>)
    end

    it "should exclude whitespace before the summary line" do
      program = Program.new
      generator = Doc::Generator.new program, ["."]
      doc_type = Doc::Type.new generator, program

      a_def = Def.new "foo"
      a_def.doc = " \n\nSome Method\n\nMore Data"
      doc_method = Doc::Method.new generator, doc_type, a_def, false
      doc_method.formatted_summary.should eq %(<p>Some Method</p>)
    end
  end

  describe "#formatted_doc" do
    it "keeps the space before the parameter name in a sanitized annotation heading" do
      program = semantic(<<-CRYSTAL, wants_doc: true).program
        # Sends a message.
        def send_message(@[Deprecated("pass the recipient to the constructor")] recipient : String = "")
        end
        CRYSTAL
      generator = Doc::Generator.new(program, ["."])
      a_def = program.lookup_defs("send_message").first
      html = Doc::Method.new(generator, generator.program_type, a_def, false).formatted_doc || fail "expected docs"
      html.should contain(%(DEPRECATED parameter <code>recipient</code></span>))
      html.should_not contain("parameter<code>")
      summary = Doc::Method.new(generator, generator.program_type, a_def, false).formatted_summary || fail "expected a summary"
      summary.should contain(%(DEPRECATED parameter <code>recipient</code></span>))
    end

    ANNOTATION_COLORS.each do |ann, color|
      describe "with a #{ann} annotation, and no docs" do
        it "should generate just the #{ann} tag" do
          program = Program.new
          generator = Doc::Generator.new program, ["."]
          doc_type = Doc::Type.new generator, program

          a_def = Def.new "foo"
          a_def.add_annotation(program.types[ann].as(Crystal::AnnotationType), Annotation.new(Crystal::Path.new(ann), ["lorem ipsum".string] of ASTNode))
          doc_method = Doc::Method.new generator, doc_type, a_def, false
          doc_method.formatted_doc.should eq %(<p><span class="flag #{color}">#{ann.upcase}</span>  lorem ipsum</p>)
        end
      end

      describe "with a #{ann} annotation, and docs" do
        it "should generate both the docs and #{ann} tag" do
          program = Program.new
          generator = Doc::Generator.new program, ["."]
          doc_type = Doc::Type.new generator, program

          a_def = Def.new "foo"
          a_def.doc = "Some Method"
          a_def.add_annotation(program.types[ann].as(Crystal::AnnotationType), Annotation.new(Crystal::Path.new(ann), ["lorem ipsum".string] of ASTNode))
          doc_method = Doc::Method.new generator, doc_type, a_def, false
          doc_method.formatted_doc.should eq %(<p>Some Method</p>\n<p><span class="flag #{color}">#{ann.upcase}</span>  lorem ipsum</p>)
        end
      end

      describe "with alias" do
        it "should generate the #{ann} tag" do
          program = Program.new
          generator = Doc::Generator.new program, ["."]

          alias_type = AliasType.new(program, program, "Foo", Crystal::Path.new("Bar"))
          alias_type.add_annotation(program.types[ann].as(Crystal::AnnotationType), Annotation.new(Crystal::Path.new(ann), ["lorem ipsum".string] of ASTNode))
          doc_type = Doc::Type.new generator, alias_type
          doc_type.formatted_doc.should eq %(<p><span class="flag #{color}">#{ann.upcase}</span>  lorem ipsum</p>)
        end
      end

      describe "with #{ann} annotation in parameter" do
        it "should generate the #{ann} tag" do
          program = Program.new
          generator = Doc::Generator.new program, ["."]
          doc_type = Doc::Type.new generator, program

          a_def = Def.new "foo"
          a_def.doc = "Some Method"
          arg = Arg.new("bar")
          arg.add_annotation(program.types[ann].as(Crystal::AnnotationType), Annotation.new(Crystal::Path.new(ann), ["lorem ipsum".string] of ASTNode))
          a_def.args << arg
          doc_method = Doc::Method.new generator, doc_type, a_def, false
          doc_method.formatted_doc.should eq %(<p>Some Method</p>\n<p><span class="flag #{color}">#{ann.upcase} parameter <code>bar</code></span>  lorem ipsum</p>)
        end
      end
    end

    describe "with no annotation, and no docs" do
      it "should generate nothing" do
        program = Program.new
        generator = Doc::Generator.new program, ["."]
        doc_type = Doc::Type.new generator, program

        a_def = Def.new "foo"
        doc_method = Doc::Method.new generator, doc_type, a_def, false
        doc_method.formatted_doc.should be_nil
      end
    end

    it "should generate the full document" do
      program = Program.new
      generator = Doc::Generator.new program, ["."]
      doc_type = Doc::Type.new generator, program

      a_def = Def.new "foo"
      a_def.doc = "Some Method.  Longer description"
      doc_method = Doc::Method.new generator, doc_type, a_def, false
      doc_method.formatted_doc.should eq %(<p>Some Method.  Longer description</p>)
    end

    it "should generate the full document" do
      program = Program.new
      generator = Doc::Generator.new program, ["."]
      doc_type = Doc::Type.new generator, program

      a_def = Def.new "foo"
      a_def.doc = "Some Method\n\nMore Data"
      doc_method = Doc::Method.new generator, doc_type, a_def, false
      doc_method.formatted_doc.should eq %(<p>Some Method</p>\n<p>More Data</p>)
    end
  end

  describe "crystal repo" do
    it "inserts pseudo methods" do
      program = Program.new
      generator = Doc::Generator.new program, ["."]
      doc_type = Doc::Type.new generator, program
      generator.project_info.name = "Crystal"

      pseudo_def = Def.new "__crystal_pseudo_typeof"
      pseudo_def.doc = "Foo"
      doc_method = Doc::Method.new generator, doc_type, pseudo_def, false
      doc_method.name.should eq "typeof"
      doc_method.doc.should_not(be_nil).should contain %(NOTE: This is a pseudo-method)

      regular_def = Def.new "pseudo_bar"
      regular_def.doc = "Foo"
      doc_method = Doc::Method.new generator, doc_type, regular_def, false
      doc_method.name.should eq "pseudo_bar"
      doc_method.doc.should_not(be_nil).should_not contain %(NOTE: This is a pseudo-method)
    end
  end

  it "generates sitemap" do
    program = Program.new
    generator = Doc::Generator.new program, ["."]
    doc_type = Doc::Type.new generator, program

    Doc::SitemapTemplate.new([doc_type], "http://example.com/api/1.0", "0.8", "monthly").to_s.should eq <<-XML
      <?xml version="1.0" encoding="UTF-8"?>
      <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
        <url>
          <loc>http://example.com/api/1.0/toplevel.html</loc>
          <priority>0.8</priority>
          <changefreq>monthly</changefreq>
        </url>
      </urlset>

      XML
  end
end

describe Crystal::Doc::Generator do
  describe "#generate_flags" do
    it "turns a parameter heading whose space was trimmed into a spaced flag" do
      generator = Doc::Generator.new(Program.new, ["."])
      generator.generate_flags("<p>DEPRECATED(parameter<code>bar</code>): lorem</p>")
        .should eq(%(<p><span class="flag red">DEPRECATED parameter <code>bar</code></span>  lorem</p>))
    end

    context "at the boundary" do
      it "keeps one space for a linked name, a spaced heading and an Experimental heading, and leaves empty input empty" do
        generator = Doc::Generator.new(Program.new, ["."])
        linked = %(<code><a href="Base.html#bar-instance-method">#bar</a></code>)
        generator.generate_flags("<p>DEPRECATED(parameter#{linked}):</p>")
          .should eq(%(<p><span class="flag red">DEPRECATED parameter #{linked}</span> </p>))
        generator.generate_flags("<p>DEPRECATED(parameter <code>bar</code>): lorem</p>")
          .should eq(%(<p><span class="flag red">DEPRECATED parameter <code>bar</code></span>  lorem</p>))
        generator.generate_flags("<p>EXPERIMENTAL(parameter<code>x</code>):</p>")
          .should eq(%(<p><span class="flag lime">EXPERIMENTAL parameter <code>x</code></span> </p>))
        generator.generate_flags("").should eq("")
      end
    end

    context "just past the boundary" do
      it "adds no space outside the Deprecated and Experimental heading form" do
        generator = Doc::Generator.new(Program.new, ["."])
        {
          "<p>See DEPRECATED(parameter<code>bar</code>): mid-paragraph.</p>",
          "<p>OBSOLETE(parameter<code>bar</code>): lorem</p>",
        }.each do |text|
          generator.generate_flags(text).should eq(text)
        end
        generator.generate_flags("<p>DEPRECATED(parameter<code>token</code>) remains the legacy spelling.</p>")
          .should_not contain("parameter <code>")
        generator.generate_flags("<p>DEPRECATED(parameterized<code>x</code>):</p>")
          .should_not contain("parameterized <code>")
        generator.generate_flags("<p>NOTE(parameter<code>bar</code>): lorem</p>")
          .should eq(%(<p><span class="flag purple">NOTE parameter<code>bar</code></span>  lorem</p>))
      end
    end
  end

  describe "#doc" do
    it "renders a parameter annotation heading with its space" do
      program = semantic("def send_message(@[Experimental(\"soon\")] recipient : String = \"\")\nend", wants_doc: true).program
      generator = Doc::Generator.new(program, ["."])
      method = Doc::Method.new(generator, generator.program_type, program.lookup_defs("send_message").first, false)
      generator.doc(method).to_s.should contain(%(EXPERIMENTAL parameter <code>recipient</code></span>))
    end

    context "at the boundary" do
      it "keeps the space before a parameter name linked to a sibling method" do
        program = semantic(<<-CRYSTAL, wants_doc: true).program
          class Mailer
            def recipient
            end

            def send_message(@[Deprecated("Use `to`.")] recipient : String = "")
            end
          end
          CRYSTAL
        generator = Doc::Generator.new(program, [""])
        mailer = program.types["Mailer"]
        method = Doc::Method.new(generator, generator.type(mailer), mailer.lookup_defs("send_message").first, false)
        html = generator.doc(method).to_s
        html.should contain(%(DEPRECATED parameter <code><a href="Mailer.html#recipient-instance-method">#recipient</a></code></span>))
      end
    end

    context "just past the boundary" do
      it "renders a method without annotations as written" do
        program = semantic("# Sends a message to the recipient.\ndef send_message(recipient : String = \"\")\nend", wants_doc: true).program
        generator = Doc::Generator.new(program, ["."])
        method = Doc::Method.new(generator, generator.program_type, program.lookup_defs("send_message").first, false)
        generator.doc(method).should eq("<p>Sends a message to the recipient.</p>")
        generator.doc(method).to_s.should_not contain("flag")
      end
    end
  end
end
