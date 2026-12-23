def foo
  return if 1 == 1
  Reference.new
end

foo.nil?
