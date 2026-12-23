class Foo
  def a(&block)
    with self yield
  end
  def aa
  end
end
a = Foo.new
a.a { aa }
a.a { aa }
