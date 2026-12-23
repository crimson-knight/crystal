macro test
  {{@caller.size == 1 ? 1 : 'f'}}
end

test
