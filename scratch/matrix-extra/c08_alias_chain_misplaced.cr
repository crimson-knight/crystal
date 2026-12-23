module App
  alias Limits = Crystal::MethodBounds
  alias Rules = Limits
end
@[App::Rules(x: 1..2)]
SIZE = 1
puts SIZE
