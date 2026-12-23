module Mod
  def a
    super
  end
end

class Child
  include Mod
end

Child.new.a
