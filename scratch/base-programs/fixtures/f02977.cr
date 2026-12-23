class Class
  def name : String
    {{ @type.name.stringify }}
  end
end

class Super
end

module Mixin
end

class A < Super
  include Mixin
end

class B < Super
  include Mixin
end

a = A.new.as(Super)
if a.is_a?(Mixin)
  a.class.name
else
  "Nope"
end
