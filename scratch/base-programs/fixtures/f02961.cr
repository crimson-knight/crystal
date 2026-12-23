require "prelude"

module CastSpecMoo
  def moo
    2
  end
end

class CastSpecFoo
end

class CastSpecBar < CastSpecFoo
  include CastSpecMoo

  def bar
    1
  end
end

class CastSpecBaz < CastSpecBar
end

class CastSpecBan < CastSpecFoo
  include CastSpecMoo
end

a = CastSpecBar.new || CastSpecFoo.new || CastSpecBaz.new || CastSpecBan.new
m = a.as(CastSpecMoo)
m.moo
