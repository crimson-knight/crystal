def foo; yield; 1; end
foo do
  break if false
end
