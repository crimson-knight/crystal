macro foo
  {{yield}}
end

foo do
  CONST = 123
end

CONST
