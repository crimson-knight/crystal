# crystal: strict

# Each source has the same observation and a different trigger. Keep the
# declaration between the definition of the hook and its execution.
module MethodListHook
  # Both CLI routes take their cold and warm transitions from the same
  # rows as the in-process walk and solver.
  LIST_OF_HELPER_CASES = File.read(File.join(__DIR__, "../../compiler/infer_reuse/macro_body_cases.tsv"))
    .lines.select(&.starts_with?("helper\t")).map(&.split('\t'))

  HELPER_READER = <<-CRYSTAL
    require "./helper"
    class BeforeTool
      def left : Int32
        3
      end
    end
    class AfterTool
      def right : Int32
        4
      end
    end
    macro read_around_tool
      puts {{ BeforeTool.methods.first.body }}
      puts {{ run("./compile_number") }}
      puts {{ AfterTool.methods.first.body }}
    end
    read_around_tool
    puts Helper.value
    CRYSTAL

  # Compiles a separate caller so only the helper is already in the
  # cache when the build server or saved session first sees main.cr.
  def self.prepare_helper(directory : String, warm : Bool) : Nil
    File.write(File.join(directory, "compile_number.cr"), "puts 7\n")
    return unless warm

    File.write(File.join(directory, "seed.cr"), %(puts {{ run("./compile_number") }}\n))
    env = {"CRYSTAL_CACHE_DIR" => File.join(directory, "cache")}
    result = capture_result_within([crystal, "build", "--no-codegen", "--stats", "seed.cr"], env: env, chdir: directory)
    check_helper_cache(result, false)
  end

  # The compiler reports the path and whether a real compilation ran.
  def self.check_helper_cache(result : Process::Result, warm : Bool) : Nil
    result.should be_success
    lines = result.output.lines.select(&.includes?("compile_number.cr: "))
    lines.size.should eq(1_u8), result.output
    lines.first.includes?("reused previous compilation").should eq(warm), result.output
  end

  INHERITED = {"inherited", "class Watch", "class Kid < Watch\nend"}

  LIST_OF_TRIGGERS = {
    INHERITED,
    {"included", "module Watch", "class Kid\n  include Watch\nend"},
    {"extended", "module Watch", "class Kid\n  extend Watch\nend"},
  }

  LIST_OF_OBSERVERS = LIST_OF_TRIGGERS + { {"plain", "", ""} }

  BOTH_NAMES = "{{ Base.methods.first.name.stringify }}\n    puts {{ Base.methods.last.name.stringify }}"

  # A struct gets a local initialize at its opening, after user methods.
  # A read during inference sees the completed declaration table.
  EMPTY_STRUCT = <<-CRYSTAL
    struct Base
    end
    class Runner
      def go : Nil
        puts {{ Base.methods.first.name.stringify }}
      end
    end
    Runner.new.go
    CRYSTAL

  STRUCT_WITH_METHOD = EMPTY_STRUCT.sub("struct Base\n", "struct Base\n  def a : UInt8\n    1_u8\n  end\n")

  COPY_SOURCE = <<-CRYSTAL
    class Watch
      macro inherited
        OBSERVED = {{ Target.methods.first.name.stringify }}
      end
    end
    class Target
      class Source
        def copied : UInt8
          1_u8
        end
      end
      {{ Source.methods.first }}
    end
    class Child < Watch
    end
    puts Child::OBSERVED
    CRYSTAL

  GENERIC_SOURCE = <<-CRYSTAL
    class Watch
      macro inherited
        ANSWER = {{ Reader.has_method?("spot") }}
      end
    end
    class ObservationParent(T)
      def spot : UInt8
        1_u8
      end
    end
    class Reader < ObservationParent(UInt8)
    end
    class Child < Watch
    end
    puts Child::ANSWER
    CRYSTAL

  MISSING_SOURCE = <<-CRYSTAL
    class ObservationBox
      macro method_missing(call)
        1_u8
      end
      def go : UInt8
        1_u8
      end
      def observe : String
        {{ ObservationBox.methods.last.name.stringify }}
      end
    end
    box = ObservationBox.new
    box.go
    puts box.observe
    CRYSTAL

  EMIT_SOURCE = <<-CRYSTAL
    class Watch
      macro inherited
        {{ Base.methods.first }}
      end
    end
    class Base
      def a : UInt8
        1_u8
      end
    end
    class Child < Watch
    end
    puts Child.new.a
    CRYSTAL

  JOINED_SOURCE = EMIT_SOURCE.sub("Base.methods.first", %q(Base.methods.join("\n").id))
  TEXT_SOURCE   = EMIT_SOURCE.sub("{{ Base.methods.first }}", %q(OBSERVED = {{ Base.methods.stringify }}))
    .sub("Child.new.a", %q(Child::OBSERVED.includes?("2_u8")))
  INTERPOLATED_SOURCE = TEXT_SOURCE.sub("Base.methods.stringify", %q("#{Base.methods.first}"))

  EQUAL_SOURCE = <<-CRYSTAL
    class LeftEq
      def secret : String
        "first"
      end
    end
    class RightEq
      def secret : String
        "second"
      end
    end
    puts {{ LeftEq.methods.first == RightEq.methods.first }}
    CRYSTAL
  UNEQUAL_SOURCE = EQUAL_SOURCE.sub(" == ", " != ")
  EQUAL_CHECK    = EQUAL_SOURCE.sub("puts {{ LeftEq.methods.first == RightEq.methods.first }}",
    %q({% if LeftEq.methods.first == RightEq.methods.first %}{% raise "same def body" %}{% end %}) + "\nputs \"ok\"")
  UNEQUAL_CHECK      = EQUAL_CHECK.sub(" == ", " != ").sub("same def body", "changed def body")
  INTERPOLATED_CHECK = <<-'CRYSTAL'
    class SourceInterp
      def secret : String
        "v1"
      end
    end
    {% if "#{SourceInterp.methods.first}".includes?("v2") %}{% raise "macro saw v2" %}{% end %}
    puts "ok"
    CRYSTAL

  private def self.hook_error(label : String, test : String) : {String, String, String, String}
    source = <<-CRYSTAL
      class Witness
        def secret : String
          "v2"
        end
      end
      class Subject
        macro method_added(item)
          {% if #{test} %}{% raise "hook #{label}" %}{% end %}
        end
        def secret : String
          "v1"
        end
      end
      puts "ok"
      CRYSTAL
    {"hook-#{label}", source, source.sub(%q("v1"), %q("v2")), "hook #{label}"}
  end

  HOOK_SOURCE = <<-'CRYSTAL'
    class Base
      macro method_added(m)
        OBSERVED = {{ "#{m}" }}
      end
      def a : UInt8
        1_u8
      end
    end
    puts Base::OBSERVED.includes?("2_u8")
    CRYSTAL
  HOOK_NAME = HOOK_SOURCE.sub(%q("#{m}"), "m.name.stringify")
    .sub(%q(.includes?("2_u8")), "\nputs Base.new.a")

  CURRENT_SOURCE = <<-'CRYSTAL'
    macro inspect_current
      {{ "#{@def}".includes?("2_u8") }}
    end
    class ReadSelf
      def a
        amount = 1_u8
        inspect_current
      end
    end
    puts ReadSelf.new.a
    CRYSTAL
  CURRENT_NAME = CURRENT_SOURCE.sub(%q("#{@def}".includes?("2_u8")), "@def.name.stringify")

  # The hook must be rechecked even when its expansion reads only a name.
  # A name-only read of the current method has no such dependency.
  LIST_OF_HEADER_EDITS = {
    {"hook-name", HOOK_NAME, "a\n1\n", "a\n2\n", false},
    {"current-name", CURRENT_NAME, "a\n", "a\n", true},
  }

  LIST_OF_MACRO_EDITS = {
    {"hook-output", HOOK_SOURCE},
    {"hook-container", HOOK_SOURCE.sub(%q("#{m}"), "[m].stringify")},
    {"hook-alias", HOOK_SOURCE.sub(%q("#{m}"), %q([@caller.first.args.first].join("|")))},
    {"current-body", CURRENT_SOURCE},
  }.map do |label, source|
    {label, source, source.sub("1_u8", "2_u8"), "false\n", "true\n"}
  end

  LIST_OF_BODY_ERRORS = {
    hook_error("eq", "item == Witness.methods.first"),
    hook_error("neq", "!(item != Witness.methods.first)"),
    hook_error("interp", %q("#{item}".includes?("v2"))),
    hook_error("join", %q([item].join("|").includes?("v2"))),
    {"equal", EQUAL_CHECK, EQUAL_CHECK.sub(%q("first"), %q("second")), "same def body"},
    {"unequal", UNEQUAL_CHECK.sub(%q("second"), %q("first")), UNEQUAL_CHECK, "changed def body"},
    {"interpolated", INTERPOLATED_CHECK, INTERPOLATED_CHECK.sub(%q("v1"), %q("v2")), "macro saw v2"},
  }

  # The caller reads the emitted body at runtime. Inspecting it from a
  # second macro would mask a missing dependency in the first expansion.
  LIST_OF_DECLARATION_EDITS = {
    {"copied-site", COPY_SOURCE, COPY_SOURCE.sub("  {{ Source", "  def a : UInt8\n    2_u8\n  end\n  {{ Source"), "copied\n", "a\n"},
    {"generic-table", GENERIC_SOURCE, GENERIC_SOURCE.sub("  def spot : UInt8\n    1_u8\n  end\n", ""), "true\n", "false\n"},
    {"late-method", MISSING_SOURCE, MISSING_SOURCE.sub("def go : UInt8\n    1_u8", "def go : UInt8\n    ghost"), "observe\n", "ghost\n"},
    {"emitted-body", EMIT_SOURCE, EMIT_SOURCE.sub("1_u8", "2_u8"), "1\n", "2\n"},
    {"joined-body", JOINED_SOURCE, JOINED_SOURCE.sub("1_u8", "2_u8"), "1\n", "2\n"},
    {"list-text", TEXT_SOURCE, TEXT_SOURCE.sub("1_u8", "2_u8"), "false\n", "true\n"},
    {"interpolated-text", INTERPOLATED_SOURCE, INTERPOLATED_SOURCE.sub("1_u8", "2_u8"), "false\n", "true\n"},
    {"equal-right", EQUAL_SOURCE, EQUAL_SOURCE.sub(%q("second"), %q("first")), "false\n", "true\n"},
    {"unequal-right", UNEQUAL_SOURCE, UNEQUAL_SOURCE.sub(%q("second"), %q("first")), "true\n", "false\n"},
  }

  # An observed change at the other end could force a full build and
  # conceal an incorrect answer for this end of the list.
  def self.single_sources(hook : String, owner : String, trigger : String, is_first : Bool) : {String, String, String}
    endpoint = is_first ? "first" : "last"
    ordered_sources(hook, owner, trigger, "{{ Base.methods.#{endpoint}.name.stringify }}")
  end

  # Both spellings are source identifiers a user can see in the output.
  def self.literal_sources(is_first : Bool) : {String, String}
    original, before, after = single_sources(*INHERITED, is_first)
    changed = is_first ? before : after
    {original.sub("other", "phase__temp_7"), changed.sub("other", "phase__temp_7").sub("spare", "phase__temp_8")}
  end

  private def self.template(hook : String, owner : String, trigger : String, observation : String) : String
    return "class Base\n\nend\nputs #{observation}\nputs 11\n" if hook == "plain"
    source(hook, owner, trigger, observation)
  end

  # The original method, then one insertion on each side of it.
  def self.ordered_sources(hook : String, owner : String, trigger : String, observation : String = BOTH_NAMES) : {String, String, String}
    existing = "  def other; 1_u8; end\n"
    added = "  def spare; 2_u8; end\n"
    original = template(hook, owner, trigger, observation).sub("class Base\n\n", "class Base\n#{existing}")
    {original, original.sub(existing, added + existing), original.sub(existing, existing + added)}
  end

  # The surviving overload becomes the first declaration of a, after b.
  def self.overload_sources(hook : String, owner : String, trigger : String) : {String, String}
    earlier = "  def a(value : UInt8) : UInt8\n    1_u8\n  end\n"
    later = "  def b : UInt8\n    2_u8\n  end\n  def a(value : String) : UInt8\n    3_u8\n  end\n"
    original = template(hook, owner, trigger, BOTH_NAMES).sub("class Base\n\n", "class Base\n#{earlier}#{later}")
    {original, original.sub(earlier, "")}
  end

  # Removing the union changes which of two incomparable overloads is
  # first. An emitted definition also changes what a later macro sees.
  def self.first_definition_sources(is_emitted : Bool) : {String, String, String, String}
    union = "  def a(value : Int32 | String) : UInt8\n    1_u8\n  end\n"
    float = "  def a(value : Float64) : UInt8\n    2_u8\n  end\n"
    integer = "  def a(value : Int32) : UInt8\n    3_u8\n  end\n"
    observation = is_emitted ? "{{ Base.methods.first }}" : "puts {{ Base.methods.first.stringify }}"
    report = is_emitted ? "puts {{ Kid.methods.first.stringify }}\n" : ""
    original = "class Watch\n  macro inherited\n    #{observation}\n  end\nend\n" \
               "class Base\n#{union}#{float}#{integer}end\nclass Kid < Watch\nend\n#{report}puts 11\n"
    {original, original.sub(union, ""), "def a(value : Int32) : UInt8\n  3_u8\nend\n11\n", "def a(value : Float64) : UInt8\n  2_u8\nend\n11\n"}
  end

  # Removing the middle declaration changes the last definition too.
  def self.last_definition_sources : {String, String, String, String}
    float = "  def a(value : Float64) : UInt8\n    1_u8\n  end\n"
    union = "  def a(value : Int32 | String) : UInt8\n    2_u8\n  end\n"
    boolean = "  def a(value : Bool) : UInt8\n    3_u8\n  end\n"
    integer = "  def a(value : Int32) : UInt8\n    4_u8\n  end\n"
    original = "class Base\n#{float}#{union}#{boolean}#{integer}end\nputs {{ Base.methods.last.stringify }}\nputs 11\n"
    {original, original.sub(union, ""), "def a(value : Bool) : UInt8\n  3_u8\nend\n11\n", "def a(value : Int32) : UInt8\n  4_u8\nend\n11\n"}
  end

  # The first edit can reuse the program. The second starts reading the
  # method table that the earlier edit changed.
  def self.later_sources : {String, String, String}
    original = <<-CRYSTAL
      class Base
        def other; 1_u8; end
      end
      macro first_name
        {{ Base.methods.first.name.stringify }}
      end
      class Reader
        def selected : String
          "initial"
        end
      end
      puts Reader.new.selected
      CRYSTAL
    added = original.sub("  def other", "  def spare; 2_u8; end\n  def other")
    {original, added, added.sub(%("initial"), "first_name")}
  end

  # One registration per execution. A second edit can expose a mutation
  # from an earlier replay even when that replay wrote no text.
  def self.registration_sources(is_hook : Bool) : {String, String, String}
    register = "{% REG << @type.name if Base.methods.size < 99 %}"
    definition = is_hook ? "class Watch\n  macro inherited\n    #{register}\n  end\nend\n" : ""
    trigger = is_hook ? "class Kid < Watch\nend" : register.sub("@type.name", %("entry"))
    original = <<-CRYSTAL
      REG = [] of Nil
      #{definition}class Base
        def other; 1_u8; end
      end
      #{trigger}
      macro reg_size
        {{ REG.size }}_u16
      end
      class Runner
        def go : UInt16
          1000_u16
        end
      end
      puts Runner.new.go
      CRYSTAL
    added = original.sub("  def other", "  def spare; 2_u8; end\n  def other")
    {original, added, added.sub("1000_u16", "reg_size")}
  end

  # The blank line in Base is where each test inserts its methods.
  def self.source(hook : String, owner : String, trigger : String, observation : String = "{{ Base.methods.size }}") : String
    <<-CRYSTAL
      #{owner}
        macro #{hook}
          puts #{observation}
        end
      end
      class Base

      end
      #{trigger}
      puts 11
      CRYSTAL
  end
end
