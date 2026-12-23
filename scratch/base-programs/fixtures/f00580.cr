class Foo(T)
  @@x = 0

  def self.inc
    @@x += 1
    @@x
  end
end

Foo(Int32).inc
