class Foo
  @foo = 42

  def initialize(&block : -> Int32)
    @foo = yield
  end
end

Foo.new { 42u32 }
