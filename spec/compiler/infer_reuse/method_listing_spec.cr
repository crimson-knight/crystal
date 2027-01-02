require "../../spec_helper"

private def compare(before : String, after : String) : Crystal::Location::LineShift?
  Crystal::InferReuse::MethodListExpansion.compare(Crystal::Program.new, before, after)
end

describe Crystal::InferReuse::MethodListExpansion do
  describe ".compare" do
    it "accepts the same text, with no line moved" do
      compare("a = 1\nb = a\n", "a = 1\nb = a\n").try(&.identity?).should be_true
    end

    it "numbers fresh variable names in the order they appear" do
      compare("__temp_12 = 1\nputs __temp_12\n", "__temp_98 = 1\nputs __temp_98\n").try(&.identity?).should be_true
      compare("__temp_1 = 1\n__temp_2 = 2\nputs __temp_1\n", "__temp_1 = 1\n__temp_2 = 2\nputs __temp_2\n").should be_nil
    end

    context "at the boundary of an unchanged literal method name" do
      it "keeps the name and the position of the following line" do
        program = Crystal::Program.new
        source = %(puts "phase__temp_7"\nputs 11\n)
        shift = Crystal::InferReuse::MethodListExpansion.compare(program, source, source, can_generate_names: false)
        shift.try(&.identity?).should be_true
        shift.try(&.apply(2)).should eq(2)
      end
    end

    context "just past the boundary of an unchanged literal method name" do
      it "refuses a different digit even when the literal resembles a generated name" do
        program = Crystal::Program.new
        {"phase__temp_7", "__temp_7", "__temp_deadbeef_7"}.each do |name|
          before = %(puts "#{name}"\n)
          after = before.sub("7", "8")
          Crystal::InferReuse::MethodListExpansion.compare(program, before, after, can_generate_names: false).should be_nil
        end
      end

      it "refuses a missing literal" do
        program = Crystal::Program.new
        before = %(puts "phase__temp_7"\n)
        Crystal::InferReuse::MethodListExpansion.compare(program, before, "", can_generate_names: false).should be_nil
      end
    end

    it "moves the lines after blank lines a macro loop added" do
      shift = compare("a = 1\nb = 2\n", "a = 1\n   \n\nb = 2\n")
      shift.try(&.apply(1)).should eq(1)
      shift.try(&.apply(2)).should eq(4)
    end

    it "treats a blank line added inside a string as a change" do
      compare("a = \"x\ny\"\n", "a = \"x\n\ny\"\n").should be_nil
    end

    it "treats any other difference as a change" do
      compare("a = 1\n", "a = 2\n").should be_nil
    end
  end
end

private def repeat_listing(program : Crystal::Program, source : String) : String
  Crystal::InferReuse::MacroRerun.new(program, nil, nil, parse(source), program, nil, nil, nil).run
end

describe Crystal::InferReuse::MacroRerun do
  describe "#run" do
    it "permits a selection based on the listed methods' names" do
      program = top_level_semantic("class Foo\n  def first; end\n  def other; end\nend").program
      repeat_listing(program, %({{ Foo.methods.select(&.name.starts_with?("f")).size }})).should eq("1")
    end

    context "at the boundary of a read-only expansion" do
      it "allows the one bound argument of an explicit selection" do
        program = top_level_semantic("class Foo\n  def first; end\n  def other; end\nend").program
        repeat_listing(program, %({{ Foo.methods.select { |method| method.name.ends_with?("t") }.size }})).should eq("1")
      end

      it "permits observation of either end of a list" do
        program = top_level_semantic("class Foo\n  def first; end\n  def other; end\nend").program
        repeat_listing(program, "{{ Foo.methods.first.name }}").should eq("first")
        repeat_listing(program, "{{ Foo.methods.last.name }}").should eq("other")
      end
    end

    context "just past the boundary of a read-only expansion" do
      it "refuses an unbound variable before the interpreter can treat it as a call" do
        program = Crystal::Program.new
        expression = Crystal::MacroExpression.new(Crystal::Var.new("puts"))
        rerun = Crystal::InferReuse::MacroRerun.new(program, nil, nil, expression, program, nil, nil, nil)
        expect_raises(Crystal::InferReuse::Refusal, "cannot prove a method-list macro is safe to repeat") do
          rerun.run
        end
      end

      {
        "REG << Foo.methods.size",
        "REG.push(Foo.methods.size)",
        "REG.unshift(Foo.methods.size)",
        "REG[0] = Foo.methods.size",
        "REG.clear",
        "REG.unknown",
        "Foo.methods.select { |method| REG.push(method.name) }",
      }.each do |operation|
        it "refuses #{operation} before a constant can change" do
          program = top_level_semantic("REG = [7]\nclass Foo\n  def first; end\nend").program
          values = program.types["REG"].as(Crystal::Const).value.as(Crystal::ArrayLiteral).elements
          values.size.should eq(1_u8)
          expect_raises(Crystal::InferReuse::Refusal, "cannot prove a method-list macro is safe to repeat") do
            repeat_listing(program, "{% #{operation} %}")
          end
          values.size.should eq(1_u8)
          values.first.as(Crystal::NumberLiteral).value.should eq("7")
        end
      end
    end
  end
end

# Int32 goes before the union. Without the union it follows Float64,
# which is incomparable with either restriction.
private def methods_with_partial_order : {Crystal::Type, Crystal::Type}
  program = semantic(<<-CRYSTAL, filename: "main.cr").program
    class Foo
      def a(value : Int32 | String); end
      def a(value : Float64); end
      def a(value : Int32); end
      def b; end
    end
    class Child < Foo
      def a(value : UInt8); end
    end
    CRYSTAL
  {program.types["Foo"], program.types["Child"]}
end

describe Crystal::InferReuse::MethodListReplay do
  describe "#methods" do
    it "keeps the saved order when no declaration changed" do
      owner = semantic("class Foo\n  def second; end\n  def first; end\nend", filename: "main.cr").program.types["Foo"]
      definitions = owner.lookup_defs("second") + owner.lookup_defs("first")
      read = Crystal::InferReuse::MethodListRead.new(owner, "methods", definitions, nil, false)
      replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [] of Crystal::Def)
      replay.methods(owner, "methods").map(&.name).should eq(["second", "first"])
    end

    context "at the boundary of the last observation" do
      it "consumes an empty list once" do
        owner = Crystal::Program.new
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [] of Crystal::Def, nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [] of Crystal::Def)
        replay.complete?.should be_false
        replay.methods(owner, "methods").should be_empty
        replay.complete?.should be_true
      end
    end

    context "just past the boundary of the last observation" do
      it "refuses a read when the record is empty" do
        replay = Crystal::InferReuse::MethodListReplay.new([] of Crystal::InferReuse::MethodListRead, [] of Crystal::Def, [] of Crystal::Def)
        expect_raises(Crystal::InferReuse::Refusal, "read more lists of methods") do
          replay.methods(Crystal::Program.new, "methods")
        end
        replay.complete?.should be_true
      end
    end
  end

  describe "#has_method?" do
    it "recognizes the newly declared name" do
      owner = semantic("class Foo\n  def added; end\nend", filename: "main.cr").program.types["Foo"]
      query = Crystal::InferReuse::MethodListRead.new(owner, "has_method?", [] of Crystal::Def, "added", false)
      replay = Crystal::InferReuse::MethodListReplay.new([query], owner.lookup_defs("added"), [] of Crystal::Def)
      replay.has_method?(owner, "added").should be_true
    end

    context "at the boundary of the recorded question" do
      it "retains a false answer at the final read" do
        owner = Crystal::Program.new
        query = Crystal::InferReuse::MethodListRead.new(owner, "has_method?", [] of Crystal::Def, "absent", false)
        replay = Crystal::InferReuse::MethodListReplay.new([query], [] of Crystal::Def, [] of Crystal::Def)
        replay.complete?.should be_false
        replay.has_method?(owner, "absent").should be_false
        replay.complete?.should be_true
      end
    end

    context "just past the boundary of the recorded question" do
      it "refuses a changed name" do
        owner = Crystal::Program.new
        query = Crystal::InferReuse::MethodListRead.new(owner, "has_method?", [] of Crystal::Def, "absent", false)
        replay = Crystal::InferReuse::MethodListReplay.new([query], [] of Crystal::Def, [] of Crystal::Def)
        expect_raises(Crystal::InferReuse::Refusal, "with another name") do
          replay.has_method?(owner, "changed")
        end
      end
    end
  end

  it "answers each read from the record, with the added and removed methods" do
    program = semantic(<<-CRYSTAL, filename: "main.cr").program
      class Foo
        def a; end
        def b; end
        def c; end
      end
      CRYSTAL
    foo_type = program.types["Foo"]
    list_of_defs = foo_type.lookup_defs("a") + foo_type.lookup_defs("b")
    added = foo_type.lookup_defs("c").first
    read = Crystal::InferReuse::MethodListRead.new(foo_type, "methods", list_of_defs, nil, false)
    replay = Crystal::InferReuse::MethodListReplay.new([read], [added], [list_of_defs.first])
    replay.complete?.should be_false
    replay.methods(foo_type, "methods").map(&.name).should eq(["b", "c"])
    replay.complete?.should be_true
    expect_raises(Crystal::InferReuse::Refusal, "read more lists of methods") { replay.methods(foo_type, "methods") }
    replay.complete?.should be_true
  end

  describe "#edited" do
    it "retains the other owner of the same name in all_methods" do
      program = semantic("class Parent\n  def a; end\nend\nclass Foo < Parent\n  def a; end\n  def b; end\nend", filename: "main.cr").program
      owner = program.types["Foo"]
      child = owner.lookup_defs("a").first
      other = owner.lookup_defs("b").first
      parent = program.types["Parent"].lookup_defs("a").first
      read = Crystal::InferReuse::MethodListRead.new(owner, "all_methods", [child, other, parent], nil, false)
      replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [child])
      replay.methods(owner, "all_methods").should eq([other, parent])
      read.list_of_defs.should eq([child, other, parent])
    end

    it "removes the last declaration of a name without moving its neighbors" do
      owner = semantic("class Foo\n  def a; end\n  def b; end\n  def c; end\nend", filename: "main.cr").program.types["Foo"]
      first = owner.lookup_defs("a").first
      middle = owner.lookup_defs("b").first
      last = owner.lookup_defs("c").first
      read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [first, middle, last], nil, false)
      replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [first])
      replay.methods(owner, "methods").should eq([middle, last])
      read.list_of_defs.should eq([first, middle, last])
    end

    it "inserts definitions around a retained method in physical order on each read" do
      owner = semantic("class Foo\n  def first; end\n  def middle; end\n  def last; end\nend", filename: "main.cr").program.types["Foo"]
      first = owner.lookup_defs("first").first
      middle = owner.lookup_defs("middle").first
      last = owner.lookup_defs("last").first
      read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [middle], nil, false)
      replay = Crystal::InferReuse::MethodListReplay.new([read, read], [last, first], [] of Crystal::Def)
      replay.complete?.should be_false
      replay.methods(owner, "methods").should eq([first, middle, last])
      replay.complete?.should be_false
      replay.methods(owner, "methods").should eq([first, middle, last])
      replay.complete?.should be_true
      read.list_of_defs.should eq([middle])
    end

    context "at the boundary of a known declaration order" do
      it "accepts a method one column after the sole opening" do
        owner = semantic("class Foo\n  def only; end\nend", filename: "one.cr").program.types["Foo"]
        opening = owner.locations.try(&.first?) || fail "missing opening"
        added = owner.lookup_defs("only").first
        added.location = Crystal::Location.new("one.cr", opening.line_number, (opening.column_number.to_u32 + 1_u32).to_i32)
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [] of Crystal::Def, nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [added], [] of Crystal::Def)
        replay.methods(owner, "methods").first.same?(added).should be_true
        replay.complete?.should be_true
        read.list_of_defs.should be_empty
      end

      it "uses the shifted position of a retained method beside a new file version" do
        filename = "method-list-shift.cr"
        owner = semantic("class Foo\n  def first; end\n  def last; end\n  def extra; end\nend", filename: filename).program.types["Foo"]
        first = owner.lookup_defs("first").first
        last = owner.lookup_defs("last").first
        extra = owner.lookup_defs("extra").first
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [first, last], nil, false)
        last.location.try(&.line_number).should eq(3_u8)
        earlier = Crystal::Location.start_new_version(filename)
        extra.location = Crystal::Location.new(filename, 3_u8.to_i32, 3_u8.to_i32)
        Crystal::Location.shift_lines(earlier, Crystal::Location::LineShift.new([{1, 0}, {3, 1}]))
        begin
          last.location.try(&.line_number).should eq(4_u8)
          extra.location.try(&.line_number).should eq(3_u8)
          replay = Crystal::InferReuse::MethodListReplay.new([read], [extra], [] of Crystal::Def)
          replay.methods(owner, "methods").should eq([first, extra, last])
          replay.complete?.should be_true
          read.list_of_defs.should eq([first, last])
        ensure
          Crystal::Location.shift_lines(earlier, Crystal::Location::LineShift.new([{1, 0}, {4, -1}]))
        end
        last.location.try(&.line_number).should eq(3_u8)
        read.list_of_defs.last.same?(last).should be_true
      end

      it "retains all three ordered definitions when a distinct name is appended" do
        owner, _ = methods_with_partial_order
        narrow, union, unrelated = owner.lookup_defs("a")
        added = owner.lookup_defs("b").first
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [narrow, union, unrelated], nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [added], [] of Crystal::Def)
        replay.complete?.should be_false
        result = replay.methods(owner, "methods")
        replay.complete?.should be_true
        result.should eq([narrow, union, unrelated, added])
        result.first.same?(narrow).should be_true
        result.last.same?(added).should be_true
        read.list_of_defs.should eq([narrow, union, unrelated])
      end

      it "retains the one surviving overload when two declarations disappear together" do
        owner, _ = methods_with_partial_order
        list_of_defs = owner.lookup_defs("a")
        list_of_defs.map(&.location.try(&.line_number)).should eq([4_u8, 2_u8, 3_u8])
        narrow, union, unrelated = list_of_defs
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", list_of_defs, nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [union, unrelated])
        replay.complete?.should be_false
        replay.methods(owner, "methods").should eq([narrow])
        replay.complete?.should be_true
        read.list_of_defs.should eq([narrow, union, unrelated])
      end

      it "retains an overload group when the removal was hidden or belonged to another owner" do
        owner, child = methods_with_partial_order
        narrow, union, unrelated = owner.lookup_defs("a")
        own = child.lookup_defs_without_parents("a").first
        early = Crystal::InferReuse::MethodListRead.new(owner, "methods", [union, unrelated], nil, false)
        hidden = Crystal::InferReuse::MethodListReplay.new([early], [] of Crystal::Def, [narrow])
        hidden.methods(owner, "methods").should eq([union, unrelated])
        all = Crystal::InferReuse::MethodListRead.new(child, "all_methods", [own, narrow, union, unrelated], nil, false)
        other = Crystal::InferReuse::MethodListReplay.new([all], [] of Crystal::Def, [own])
        other.methods(child, "all_methods").should eq([narrow, union, unrelated])
        all.list_of_defs.should eq([own, narrow, union, unrelated])
      end

      it "preserves the surviving overload, removes a whole group and ignores a later unseen overload" do
        owner = semantic("class Foo\n  def a(value : UInt8); end\n  def b; end\n  def a(value : String); end\nend", filename: "main.cr").program.types["Foo"]
        first, later = owner.lookup_defs("a")
        middle = owner.lookup_defs("b").first
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [first, later, middle], nil, false)
        early = Crystal::InferReuse::MethodListRead.new(owner, "methods", [first], nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([early, read], [] of Crystal::Def, [later])
        replay.complete?.should be_false
        replay.methods(owner, "methods").should eq([first])
        replay.complete?.should be_false
        replay.methods(owner, "methods").should eq([first, middle])
        replay.complete?.should be_true
        entire = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [first, later])
        entire.methods(owner, "methods").should eq([middle])
        read.list_of_defs.should eq([first, later, middle])
      end

      it "keeps the group in place when the next overload precedes b, with or without a new name" do
        owner = semantic("class Foo\n  def a(value : UInt8); end\n  def a(value : String); end\n  def c; end\n  def b; end\nend", filename: "main.cr").program.types["Foo"]
        first, later = owner.lookup_defs("a")
        last = owner.lookup_defs("b").first
        added = owner.lookup_defs("c").first
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [first, later, last], nil, false)
        removal = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [first])
        removal.methods(owner, "methods").should eq([later, last])
        both = Crystal::InferReuse::MethodListReplay.new([read], [added], [first])
        both.methods(owner, "methods").should eq([later, added, last])
        read.list_of_defs.should eq([first, later, last])
      end

      it "retains specificity within a group when its first declaration is the least specific" do
        owner = semantic("class Foo\n  def a(value); end\n  def c; end\n  def b; end\n  def a(value : UInt8); end\nend", filename: "main.cr").program.types["Foo"]
        specific, general = owner.lookup_defs("a")
        specific.args.first.restriction.should_not be_nil
        general.args.first.restriction.should be_nil
        middle = owner.lookup_defs("c").first
        last = owner.lookup_defs("b").first
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [specific, general, last], nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [middle], [] of Crystal::Def)
        replay.methods(owner, "methods").should eq([specific, general, middle, last])
        read.list_of_defs.should eq([specific, general, last])
      end

      it "inserts the only method into an empty list" do
        owner = semantic("class Foo\n  def only; end\nend", filename: "main.cr").program.types["Foo"]
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [] of Crystal::Def, nil, false)
        added = owner.lookup_defs("only")
        replay = Crystal::InferReuse::MethodListReplay.new([read], added, [] of Crystal::Def)
        replay.edited(read).list_of_defs.should eq(added)
        read.list_of_defs.should be_empty
      end
    end

    context "just past the boundary of a known declaration order" do
      it "refuses a generated initializer stamped with the opening" do
        owner = semantic("struct Base\n  def a; end\nend", filename: "generated.cr").program.types["Base"]
        generated = owner.lookup_defs_without_parents("initialize").first
        generated.location.should eq(owner.locations.try(&.first?))
        added = owner.lookup_defs_without_parents("a").first
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [generated], nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [added], [] of Crystal::Def)
        replay.complete?.should be_false
        expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Base") do
          replay.methods(owner, "methods")
        end
        replay.complete?.should be_true
        read.list_of_defs.should eq([generated])
      end

      it "refuses an unchanged name sequence with the wrong retained definitions" do
        owner, _ = methods_with_partial_order
        narrow, union, unrelated = owner.lookup_defs("a")
        added = owner.lookup_defs("b").first
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [unrelated, union, narrow], nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [added], [] of Crystal::Def)
        replay.complete?.should be_false
        expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Foo") do
          replay.methods(owner, "methods")
        end
        replay.complete?.should be_true
        read.list_of_defs.should eq([unrelated, union, narrow])
        owner.lookup_defs("a").should eq([narrow, union, unrelated])
      end

      {false, true}.each do |has_addition|
        it "refuses a deletion that can reverse two surviving definitions (addition: #{has_addition})" do
          owner, _ = methods_with_partial_order
          list_of_defs = owner.lookup_defs("a")
          narrow, union, unrelated = list_of_defs
          additions = has_addition ? owner.lookup_defs("b") : [] of Crystal::Def
          read = Crystal::InferReuse::MethodListRead.new(owner, "methods", list_of_defs, nil, false)
          replay = Crystal::InferReuse::MethodListReplay.new([read], additions, [union])
          replay.complete?.should be_false
          expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Foo") do
            replay.methods(owner, "methods")
          end
          replay.complete?.should be_true
          read.list_of_defs.should eq([narrow, union, unrelated])
        end
      end

      it "refuses two survivors even when removing the unrelated overload preserves their order" do
        owner, _ = methods_with_partial_order
        narrow, union, unrelated = owner.lookup_defs("a")
        read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [narrow, union, unrelated], nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [unrelated])
        replay.complete?.should be_false
        error = expect_raises(Crystal::InferReuse::Refusal) { replay.methods(owner, "methods") }
        error.message.should eq("cannot prove the declaration order of methods for Foo")
        replay.complete?.should be_true
        read.list_of_defs.should eq([narrow, union, unrelated])
      end

      it "checks the ancestor's surviving definitions in all_methods" do
        owner, child = methods_with_partial_order
        narrow, union, unrelated = owner.lookup_defs("a")
        own = child.lookup_defs_without_parents("a").first
        read = Crystal::InferReuse::MethodListRead.new(child, "all_methods", [own, narrow, union, unrelated], nil, false)
        replay = Crystal::InferReuse::MethodListReplay.new([read], [] of Crystal::Def, [union])
        expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Foo") do
          replay.methods(child, "all_methods")
        end
        read.list_of_defs.should eq([own, narrow, union, unrelated])
      end

      {false, true}.each do |has_addition|
        it "refuses moving the first overload behind b (addition: #{has_addition})" do
          owner = semantic("class Foo\n  def a(value : UInt8); end\n  def b; end\n  def a(value : String); end\n  def c; end\nend", filename: "main.cr").program.types["Foo"]
          first, later = owner.lookup_defs("a")
          middle = owner.lookup_defs("b").first
          additions = has_addition ? owner.lookup_defs("c") : [] of Crystal::Def
          read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [first, later, middle], nil, false)
          replay = Crystal::InferReuse::MethodListReplay.new([read], additions, [first])
          replay.complete?.should be_false
          expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Foo") do
            replay.methods(owner, "methods")
          end
          replay.complete?.should be_true
          read.list_of_defs.should eq([first, later, middle])
        end
      end

      {"missing", "zero line", "zero column", "other file", "reopened", "same position", "overload", "missing opening", "at opening", "before opening"}.each do |reason|
        it "refuses an uncertain insertion (#{reason})" do
          source = "class Foo\n  def other; end\n  def spare; end\nend"
          source += "\nclass Foo\nend" if reason == "reopened"
          source = "\n" + source if reason == "before opening"
          owner = semantic(source, filename: "main.cr").program.types["Foo"]
          original = owner.lookup_defs("other").first
          added = owner.lookup_defs("spare").first
          case reason
          when "missing"         then added.location = nil
          when "zero line"       then added.location = Crystal::Location.new("main.cr", 0_u8.to_i32, 1_u8.to_i32)
          when "zero column"     then added.location = Crystal::Location.new("main.cr", 1_u8.to_i32, 0_u8.to_i32)
          when "other file"      then added.location = Crystal::Location.new("extra.cr", 1_u8.to_i32, 1_u8.to_i32)
          when "same position"   then added.location = original.location
          when "overload"        then added.name = original.name
          when "missing opening" then owner.locations.try(&.clear)
          when "at opening"      then added.location = owner.locations.try(&.first?)
          when "before opening"  then added.location = Crystal::Location.new("main.cr", 1_u8.to_i32, 1_u8.to_i32)
          end
          read = Crystal::InferReuse::MethodListRead.new(owner, "methods", [original], nil, false)
          replay = Crystal::InferReuse::MethodListReplay.new([read], [added], [] of Crystal::Def)
          expect_raises(Crystal::InferReuse::Refusal, "cannot prove the declaration order of methods for Foo") do
            replay.edited(read)
          end
          read.list_of_defs.should eq([original])
        end
      end
    end
  end
end
