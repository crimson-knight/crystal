abstract class Base
end

class Gen(T) < Base
  def valid? : Bool
    # true
  end
end

class Other < Base
  def valid?
    true
  end
end

x = Pointer(Base).malloc(1)
x.value.valid?

Gen(String).new
