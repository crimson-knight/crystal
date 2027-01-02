require "./spec_helper"

describe "wasm32-gc rung 12" do
  before_each { require_wasm_gc_tools }

  it "keeps an uncaught message on stderr and terminates after ensure" do
    source = <<-'CRYSTAL'
      begin
        puts "before"
        raise "uncaught message"
      ensure
        puts "cleanup"
      end
      CRYSTAL
    run_managed_source(source, exit_code: 1_u8, error_text: "uncaught message\n").should eq("before\ncleanup\n")
  end

  it "runs ensure on normal and rescued paths" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Exercises cleanup after a normal return and a caught exception.
      def render(should_raise : Bool) : Nil
        raise "missing view" if should_raise
        puts "rendered"
      rescue error : Exception
        puts error.message
      ensure
        puts "cleanup"
      end

      render(false)
      render(true)
      CRYSTAL
    expected = "rendered\ncleanup\nmissing view\ncleanup\n"
    run_managed_source(source).should eq(expected)
  end
end
