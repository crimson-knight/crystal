class Foo(T)
  private def self.new
    super
  end
end

Foo(String).new
