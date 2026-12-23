def foo
  return nil if 1 == 1
  Reference.new
end

foo.nil?
