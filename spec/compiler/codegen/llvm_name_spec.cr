require "../../spec_helper"
require "../../support/env"
require "json"

# Compiles *codes* as the files of one program, runs it, and returns what it
# prints. Each code is a file of its own, so it has its own private types.
private def output_of_files(*codes : String) : String
  sources = codes.map_with_index do |code, index|
    Compiler::Source.new("llvm_name_file#{index}.cr", code)
  end.to_a
  compiler = create_spec_compiler
  compiler.debug = Crystal::Debug::None
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  with_temp_executable("llvm-name") do |output_filename|
    compiler.compile(sources, output_filename)
    Process.capture(output_filename)
  end
end

private def instance_of(generic : Crystal::Type, *type_vars : Crystal::Type) : Crystal::Type
  generic.as(Crystal::GenericType).instantiate(type_vars.to_a.map(&.as(Crystal::TypeVar)))
end

describe "Codegen: LLVM names of types" do
  it "tells a generic class from its instance with a type named like the type variable (#573)" do
    program = semantic("class Model; end; class Builder(Model); end").program
    generic = program.types["Builder"]
    instance = instance_of(generic, program.types["Model"])

    generic.llvm_name.should eq("Builder")
    generic.metaclass.llvm_name.should eq("Builder.class")
    instance.llvm_name.should eq("Builder(Model)")
    instance.metaclass.llvm_name.should eq("Builder(Model).class")
    instance_of(generic, program.int32).llvm_name.should eq("Builder(Int32)")

    # The name a person reads stays as it was.
    generic.to_s.should eq("Builder(Model)")
    generic.metaclass.to_s.should eq("Builder(Model).class")
    instance.to_s.should eq("Builder(Model)")
  end

  it "tells a generic module from its instance with a type named like the type variable" do
    program = semantic("class Model; end; module Query(Model); end").program
    generic = program.types["Query"]
    instance = instance_of(generic, program.types["Model"])

    generic.llvm_name.should eq("Query")
    generic.metaclass.llvm_name.should eq("Query:Module")
    instance.llvm_name.should eq("Query(Model)")
    instance.metaclass.llvm_name.should eq("Query(Model).class")
    generic.to_s.should eq("Query(Model)")
    generic.metaclass.to_s.should eq("Query(Model):Module")
  end

  it "tells a generic class with a splat from its instances, also the empty one" do
    program = semantic("class Row; end; class Tail; end; class Many(Row, *Tail); end; class Any(*Tail); end").program
    many = program.types["Many"]
    any = program.types["Any"]

    many.llvm_name.should eq("Many")
    instance_of(many, program.types["Row"], program.types["Tail"]).llvm_name.should eq("Many(Row, Tail)")
    any.llvm_name.should eq("Any")
    any.as(Crystal::GenericType).instantiate([] of Crystal::TypeVar).llvm_name.should eq("Any()")
  end

  it "tells private generic classes of two files with the same name apart" do
    program = semantic(<<-CRYSTAL).program
      #<loc:"a.cr",1,1>private class Box(T); end
      #<loc:"b.cr",1,1>private class Box(T); end
      CRYSTAL
    names = %w(a.cr b.cr).map do |filename|
      instance_of(program.file_module(filename).types["Box"], program.int32).llvm_name
    end

    names.should eq(["a.cr::Box(Int32)", "b.cr::Box(Int32)"])
    instance_of(program.file_module("a.cr").types["Box"], program.int32).to_s.should eq("Box(Int32)")
  end

  it "tells the classes of types inside private types of two files apart" do
    program = semantic(<<-CRYSTAL).program
      #<loc:"a.cr",1,1>private class Outer; class Inner; end; module Side; end; end
      #<loc:"b.cr",1,1>private class Outer; class Inner; end; module Side; end; end
      class Outer; class Inner; end; end
      CRYSTAL
    {"a.cr", "b.cr"}.each do |filename|
      outer = program.file_module(filename).types["Outer"]
      outer.metaclass.llvm_name.should eq("#{filename}::Outer.class")
      outer.types["Inner"].metaclass.llvm_name.should eq("#{filename}::Outer::Inner.class")
      outer.types["Side"].metaclass.llvm_name.should eq("#{filename}::Outer::Side:Module")
      outer.types["Inner"].metaclass.to_s.should eq("Outer::Inner.class")
    end
    program.types["Outer"].types["Inner"].metaclass.llvm_name.should eq("Outer::Inner.class")
  end

  it "keeps the name of Class" do
    program = semantic("").program
    program.class_type.llvm_name.should eq("Class")
  end

  it "calls the class methods of a generic type and of its instance, in both orders" do
    declarations = <<-CRYSTAL
      class Model; end
      class Builder(Model); end
      module Query(Model); end

      def described(type) : String
        "\#{type} \#{type.crystal_type_id}"
      end

      ids = {
        "generic"  => "Builder(Model) \#{Builder.crystal_type_id}",
        "instance" => "Builder(Model) \#{Builder(Model).crystal_type_id}",
        "module"   => "Query(Model) \#{Query.crystal_type_id}",
      }
      CRYSTAL
    calls = [
      %(puts described(Builder) == ids["generic"]),
      %(puts described(Builder(Model)) == ids["instance"]),
      %(puts described(Query) == ids["module"]),
      %(puts Builder.crystal_type_id != Builder(Model).crystal_type_id),
    ]

    output_of_files("#{declarations}\n#{calls.join('\n')}").should eq("true\n" * 4)
    output_of_files("#{declarations}\n#{calls.reverse.join('\n')}").should eq("true\n" * 4)
  end

  it "runs the methods of the private generic class of each file" do
    box_file = ->(name : String, extra : String) do
      <<-CRYSTAL
        private class Box(T)
          #{extra}

          def initialize(@value : T)
          end

          def label : String
            "#{name} \#{@value}"
          end
        end

        def label_from_#{name} : String
          Box(Int32).new(1).label
        end
        CRYSTAL
    end

    output_of_files(
      box_file.call("a", ""),
      box_file.call("b", %(@before : String = "before")),
      "puts label_from_a, label_from_b",
    ).should eq("a 1\nb 1\n")
  end

  it "passes the class of the private type of each file to a shared method" do
    outer_file = ->(name : String) do
      <<-CRYSTAL
        private class Outer
          class Inner
            def self.label : String
              "#{name}"
            end
          end
        end

        def label_from_#{name} : String
          label_of(Outer::Inner)
        end
        CRYSTAL
    end

    output_of_files(
      "def label_of(type) : String\n  type.label\nend",
      outer_file.call("a"),
      outer_file.call("b"),
      "puts label_from_a, label_from_b",
    ).should eq("a\nb\n")
  end

  it "writes the names to the file of CRYSTAL_DUMP_TYPE_INFO" do
    box_file = <<-CRYSTAL
      private class Box(T)
        def initialize(@value : T)
        end
      end
      CRYSTAL
    with_tempfile("llvm-name-types.json") do |path|
      with_env({"CRYSTAL_DUMP_TYPE_INFO" => path}) do
        output_of_files(
          "#{box_file}\nclass BoxHolder\n  @box = Box(Int32).new(1)\nend\nBoxHolder.new",
          "#{box_file}\nBox(Int32).new(2)",
          "class Model; end\nclass Builder(Model); end\nputs Builder.name, Builder(Model).name",
        ).should eq("Builder(Model)\nBuilder(Model)\n")
      end

      types = JSON.parse(File.read(path))["types"].as_a
      names = types.map(&.["name"].as_s)
      names.select(&.ends_with?("Box(Int32)")).sort!.should eq(["llvm_name_file0.cr::Box(Int32)", "llvm_name_file1.cr::Box(Int32)"])
      names.select(&.starts_with?("Builder")).sort!.should eq(["Builder", "Builder(Model)", "Builder(Model).class", "Builder.class"])

      holder = types.find! { |type| type["name"] == "BoxHolder" }
      holder["instance_vars"].as_a.map(&.["type_name"].as_s).should eq(["llvm_name_file0.cr::Box(Int32)"])
    end
  end

  # An uppercase class variable is deprecated, and still compiles.
  {"class" => "Holder", "generic class" => "Holder(T)"}.each do |kind, declared_name|
    it "keeps a class variable of a #{kind} apart from the constant of the same name" do
      holder = kind == "class" ? "Holder" : "Holder(Int32)"
      output_of_files(<<-CRYSTAL).should eq("[1, 2, 0] class var 0\n[1, 2, 0] changed\n")
        class #{declared_name}
          X = [1, 2, ARGV.size]
          @@X : String = "class var \#{ARGV.size}"

          def self.both : String
            "\#{X} \#{@@X}"
          end

          def self.change : Nil
            @@X = "changed"
          end
        end

        puts #{holder}.both
        #{holder}.change
        puts #{holder}.both
        CRYSTAL
    end
  end
end
