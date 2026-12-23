struct Int
  def bar
    1 || 'a'
  end
end

foo = 1

case {foo.bar, foo.bar}
in {Int32, Char}
in {Int32, Int32}
in {Char, Int32}
in {Char, Char}
end
