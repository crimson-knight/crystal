require "./spec_helper"

describe "wasm32-gc rung 10" do
  before_each { require_wasm_gc_tools }

  it "keeps next and break scoped to the yielding call" do
    source = <<-'CRYSTAL'
      # Ordinary mode keeps yield and nonlocal break on the compiler path under test.

      # Yields five positions unless the caller stops early.
      def visit_positions(& : UInt8 -> Nil) : Nil
        position = 0_u8
        while position < 5_u8
          yield position
          position += 1_u8
        end
        puts "exhausted"
      end

      visit_positions do |position|
        next if position == 1_u8
        break if position == 3_u8
        puts position
      end
      puts "stopped"
      CRYSTAL
    expected = "0\n2\nstopped\n"
    run_managed_source(source).should eq(expected)
  end
end
