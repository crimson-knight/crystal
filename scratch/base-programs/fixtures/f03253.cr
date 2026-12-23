def foo
  yield({1, while true; end})
end

foo { |a, b| }
