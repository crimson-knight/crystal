require "prelude"

macro foo
  %foo = 42
  <<-FOO
    #{ %foo }
  FOO
end

foo
