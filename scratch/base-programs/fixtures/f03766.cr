def foo
  if 1 == 2
    {name: "Foo", age: 20}
  else
    # Here the compiler should reorder the values to match
    # those of the tuple above
    {age: 40, name: "Bar"}
  end
end

foo[:name]
