macro foo(name, *args)
  {{args.size}}
end

foo bar, 1, 1, 1
