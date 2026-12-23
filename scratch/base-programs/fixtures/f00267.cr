def foo
  yield
end

foo do
  alias A = Int32
end
