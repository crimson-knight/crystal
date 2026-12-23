a = 1 || 'a'
b = 1 || 'a'

case {a, b}
in {Int32, Char}
in {Int32, Int32}
in {Char, Int32}
in {Char, Char}
end
