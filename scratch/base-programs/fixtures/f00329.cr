def foo
  yield({""})
end

i = 1
foo do |(i)|

end
i
