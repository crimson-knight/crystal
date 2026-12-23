require "prelude"

module Foo; end

abstract class BaseError < Exception; end
class Ex2 < BaseError; end

class Ex1 < BaseError
  include Foo
end

x = 0
begin
  raise Ex1.new
rescue Foo | BaseError
  x = 1
end
x
