  macro foo(x)
    {{ x.raise "OH\nNO" }}
  end

  foo(1)
