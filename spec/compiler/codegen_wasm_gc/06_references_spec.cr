require "./spec_helper"

describe "wasm32-gc rung 06" do
  before_each { require_wasm_gc_tools }

  it "narrows nilable and unrelated reference types" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Represents a present reference distinct from a String.
      class Badge
        # Supplies the text for a badge.
        def text : String
          "badge"
        end
      end

      # Narrows a nullable reference before reading it.
      def show_badge(badge : Badge?) : Nil
        if badge
          puts badge.text
        else
          puts "absent"
        end
      end

      # Selects between two unrelated reference types.
      def show_label(label : Badge | String) : Nil
        if label.is_a?(Badge)
          puts label.text
        else
          puts label
        end
      end

      show_badge(nil)
      show_badge(Badge.new)
      show_label("text")
      show_label(Badge.new)
      CRYSTAL
    expected = "absent\nbadge\ntext\nbadge\n"
    run_managed_source(source).should eq(expected)
  end
end
