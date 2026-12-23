macro foo
  {{yield}}
end

foo do
  1 + 'a'
end
