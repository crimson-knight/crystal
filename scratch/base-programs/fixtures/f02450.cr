class Parent
  def a
    1
  end
end

module Mod2
end

module Mod
  def a
    super
  end
end

class Child < Parent
  include Mod2
  include Mod
end

Child.new.a
