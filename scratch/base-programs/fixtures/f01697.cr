macro test(num)
  {{@caller.first.args[0] == 1 ? 1 : 'f'}}
end

{test(1), test(2)}
