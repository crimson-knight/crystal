require "prelude"

macro foo
  42
end

hash = {foo => foo}
hash[foo]
