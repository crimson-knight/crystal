module ICallable(T)
  abstract def call(foo : T)
end

module Moo
  def call(foo : Int32)
  end
end

module Caller
  extend ICallable(Int32)
  extend Moo
end
