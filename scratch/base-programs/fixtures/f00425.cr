a = 1 || 'a'

case {a, a, a}
in {Int32, Int32, Int32}
in {Int32, Char, Int32}
in {Int32, Char, Char}
in {Char, Int32, Int32}
in {Char, Char, Int32}
in {Char, Char, Char}
end
