FOO = 2.5

class Bar
  FOO = 1

  def foo
    ::FOO
  end
end

Bar.new.foo
