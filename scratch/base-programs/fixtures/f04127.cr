class Parent
  def a
    1
  end
end

module Mod(T)
  def a
    super
  end
end

class Child < Parent
  include Mod(Int32)
end

Child.new.a
