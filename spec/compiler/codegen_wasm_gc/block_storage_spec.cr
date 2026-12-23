require "./spec_helper"

private def three_yields : String
  <<-'CRYSTAL'
    def three(&)
      i = 0
      while i < 3
        yield i
        i += 1
      end
    end
    CRYSTAL
end

describe "wasm32-gc block storage" do
  before_each { require_wasm_gc_tools }

  it "resets a conditional local on each pass" do
    source = <<-CRYSTAL
      #{three_yields}
      three do |i|
        if i == 0
          x = 5
        end
        puts x.nil?
      end
      CRYSTAL
    expected = "false\ntrue\ntrue\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "stores both members of a block local union" do
    source = <<-CRYSTAL
      #{three_yields}
      three do |i|
        x = 1
        x = "text" if i == 1
        if x.is_a?(String)
          puts x
        else
          puts 0
        end
      end
      CRYSTAL
    expected = "0\ntext\n0\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "shares a write from a proc with its block" do
    source = <<-CRYSTAL
      #{three_yields}
      three do |i|
        x = i
        add = ->{ x += 10; x }
        add.call
        puts x
      end
      CRYSTAL
    run_managed_source(source).should eq("10\n11\n12\n")
  end

  it "keeps a different captured cell alive for each yield" do
    source = <<-CRYSTAL
      #{three_yields}
      list = Array(Proc(Int32)).new
      three do |i|
        x = i * 2
        list << ->{ x += 1; x }
      end
      puts list[0].call
      puts list[1].call
      puts list[2].call
      puts list[0].call
      CRYSTAL
    expected = "1\n3\n5\n2\n"
    run_managed_source(source).should eq(expected)
    run_managed_source(source, release: true).should eq(expected)
  end

  it "shares block argument writes with the proc from that pass" do
    source = <<-CRYSTAL
      #{three_yields}
      list = Array(Proc(Int32)).new
      three do |i|
        list << ->{ i += 1; i }
        i += 100
      end
      puts list[0].call
      puts list[2].call
      CRYSTAL
    run_managed_source(source).should eq("101\n103\n")
  end

  it "resets locals on reentry to an inlined method" do
    source = <<-'CRYSTAL'
      def maybe(flag : Bool, &)
        if flag
          y = 1
        end
        puts y.nil?
        yield
      end
      i = 0
      while i < 2
        maybe(i == 0) { puts i }
        i += 1
      end
      CRYSTAL
    run_managed_source(source).should eq("false\n0\ntrue\n1\n")
  end

  it "keeps one enclosing cell across ordinary while iterations" do
    source = <<-'CRYSTAL'
      list = Array(Proc(Int32)).new
      i = 0
      while i < 3
        x = i
        list << ->{ x }
        i += 1
      end
      puts list[0].call
      puts list[2].call
      CRYSTAL
    run_managed_source(source).should eq("2\n2\n")
  end

  it "resets the lexical block through two yielding methods" do
    source = <<-CRYSTAL
      #{three_yields}
      def outer(&)
        three { |i| yield i }
      end
      total = 0
      outer do |i|
        y = 7 if i == 1
        total += 1 if y
      end
      puts total
      CRYSTAL
    run_managed_source(source).should eq("1\n")
  end

  it "shares the outer block cell across nested yields and sibling procs" do
    source = <<-CRYSTAL
      #{three_yields}
      three do |row|
        total = row * 10
        read = -> { total }
        three do |column|
          add = -> { total += column }
          add.call
        end
        puts read.call
      end
      CRYSTAL
    run_managed_source(source).should eq("3\n13\n23\n")
  end

  it "keeps the yielding method and block locals with the same name separate" do
    source = <<-CRYSTAL
      #{three_yields}
      three do |index|
        i = "block"
        puts i
        puts index
      end
      CRYSTAL
    run_managed_source(source).should eq("block\n0\nblock\n1\nblock\n2\n")
  end

  it "clears an unassigned local before next leaves the block" do
    source = <<-CRYSTAL
      #{three_yields}
      three do |index|
        next if index == 1
        value = 42 if index == 0
        puts value.nil?
      end
      CRYSTAL
    run_managed_source(source).should eq("false\ntrue\n")
  end

  it "keeps a method variable live before, inside and after the block" do
    source = <<-CRYSTAL
      #{three_yields}
      def count : Nil
        total = 10
        three do |index|
          total += index
          puts total
        end
        puts total
      end
      count
      CRYSTAL
    run_managed_source(source).should eq("10\n11\n13\n13\n")
  end

  it "widens a captured argument when the block stores another type" do
    source = <<-CRYSTAL
      #{three_yields}
      three do |position|
        read = -> { position }
        puts read.call
        position = "after"
        puts read.call
      end
      CRYSTAL
    run_managed_source(source).should eq("0\nafter\n1\nafter\n2\nafter\n")
  end

  it "starts each captured conditional local at nil and retains prior cells" do
    source = <<-CRYSTAL
      #{three_yields}
      readers = Array(Proc(Bool)).new
      three do |position|
        conditional = 1 if position == 0
        readers << -> { conditional.nil? }
      end
      puts readers[1].call
      puts readers[0].call
      puts readers[2].call
      CRYSTAL
    run_managed_source(source).should eq("true\nfalse\ntrue\n")
  end

  it "keeps the same reference when yielding self" do
    source = <<-'CRYSTAL'
      class Counter
        def initialize
          @n = 0
        end
        def run(&) : Nil
          yield self
          puts @n
        end
        def add : Nil
          @n += 1
        end
      end
      Counter.new.run { |c| c.add; c.add }
      CRYSTAL
    run_managed_source(source).should eq("2\n")
  end
end
