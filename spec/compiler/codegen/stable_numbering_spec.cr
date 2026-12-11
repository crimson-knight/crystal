require "../../spec_helper"

private ANIMALS = <<-CRYSTAL
  class Animal
    def legs
      4
    end
  end

  class Dog < Animal
  end

  class Bird < Animal
    def legs
      2
    end
  end

  class Rock
  end
  CRYSTAL

# The same program with one more class in the middle of the hierarchy.
private ANIMALS_WITH_A_NEW_CLASS = ANIMALS.sub("class Bird < Animal", "class Puppy < Dog\nend\n\nclass Bird < Animal")

private def type_ids_of(code : String, kept_type_ids : Hash(String, Int32)?) : {Crystal::Program, Crystal::LLVMId}
  program = semantic(code).program
  {program, Crystal::LLVMId.new(program, kept_type_ids)}
end

private def id_is_in_ranges?(list_of_ranges : Array({Int32, Int32}), id : Int32) : Bool
  list_of_ranges.any? { |(min, max)| min <= id <= max }
end

# The names of the functions of *mod* that start with *prefix*.
private def function_names(mod : LLVM::Module, prefix : String) : Array(String)
  list_of_names = [] of String
  mod.functions.each do |function|
    list_of_names << function.name if function.name.starts_with?(prefix)
  end
  list_of_names.sort!
end

# The module of `Counter`, where the functions of its proc literals are.
private def counter_module(code : String, debug : Crystal::Debug = Crystal::Debug::None) : LLVM::Module
  result = semantic(code, inject_primitives: true)
  result.program.codegen(result.node, debug: debug)["Counter"].mod
end

private PROC_LITERALS = <<-CRYSTAL
  class Counter
    def steps
      first = ->(number : Int32) { number &+ 1 }
      second = ->(number : Int32) { number &+ 2 }
      label = ->{ 3 }
      first.call(1) &+ second.call(1) &+ label.call
    end
  end

  Counter.new.steps
  CRYSTAL

private STABLE_PROGRAM = <<-CRYSTAL
  require "prelude"

  abstract class Shape
    abstract def area : Int32

    def describe : String
      "\#{self.class.name} \#{area}"
    end
  end

  class Square < Shape
    def initialize(@side : Int32)
    end

    def area : Int32
      @side * @side
    end
  end

  class Strip < Shape
    def initialize(@length : Int32)
    end

    def area : Int32
      @length
    end
  end

  class Ledger
    def initialize
      @entries = [] of String
    end

    def record(shape : Shape) : Nil
      offset = @entries.size
      label = ->(text : String) { "\#{offset}:\#{text}" }
      @entries << label.call(shape.describe)
    end

    def report : String
      @entries.join(",")
    end
  end

  module Sizes
    def self.largest(list_of_shapes : Array(Shape)) : Int32
      list_of_shapes.max_of(&.area)
    end

    def self.count_of_squares(list_of_shapes : Array(Shape)) : Int32
      list_of_shapes.count(&.is_a?(Square))
    end
  end

  list_of_shapes = [Square.new(3), Strip.new(5)] of Shape
  # more shapes
  ledger = Ledger.new
  list_of_shapes.each { |shape| ledger.record(shape) }
  puts ledger.report, Sizes.largest(list_of_shapes), Sizes.count_of_squares(list_of_shapes)
  CRYSTAL

# A type with *count* functions of its own, each called once, in order.
private def tally_program(count : Int32, called_first : String = "") : String
  String.build do |io|
    io << %(require "prelude"\n\nmodule Tally\n)
    io << "  def self.extra(number : Int32) : Int32\n    number &* 7 &+ ARGV.size\n  end\n\n" unless called_first.empty?
    count.times do |index|
      io << "  def self.step#{index}(number : Int32) : Int32\n    (number &+ #{index}) &* (ARGV.size &+ 2) &- #{index}\n  end\n\n"
    end
    io << "end\n\ntotal = 0\n" << called_first
    count.times { |index| io << "total &+= Tally.step#{index}(#{index})\n" }
    io << "puts total\n"
  end
end

private def build_stable_program(directory : String, code : String, build_index : Int32, module_segment_instructions : Int32 = 0) : {String, Crystal::Compiler}
  program = File.join(directory, "program.cr")
  File.write(program, code)
  # The cache tells an edited file by its time and size.
  File.touch(program, Time.utc + build_index.seconds)
  executable = File.join(directory, "program")

  compiler = Crystal::Compiler.new
  compiler.incremental = true
  # A resident set this small writes most modules to disk in several parts.
  compiler.resident_modules = 2
  # Line numbers in debug info move with every line added above them.
  compiler.debug = Crystal::Debug::None
  compiler.module_segment_instructions = module_segment_instructions
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, File.read(program)), executable)
  {Process.capture(executable), compiler}
end

# Proc literals in a method, in a generic method that has one copy per
# type, and in the initializer of a constant: each proc function is in an
# object file of its own or referred to from another one.
private PROC_LITERALS_ACROSS_MODULES = <<-CRYSTAL
  require "prelude"

  class Counter
    def initialize(@step : Int32)
    end

    def steps : Int32
      add = ->(number : Int32) { number &+ @step }
      add.call(1)
    end
  end

  module Registry
    def self.describe(value : T) : String forall T
      describer = ->(item : T) { "\#{T}:\#{item}" }
      describer.call(value)
    end
  end

  DOUBLER = ->(number : Int32) { number &* 2 }

  puts Counter.new(2).steps, Registry.describe(7), Registry.describe("seven"), DOUBLER.call(21)
  CRYSTAL

# Builds *code* in *directory* the way `crystal run` does without
# `--release` (one object file per type), links it and runs it.
private def build_and_run_in_modules(directory : String, code : String) : String
  program = File.join(directory, "program.cr")
  File.write(program, code)
  executable = File.join(directory, "program")

  compiler = Crystal::Compiler.new
  compiler.debug = Crystal::Debug::None
  ENV["CRYSTAL_SPEC_COMPILER_FLAGS"]?.try { |flags| compiler.flags.concat(flags.split) }
  compiler.compile(Crystal::Compiler::Source.new(program, code), executable)
  Process.capture(executable)
end

# Extracts `{table_length, gep_bound}` from `@"~metaclass:table"` and
# `@"~metaclass"` in *llvm_ir*.
private def metaclass_table_and_gep_bounds(llvm_ir : String) : {Int32, Int32}
  table_match = llvm_ir.match(/@"~metaclass:table" = private constant \[(\d+) x i32\]/) ||
                fail("expected @\"~metaclass:table\" in LLVM IR")
  fun_match = llvm_ir.match(/define internal i32 @"~metaclass"\([^\)]*\)[^{]*\{([^}]*)\}/m) ||
              fail("expected @\"~metaclass\" definition in LLVM IR")
  gep_match = fun_match[1].match(/getelementptr inbounds \[(\d+) x i32\][^\n]*@"~metaclass:table"/) ||
              fail("expected getelementptr on @\"~metaclass:table\" in @\"~metaclass\"")
  {table_match[1].to_i, gep_match[1].to_i}
end

describe "Code generation: stable numbering" do
  describe "type ids" do
    it "numbers a program the usual way when no ids are kept" do
      program, usual = type_ids_of(ANIMALS, nil)
      _, kept_from_nothing = type_ids_of(ANIMALS, {} of String => Int32)

      %w(Animal Dog Bird Rock).each do |name|
        kept_from_nothing.type_ids_in_use_by_stable_key[name].should eq(usual.type_id(program.types[name]))
      end
      usual.stable?.should be_false
      kept_from_nothing.stable?.should be_true
    end

    it "keeps every id when a type is added, and numbers the new type after them" do
      _, before = type_ids_of(ANIMALS, {} of String => Int32)
      kept_type_ids = before.type_ids_in_use_by_stable_key
      program, after = type_ids_of(ANIMALS_WITH_A_NEW_CLASS, kept_type_ids)

      kept_type_ids.each do |stable_key, id|
        after.type_ids_in_use_by_stable_key[stable_key].should eq(id)
      end
      after.type_id(program.types["Puppy"]).should be > kept_type_ids.each_value.max
      after.type_ids_in_use_by_stable_key.values.uniq.size.should eq(after.type_ids_in_use_by_stable_key.size)
    end

    it "gives the ranges that hold a type's subtypes and nothing else" do
      _, before = type_ids_of(ANIMALS, {} of String => Int32)
      program, after = type_ids_of(ANIMALS_WITH_A_NEW_CLASS, before.type_ids_in_use_by_stable_key)

      list_of_animal_ranges = after.id_ranges(program.types["Animal"])
      list_of_animal_ranges.size.should eq(2)
      %w(Animal Dog Puppy Bird).each do |name|
        id_is_in_ranges?(list_of_animal_ranges, after.type_id(program.types[name])).should be_true
      end
      id_is_in_ranges?(list_of_animal_ranges, after.type_id(program.types["Rock"])).should be_false
      id_is_in_ranges?(list_of_animal_ranges, after.type_id(program.string)).should be_false

      list_of_dog_ranges = after.id_ranges(program.types["Dog"])
      id_is_in_ranges?(list_of_dog_ranges, after.type_id(program.types["Puppy"])).should be_true
      id_is_in_ranges?(list_of_dog_ranges, after.type_id(program.types["Bird"])).should be_false
      id_is_in_ranges?(list_of_dog_ranges, after.type_id(program.types["Animal"])).should be_false
    end

    it "gives one range, the usual one, when no ids are kept" do
      program, usual = type_ids_of(ANIMALS_WITH_A_NEW_CLASS, nil)
      animal = program.types["Animal"]

      usual.id_ranges(animal).should eq([usual.min_max_type_id(animal).not_nil!])
    end

    it "replaces a kept id that another type of the build has" do
      program, llvm_id = type_ids_of(ANIMALS, {"Dog" => 7, "Bird" => 7, "Rock" => -3})

      list_of_ids = %w(Animal Dog Bird Rock).map { |name| llvm_id.type_id(program.types[name]) }
      list_of_ids.uniq.size.should eq(4)
      list_of_ids.all?(&.>(0)).should be_true
    end

    it "numbers every type again once most kept ids are unused" do
      program, llvm_id = type_ids_of(ANIMALS, {"Dog" => 900_000})

      llvm_id.type_id(program.types["Dog"]).should be < 1000
    end

    it "checks subtypes correctly when a new class sits between kept ids" do
      numbering = Crystal::StableNumbering.new
      before = semantic(%(#{ANIMALS}\n(Dog.new || Bird.new || Rock.new).is_a?(Animal)), inject_primitives: true)
      before.program.stable_numbering = numbering
      before.program.codegen(before.node, single_module: true)
      numbering.type_ids_by_stable_key = before.program.llvm_id.type_ids_in_use_by_stable_key

      after = semantic(<<-CRYSTAL, inject_primitives: true)
        #{ANIMALS_WITH_A_NEW_CLASS}

        def count_animals(first, second, third, fourth)
          count = 0
          count &+= 1 if first.is_a?(Animal)
          count &+= 10 if second.is_a?(Animal)
          count &+= 100 if third.is_a?(Animal)
          count &+= 1000 if fourth.is_a?(Animal)
          count &+= 10000 if second.is_a?(Dog)
          count &+= 100000 if third.is_a?(Dog)
          count
        end

        list = {Dog.new || Puppy.new || Bird.new || Rock.new, Puppy.new || Dog.new || Bird.new || Rock.new,
                Bird.new || Puppy.new || Dog.new || Rock.new, Rock.new || Puppy.new || Bird.new || Dog.new}
        count_animals(list[0], list[1], list[2], list[3]) &+ (Puppy.new || Bird.new).legs &+ (Bird.new || Puppy.new).legs
        CRYSTAL
      after.program.stable_numbering = numbering
      # Animal, Puppy and Bird are animals, the rock is not, and of the
      # second and third only the puppy is a dog; then 4 legs and 2 legs.
      after.program.evaluate(after.node, Int32).should eq(10111 + 4 + 2)
      after.program.llvm_id.id_ranges(after.program.types["Animal"]).size.should eq(2)
    end

    it "keeps metaclass_id_limit and id_limit identical to a clean build across kept ids, lazy types, and added or removed classes" do
      code = "#{ANIMALS}\nmodule Extra\nend\n"
      before_program, before = type_ids_of(code, {} of String => Int32)
      initial_id_limit = before.id_limit
      initial_metaclass_id_limit = before.metaclass_id_limit

      # Every key of id_to_metaclass fits below metaclass_id_limit, and the
      # table does not reserve trailing slots for metaclasses.
      max_metaclass_key = before.id_to_metaclass.each_key.max
      initial_metaclass_id_limit.should eq(max_metaclass_key + 1)
      initial_metaclass_id_limit.should be < initial_id_limit

      # Non-Object types numbered lazily during codegen grow id_limit,
      # leaving metaclass_id_limit untouched.
      before.type_id(before_program.types["Extra"])
      before.type_id(before_program)
      final_id_limit = before.id_limit
      final_id_limit.should be > initial_id_limit
      before.metaclass_id_limit.should eq(initial_metaclass_id_limit)

      # A rebuild seeded with those kept ids starts with the same limits as
      # the clean build, not inflated by the lazy ids from the end of build 0.
      kept_type_ids = before.type_ids_in_use_by_stable_key
      rebuild_program, rebuild = type_ids_of(code, kept_type_ids)
      rebuild.id_limit.should eq(initial_id_limit)
      rebuild.metaclass_id_limit.should eq(initial_metaclass_id_limit)

      rebuild.type_id(rebuild_program.types["Extra"])
      rebuild.type_id(rebuild_program)
      rebuild.id_limit.should eq(final_id_limit)
      rebuild.metaclass_id_limit.should eq(initial_metaclass_id_limit)

      # Adding a class after kept lazy ids extends metaclass_id_limit to
      # cover the new class id.
      added_code = "#{ANIMALS_WITH_A_NEW_CLASS}\nmodule Extra\nend\n"
      added_program, added = type_ids_of(added_code, kept_type_ids)
      puppy_id = added.type_id(added_program.types["Puppy"])
      puppy_id.should be > kept_type_ids.each_value.max
      added.metaclass_id_limit.should eq(puppy_id + 1)
      added.id_to_metaclass.each_key.all? { |id| id >= 0 && id < added.metaclass_id_limit }.should be_true

      # Removing that class returns both limits to the clean build's values.
      _, restored = type_ids_of(code, added.type_ids_in_use_by_stable_key)
      restored.metaclass_id_limit.should eq(initial_metaclass_id_limit)
      restored.id_limit.should eq(initial_id_limit)
    end

    it "keeps ~metaclass:table length and GEP bound equal to metaclass_id_limit across clean builds and rebuilds with late-numbered types" do
      base_types = <<-CRYSTAL
        class Animal
          def self.tag
            0
          end
        end

        class Dog < Animal
          def self.tag
            1
          end
        end

        class Bird < Animal
          def self.tag
            2
          end
        end

        class Box(T) < Animal
          def initialize(@value : T)
          end

          def self.tag
            4
          end
        end

        abstract struct Shape
          def self.tag
            0
          end
        end

        struct Rect < Shape
          def self.tag
            5
          end
        end

        struct Circle < Shape
          def self.tag
            6
          end
        end

        module LateMod
          def self.tag
            7
          end
        end

        class LateImpl < Animal
          include LateMod

          def self.tag
            8
          end
        end
        CRYSTAL

      # Calls .class on virtual types (creating ~metaclass mid-codegen) BEFORE
      # LateMod receives its lazy type id, and exercises a generic class holding
      # a tuple plus a virtual struct hierarchy.
      base_code = <<-CRYSTAL
        #{base_types}
        pair = {1, 2}
        a1 = (Dog.new || Bird.new).class.tag
        a2 = (Box.new(pair) || Dog.new).class.tag
        a3 = (LateImpl.new || Dog.new).class.tag
        s1 = (Rect.new || Circle.new).class.tag
        m1 = LateMod.class.crystal_type_id > 0 ? 7 : 0
        _lazy = LateMod.crystal_type_id
        a1 &+ a2 &* 10 &+ a3 &* 100 &+ s1 &* 1000 &+ m1 &* 10000
        CRYSTAL

      added_code = <<-CRYSTAL
        #{base_types}
        class Puppy < Dog
          def self.tag
            3
          end
        end

        pair = {1, 2}
        triple = {1, 2, 3}
        a1 = (Puppy.new || Dog.new || Bird.new).class.tag
        a2 = (Dog.new || Puppy.new || Bird.new).class.tag
        a3 = (Bird.new || Puppy.new || Dog.new).class.tag
        a4 = (Box.new(triple) || Box.new(pair) || Dog.new).class.tag
        a5 = (LateImpl.new || Puppy.new).class.tag
        s1 = (Circle.new || Rect.new).class.tag
        m1 = LateMod.class.crystal_type_id > 0 ? 7 : 0
        _lazy = LateMod.crystal_type_id
        a1 &+ a2 &* 10 &+ a3 &* 100 &+ a4 &* 1000 &+ a5 &* 10000 &+ s1 &* 100000 &+ m1 &* 1000000
        CRYSTAL

      # 1. Clean build: ~metaclass:table length and GEP bound equal
      # metaclass_id_limit, strictly below id_limit once LateMod gets its lazy id.
      clean_numbering = Crystal::StableNumbering.new
      clean_cg = semantic(base_code, inject_primitives: true)
      clean_cg.program.stable_numbering = clean_numbering
      clean_mod = clean_cg.program.codegen(clean_cg.node, single_module: true)[""].mod
      clean_table_length, clean_gep_bound = metaclass_table_and_gep_bounds(clean_mod.to_s)
      clean_llvm_id = clean_cg.program.llvm_id
      clean_table_length.should eq(clean_llvm_id.metaclass_id_limit)
      clean_gep_bound.should eq(clean_table_length)
      clean_table_length.should be < clean_llvm_id.id_limit
      clean_llvm_id.id_to_metaclass.each_key.all? { |id| id >= 0 && id < clean_table_length }.should be_true

      clean_eval = semantic(base_code, inject_primitives: true)
      clean_eval.program.stable_numbering = Crystal::StableNumbering.new
      clean_eval.program.evaluate(clean_eval.node, Int32).should eq(75841)

      # 2. Unchanged rebuild seeded with clean build's kept ids (including LateMod):
      # ~metaclass:table length and GEP bound stay identical to the clean build.
      kept_numbering = Crystal::StableNumbering.new
      kept_numbering.type_ids_by_stable_key = clean_llvm_id.type_ids_in_use_by_stable_key
      kept_max_id = kept_numbering.type_ids_by_stable_key.each_value.max

      rebuild_cg = semantic(base_code, inject_primitives: true)
      rebuild_cg.program.stable_numbering = kept_numbering
      rebuild_mod = rebuild_cg.program.codegen(rebuild_cg.node, single_module: true)[""].mod
      rebuild_table_length, rebuild_gep_bound = metaclass_table_and_gep_bounds(rebuild_mod.to_s)
      rebuild_table_length.should eq(clean_table_length)
      rebuild_gep_bound.should eq(rebuild_table_length)
      rebuild_cg.program.llvm_id.id_to_metaclass.each_key.all? { |id| id >= 0 && id < rebuild_table_length }.should be_true

      rebuild_eval = semantic(base_code, inject_primitives: true)
      rebuild_eval.program.stable_numbering = kept_numbering
      rebuild_eval.program.evaluate(rebuild_eval.node, Int32).should eq(75841)

      # 3. Rebuild adding Puppy and Box(Tuple(Int32, Int32, Int32)) past kept lazy ids:
      # both new class ids sit below the extended table length and GEP bound, and
      # virtual .class lookups through ~metaclass return the right classes.
      added_cg = semantic(added_code, inject_primitives: true)
      added_cg.program.stable_numbering = kept_numbering
      added_mod = added_cg.program.codegen(added_cg.node, single_module: true)[""].mod
      added_table_length, added_gep_bound = metaclass_table_and_gep_bounds(added_mod.to_s)
      added_llvm_id = added_cg.program.llvm_id
      puppy_id = added_llvm_id.type_id(added_cg.program.types["Puppy"])
      puppy_id.should be > kept_max_id
      puppy_id.should be < added_table_length
      added_table_length.should eq(added_llvm_id.metaclass_id_limit)
      added_gep_bound.should eq(added_table_length)
      added_llvm_id.id_to_metaclass.each_key.all? { |id| id >= 0 && id < added_table_length }.should be_true

      added_eval = semantic(added_code, inject_primitives: true)
      added_eval.program.stable_numbering = kept_numbering
      added_eval.program.evaluate(added_eval.node, Int32).should eq(7684213)
    end
  end

  describe "functions shared by owners of one shape" do
    it "keeps the owner that stood for a group when a new class of that shape comes first" do
      shared_advance = <<-CRYSTAL
        class Base
          def initialize(@count : Int32)
          end

          def advance
            @count = @count &+ 1
          end
        end

        class First < Base
        end

        class Second < Base
        end
        CRYSTAL
      numbering = Crystal::StableNumbering.new
      before = semantic(%(#{shared_advance}\nFirst.new(1).advance &+ Second.new(2).advance), inject_primitives: true)
      before.program.stable_numbering = numbering
      before.program.codegen(before.node, single_module: true)
      numbering.type_ids_by_stable_key = before.program.llvm_id.type_ids_in_use_by_stable_key

      with_a_new_class_first = %(#{shared_advance.sub("class First < Base", "class Earlier < Base\nend\n\nclass First < Base")}
        Earlier.new(0).advance &+ First.new(1).advance &+ Second.new(2).advance)
      owner_that_stands_for_the_group = ->(kept_numbering : Crystal::StableNumbering?) do
        result = semantic(with_a_new_class_first, inject_primitives: true)
        result.program.stable_numbering = kept_numbering
        sharing = Crystal::OwnerShapeSharing.new(result.program)
        sharing.analyze(result.node)
        shape = sharing.shapes.find! { |candidate| candidate.typed_def.name == "advance" && candidate.typed_def.owner.to_s == "Second" }
        sharing.representative?(shape.typed_def).not_nil!.owner.to_s
      end

      owner_that_stands_for_the_group.call(nil).should eq("Earlier")
      owner_that_stands_for_the_group.call(numbering).should eq("First")
    end
  end

  describe "proc literal functions" do
    it "names them after the function they are in and their turn in it" do
      mod = counter_module(PROC_LITERALS)

      function_names(mod, "~proc").should eq([
        "~proc2Proc(Int32, Int32)~in~*Counter#steps:Int32",
        "~procProc(Int32)~in~*Counter#steps:Int32",
        "~procProc(Int32, Int32)~in~*Counter#steps:Int32",
      ])
    end

    it "never names the function they are in after an @" do
      mod = counter_module(PROC_LITERALS)
      list_of_function_names = Set(String).new
      mod.functions.each { |function| list_of_function_names << function.name }

      function_names(mod, "~proc").each do |name|
        # An ELF linker reads `name@text` as version *text* of *name*, and
        # defines a symbol named *text*: it must not be a function.
        _, _, version = name.partition('@')
        list_of_function_names.should_not contain(version)
      end
    end

    it "links a program whose proc functions are referred to from other object files" do
      with_tempfile("proc_literals_across_modules") do |directory|
        Dir.mkdir_p(directory)
        build_and_run_in_modules(directory, PROC_LITERALS_ACROSS_MODULES).should eq("3\nInt32:7\nString:seven\n42\n")
      end
    end

    it "keeps their names when lines are added above them" do
      names = function_names(counter_module(PROC_LITERALS, debug: Crystal::Debug::Default), "~proc")
      names_after_new_lines = function_names(counter_module("# one\n# two\n\n#{PROC_LITERALS}", debug: Crystal::Debug::Default), "~proc")

      names_after_new_lines.should eq(names)
      names.size.should eq(3)
    end
  end

  describe "incremental rebuilds" do
    it "reuses every object file after lines are added at the top of the file" do
      with_tempfile("stable_program_lines") do |directory|
        Dir.mkdir_p(directory)
        output, _ = build_stable_program(directory, STABLE_PROGRAM, 1)
        output.should eq("0:Square 9,1:Strip 5\n9\n1\n")

        output, rebuild = build_stable_program(directory, STABLE_PROGRAM.sub(%(require "prelude"\n), %(require "prelude"\n\n# one\n# two\n# three\n\n)), 2)
        output.should eq("0:Square 9,1:Strip 5\n9\n1\n")
        rebuild.last_list_of_rebuilt_module_names.should be_empty
        rebuild.@last_modules_total.should be > 100
      end
    end

    it "puts a new function into the last segment of a type that has several" do
      with_tempfile("stable_program_segments") do |directory|
        Dir.mkdir_p(directory)
        output, first_build = build_stable_program(directory, tally_program(40), 1, module_segment_instructions: 30)
        output.should eq("#{(0...40).sum { |index| index &* 2 &* 2 &- index }}\n")
        list_of_tally_segments = first_build.last_list_of_rebuilt_module_names.select(&.starts_with?("Tally"))
        list_of_tally_segments.size.should be > 5

        # The new function is generated before every other one of the type.
        output, rebuild = build_stable_program(directory, tally_program(40, called_first: "total &+= Tally.extra(1)\n"), 2, module_segment_instructions: 30)
        output.should eq("#{7 + (0...40).sum { |index| index &* 2 &* 2 &- index }}\n")
        list_of_rebuilt_tally_segments = rebuild.last_list_of_rebuilt_module_names.select(&.starts_with?("Tally"))
        list_of_rebuilt_tally_segments.size.should be <= 2
        list_of_rebuilt_tally_segments.should_not contain("Tally")
        list_of_rebuilt_tally_segments.should_not contain("Tally#2")
      end
    end

    it "rebuilds only what uses a new class, and still tells the classes apart" do
      with_tempfile("stable_program_class") do |directory|
        Dir.mkdir_p(directory)
        build_stable_program(directory, STABLE_PROGRAM, 1)

        with_a_new_class = STABLE_PROGRAM
          .sub("class Strip < Shape", "class Tile < Square\n  def area : Int32\n    super + 1\n  end\nend\n\nclass Strip < Shape")
          .sub("# more shapes", "list_of_shapes << Tile.new(2)")
        output, rebuild = build_stable_program(directory, with_a_new_class, 2)
        output.should eq("0:Square 9,1:Strip 5,2:Tile 5\n9\n2\n")

        list_of_rebuilt_module_names = rebuild.last_list_of_rebuilt_module_names
        list_of_rebuilt_module_names.should contain("Tile")
        # Modules that have nothing to do with the new class.
        %w(Strip String Array(String) Int32 Exception).each do |name|
          list_of_rebuilt_module_names.should_not contain(name)
        end
        list_of_rebuilt_module_names.size.should be < 12

        # The numbering of the first build is still what the third one keeps.
        _, restored = build_stable_program(directory, STABLE_PROGRAM, 3)
        restored.last_list_of_rebuilt_module_names.should_not contain("Strip")
        restored.last_list_of_rebuilt_module_names.should_not contain("String")
      end
    end
  end
end
