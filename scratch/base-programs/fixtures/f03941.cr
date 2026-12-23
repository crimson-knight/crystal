require "prelude"

struct Params
  def foo
    params = [] of {String}
    params << {"foo"}
    params << {"bar"}
    params.sort! { |x, y| x[0] <=> y[0] }
    params[0][0]
  end
end

Params.new.foo
