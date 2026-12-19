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
