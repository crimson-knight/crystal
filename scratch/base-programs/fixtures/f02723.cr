abstract class Base; end

class A < Base; end

class B < Base; end

class C < Base; end

def foo(x : A | B)
end

el = A.new.as(Base)
if el.is_a?(A) || el.is_a?(B)
  while false
    break
  end

  foo(el)
end
