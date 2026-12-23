require "prelude"

@[Flags]
enum Color
  Red
  Green
  Blue
end

e = Color::Red
case e
in Color
end
