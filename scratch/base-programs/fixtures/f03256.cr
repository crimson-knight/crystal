module Greeter
  abstract def greet : Int32
end

class Plain
  include Greeter

  # Not a literal, so the def gets a function of its own.
  def greet : Int32
    value = 1
    value
  end
end

class NeverMade
  include Greeter

  def greet : Int32
    only_through_never_made
  end

  def only_through_never_made : Int32
    value = 2
    value
  end
end

