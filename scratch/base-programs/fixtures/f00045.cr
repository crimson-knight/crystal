module ICallable(T)
  abstract def call(foo : T)
end

module Caller
  extend ICallable(Int32)
  extend self

  def call(foo : Int32)
  end
end
