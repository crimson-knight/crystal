require "prelude"

enum Color
  Red
  Green
  Blue
end

e = Color::Red
case e
in .red?
in .green?
in .blue?
end
