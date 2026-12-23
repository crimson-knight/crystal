class Foo(M)
end

class Bar(N) < Foo(N)
  def t
    {{ M == 1 ? 'a' : "" }}
  end
end

Bar(1).new.t
