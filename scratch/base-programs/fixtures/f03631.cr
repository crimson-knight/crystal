macro foo
  a = {{yield}}
end

a = 0
foo do
  1
  2
end
a
