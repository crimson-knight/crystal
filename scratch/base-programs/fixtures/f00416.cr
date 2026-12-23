require "prelude"

enum Color
  Red
  Green
  Blue
end

def foo
  Color::Red
end

case foo
in .red?
in .green?
in .blue?
end
