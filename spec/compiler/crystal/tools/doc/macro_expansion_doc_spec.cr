require "../../../spec_helper"

# The `record` macro and the `getter` family exactly as the standard library
# defines them, so these specs expand the same source `crystal docs` expands
# in a real project.
private RECORD_MACRO  = {{ read_file("#{__DIR__}/../../../../../src/macros.cr") }}
private GETTER_MACROS = {{ read_file("#{__DIR__}/../../../../../src/object/properties.cr") }}

# A macro that builds a class body from the block it is given.
private CLASS_BUILDER_MACRO = <<-CRYSTAL
  macro build_class(name, &block)
    class {{name.id}}
      {{block.body}}
    end
  end
  CRYSTAL

private def documented_program(code : String) : Program
  top_level_semantic("#{RECORD_MACRO}\n#{GETTER_MACROS}\n#{CLASS_BUILDER_MACRO}\n#{code}", wants_doc: true).program
end

private def constant(program : Program, owner : String, name : String) : Const
  owner_type = program.types[owner]
  constant = owner_type.types[name]
  constant.should be_a(Const)
  constant.as(Const)
end

describe "crystal docs on macro-expanded code" do
  describe "record with a block" do
    it "keeps the doc comment of a documented private constant" do
      program = documented_program(<<-CRYSTAL)
        record Header, name : String do
          # The bytes allowed in a token.
          private TOKEN_BYTES = 1
        end
        CRYSTAL

      token_bytes = constant(program, "Header", "TOKEN_BYTES")
      token_bytes.private?.should be_true
      token_bytes.doc.should eq("The bytes allowed in a token.")
    end

    it "keeps every line of a multi-line doc comment of a private constant" do
      program = documented_program(<<-CRYSTAL)
        record Header, name : String do
          # The bytes allowed in a token.
          #
          # Element *byte* is true for each of them.
          private TOKEN_BYTES = 1
        end
        CRYSTAL

      constant(program, "Header", "TOKEN_BYTES").doc.should eq(
        "The bytes allowed in a token.\n\nElement *byte* is true for each of them.")
    end

    it "keeps the doc comment of a documented private method" do
      program = documented_program(<<-CRYSTAL)
        record Header, name : String do
          # Returns true for a token byte.
          private def token_byte?(byte)
          end
        end
        CRYSTAL

      token_byte = program.types["Header"].lookup_first_def("token_byte?", false)
      token_byte.should_not be_nil
      token_byte.not_nil!.doc.should eq("Returns true for a token byte.")
    end

    it "documents a documented public constant" do
      program = documented_program(<<-CRYSTAL)
        record Header, name : String do
          # The largest name length.
          MAX_NAME = 1
        end
        CRYSTAL

      max_name = constant(program, "Header", "MAX_NAME")
      max_name.private?.should be_false
      max_name.doc.should eq("The largest name length.")
    end

    it "expands an undocumented private constant with no doc" do
      program = documented_program(<<-CRYSTAL)
        record Header, name : String do
          private TOKEN_BYTES = 1
        end
        CRYSTAL

      token_bytes = constant(program, "Header", "TOKEN_BYTES")
      token_bytes.private?.should be_true
      token_bytes.doc.should be_nil
    end

    it "expands Mica 0.10.3's Mica::HPACK::Header" do
      # src/mica/hpack/header.cr at amberframework/mica v0.10.3, trimmed to
      # the record and its documented private constant.
      program = documented_program(<<-CRYSTAL)
        module Mica::HPACK
          # One header field.
          record Header, name : String, value : String, never_indexed : Bool = false do
            # The bytes RFC 9110 allows in a token (`tchar`, section 5.6.2), which
            # is what a field name is: element *byte* is true for each of them.
            private TOKEN_BYTES = begin
              map = StaticArray(Bool, 256).new(false)
              "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ!#$%&'*+-.^_`|~".each_byte do |byte|
                map[byte] = true
              end
              map
            end

            @known_well_formed = false

            # Returns true for a never-indexed field.
            def never_indexed? : Bool
              @never_indexed
            end
          end
        end
        CRYSTAL

      header = program.types["Mica"].types["HPACK"].types["Header"]
      token_bytes = header.types["TOKEN_BYTES"].as(Const)
      token_bytes.private?.should be_true
      token_bytes.doc.should eq(
        "The bytes RFC 9110 allows in a token (`tchar`, section 5.6.2), which\n" \
        "is what a field name is: element *byte* is true for each of them.")

      generator = Doc::Generator.new program, [""]
      doc_header = generator.type(header)
      doc_header.lookup_method("never_indexed?").should_not be_nil
      doc_header.constants.map(&.name).should_not contain("TOKEN_BYTES")
    end
  end

  describe "record without a block" do
    it "documents the properties of a record" do
      program = documented_program(<<-CRYSTAL)
        record Header,
          # The field name.
          name : String
        CRYSTAL

      name = program.types["Header"].lookup_first_def("name", false)
      name.should_not be_nil
      name.not_nil!.doc.should eq("The field name.")
    end
  end

  describe "class body built by a macro" do
    it "keeps the doc comment of a documented private constant" do
      program = documented_program(<<-CRYSTAL)
        build_class Table do
          # The table's capacity.
          private CAPACITY = 1
        end
        CRYSTAL

      capacity = constant(program, "Table", "CAPACITY")
      capacity.private?.should be_true
      capacity.doc.should eq("The table's capacity.")
    end

    it "documents a documented public constant" do
      program = documented_program(<<-CRYSTAL)
        build_class Table do
          # The table's capacity.
          CAPACITY = 1
        end
        CRYSTAL

      capacity = constant(program, "Table", "CAPACITY")
      capacity.private?.should be_false
      capacity.doc.should eq("The table's capacity.")
    end

    it "expands an undocumented private constant with no doc" do
      program = documented_program(<<-CRYSTAL)
        build_class Table do
          private CAPACITY = 1
        end
        CRYSTAL

      capacity = constant(program, "Table", "CAPACITY")
      capacity.private?.should be_true
      capacity.doc.should be_nil
    end
  end
end
