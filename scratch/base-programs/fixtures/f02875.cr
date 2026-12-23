def run_callbacks(&block : -> Int32 | String)
  block.call
end

f = run_callbacks { "foo" }
if f.is_a?(String)
  f
else
  "oops"
end
