abstract class Base
  abstract def method
end

class Sub < Base
  def method
    super
  end
end

Sub.new.method
