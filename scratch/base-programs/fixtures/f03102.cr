require "prelude"

class Pattern
  @@A = "asdf"
  A = "#{@@A}gh"
end

Pattern::A
