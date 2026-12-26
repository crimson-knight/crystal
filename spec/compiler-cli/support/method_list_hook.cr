# crystal: strict

# Each source has the same observation and a different trigger. Keep the
# declaration between the definition of the hook and its execution.
module MethodListHook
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

  # The caller reads the emitted body at runtime. Inspecting it from a
  # second macro would mask a missing dependency in the first expansion.
  LIST_OF_DECLARATION_EDITS = {
    {"copied-site", COPY_SOURCE, COPY_SOURCE.sub("  {{ Source", "  def a : UInt8\n    2_u8\n  end\n  {{ Source"), "copied\n", "a\n"},
    {"generic-table", GENERIC_SOURCE, GENERIC_SOURCE.sub("  def spot : UInt8\n    1_u8\n  end\n", ""), "true\n", "false\n"},
    {"late-method", MISSING_SOURCE, MISSING_SOURCE.sub("def go : UInt8\n    1_u8", "def go : UInt8\n    ghost"), "observe\n", "ghost\n"},
    {"emitted-body", EMIT_SOURCE, EMIT_SOURCE.sub("1_u8", "2_u8"), "1\n", "2\n"},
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
