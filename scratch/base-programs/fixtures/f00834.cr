annotation Ann
end

macro gen_type
  class Foo; end
end

# Some description
@[Ann]
gen_type
