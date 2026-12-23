require "prelude"

def blah
  1
end

b = {"a" => ->blah}
b["a"].call
