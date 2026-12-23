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
begin
  a.as(CastSpecBaz)
  false
rescue ex
  ex.message.not_nil!.includes?("Cast from CastSpecBar to CastSpecBaz failed") && (ex.class == TypeCastError)
end
