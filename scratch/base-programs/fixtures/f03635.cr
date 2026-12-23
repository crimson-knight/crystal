macro foo
  {{@def.name.stringify}}
end

def bar
  foo
end

bar
