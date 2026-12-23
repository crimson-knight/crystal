require "./spec_helper"

describe "wasm32-gc rung 05" do
  before_each { require_wasm_gc_tools }

  it "selects the override through a base reference" do
    source = <<-'CRYSTAL'
      # crystal: strict
      # Supplies the default label for a view.
      class View
        # Returns the text displayed by this view.
        def label : String
          "view"
        end
      end

      # Specializes a label through a base reference.
      class Button < View
        @[Override]
        def label : String
          "button"
        end
      end

      # Calls the implementation selected by the runtime type.
      def display(view : View) : Nil
        puts view.label
      end

      display(View.new)
      display(Button.new)
      CRYSTAL
    expected = "view\nbutton\n"
    run_managed_source(source).should eq(expected)
  end
end
