require "prelude"

class CastSpecFoo
end

class CastSpecBar < CastSpecFoo
  def bar
    1
  end
end

class CastSpecBaz < CastSpecBar
end

a = CastSpecBar.new || CastSpecFoo.new || CastSpecBaz.new
b = a.as(CastSpecBar)
b.bar
