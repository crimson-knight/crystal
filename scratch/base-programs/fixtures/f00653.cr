class Foo
  CONSTANT = true
end

class Bar < Foo
end

Bar::CONSTANT
