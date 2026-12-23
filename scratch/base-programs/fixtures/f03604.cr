macro foo
  macro bar
    {{yield}}
  end
end

foo do
  123
end

bar
