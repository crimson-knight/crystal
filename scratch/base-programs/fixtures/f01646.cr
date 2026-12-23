macro foo(x, y, **options)
  { {{x}}, {{y}}, {{options}} }
end

foo 1, w: 'a', y: true, z: "z"
