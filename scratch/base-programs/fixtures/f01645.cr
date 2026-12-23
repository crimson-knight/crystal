macro foo(*args, **options)
  { {{args}}, {{options}} }
end

foo 1, 'a', x: "foo", y: true
