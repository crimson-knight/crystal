class Parent
  def a
    1
  end
end

module Mod2
  def a
    'a'
  end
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
