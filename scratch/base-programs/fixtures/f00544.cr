require "prelude"

abstract struct Base; end
struct A < Base; end
struct B < Base; end
abstract struct Gen(T) < Base; end
struct C < Gen(Int32); end

[A, B].each &.new

1
