require "prelude"

lib LibFoo
  struct Some
    x : ->
  end
end

LibFoo::Some.new.to_s
