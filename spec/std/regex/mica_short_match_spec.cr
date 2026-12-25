require "../spec_helper"

# The vendored copy of Mica's `ShortMatch` (from Mica v0.10.5, which carries
# amberframework/mica#225): the lengths it stores, the bounds it refuses and
# the outside-byte table it fills in place. Mica's own suite
# (`spec/regex/short_match_spec.cr` at the tag) covers the engine in full;
# these examples check the copy the standard library runs on.
{% if Regex::Engine.resolve.name == "Regex::MicaEngine" %}
  private def short_match_of(source : String) : Crystal::Mica::Regex::ShortMatch?
    Crystal::Mica::Regex::Expression.new(source, compile_limits: Crystal::Mica::Regex::CompileLimits::TRUSTED_PATTERN).program.plan.short_match
  end

  private def program_of(source : String) : Crystal::Mica::Regex::Program
    Crystal::Mica::Regex::Expression.new(source, compile_limits: Crystal::Mica::Regex::CompileLimits::TRUSTED_PATTERN).program
  end

  describe Crystal::Mica::Regex::ShortMatch do
    it "stores lengths as UInt16 under a bound of 512" do
      Crystal::Mica::Regex::ShortMatch::BOUND.should eq(512_u16)
      short_match_of("a{0}").should_not(be_nil).longest.should eq(0_u16)
      at_bound = short_match_of("a{512}").should_not be_nil
      at_bound.longest.should eq(512_u16)
      at_bound.shortest.should eq(512_u16)
      short_match_of("a{513}").should be_nil
    end

    it "builds from a program with lengths of 0 and 512 and refuses 513" do
      program = program_of("a")
      [0_u16, 512_u16].each do |length|
        built = Crystal::Mica::Regex::ShortMatch.new(length, [] of UInt8, length, program)
        built.longest.should eq(length)
        built.shortest.should eq(length)
      end
      expect_raises(ArgumentError, "ShortMatch longest 513 is outside 0..512") do
        Crystal::Mica::Regex::ShortMatch.new(513_u16, [] of UInt8, 0_u16, program)
      end
      expect_raises(ArgumentError, "ShortMatch shortest 513 is outside 0..512") do
        Crystal::Mica::Regex::ShortMatch.new(512_u16, [] of UInt8, 513_u16, program)
      end
    end

    it "converts Int32 lengths of 0 and 512 and refuses -1 and 513" do
      [0, 512].each do |length|
        built = Crystal::Mica::Regex::ShortMatch.new(length, [] of UInt8, length)
        built.longest.should eq(length.to_u16)
        built.shortest.should eq(length.to_u16)
      end
      expect_raises(ArgumentError, "ShortMatch longest -1 is outside 0..512") do
        Crystal::Mica::Regex::ShortMatch.new(-1, [] of UInt8)
      end
      expect_raises(ArgumentError, "ShortMatch longest 513 is outside 0..512") do
        Crystal::Mica::Regex::ShortMatch.new(513, [] of UInt8)
      end
      expect_raises(ArgumentError, "ShortMatch shortest -1 is outside 0..512") do
        Crystal::Mica::Regex::ShortMatch.new(512, [] of UInt8, -1)
      end
      expect_raises(ArgumentError, "ShortMatch shortest 513 is outside 0..512") do
        Crystal::Mica::Regex::ShortMatch.new(512, [] of UInt8, 513)
      end
    end

    it "keeps the shortest length within longest when the match state cannot be reached" do
      program = program_of("a[^\\s\\S]")
      never = Crystal::Mica::Regex::ShortMatch.analyze(program).should_not be_nil
      never.shortest.should eq(never.longest)
      never.shortest.should be <= Crystal::Mica::Regex::ShortMatch::BOUND
      never.skips_short_stretches?.should be_false
    end

    it "fills all 256 table entries in place, clearing exactly the bytes the program reads" do
      program = program_of("[\\x00b-d\\x7F]")
      [false, true].each do |prefill|
        table = StaticArray(Bool, 256).new(prefill)
        Crystal::Mica::Regex::ShortMatch.fill_outside_bytes(program, table.to_unsafe)
        expected = Array(Bool).new(256) { |byte| !(byte == 0x00 || 0x62 <= byte <= 0x64 || byte == 0x7F) }
        table.to_a.should eq(expected)
        Crystal::Mica::Regex::ShortMatch.outside_bytes(program).to_a.should eq(expected)
      end
    end

    it "skips short stretches only from SKIP_SHORTEST bytes with an outside byte" do
      short_match_of("a{3}").should_not(be_nil).skips_short_stretches?.should be_false
      at = short_match_of("a{4}").should_not be_nil
      at.shortest.should eq(4_u16)
      at.skips_short_stretches?.should be_true
    end
  end
{% end %}
