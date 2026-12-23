abstract class Foo
  abstract def foo(src, dst)
end

class Bar < Foo
  def foo(dst, src); end
end
