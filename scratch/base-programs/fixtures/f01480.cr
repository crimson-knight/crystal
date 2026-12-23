lib Lib
  fun bar(c : Char)
end

class Foo
  def value=(@value : Int32 | Char)
  end

  def value
    @value
  end
end

def foo(x)
  x.value = 'a'
  Lib.bar x.value
end

f = Foo.new
foo(f)

f.value = 1
