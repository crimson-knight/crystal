class Base; end
class Base1 < Base; end
class Base2 < Base; end
class Base3 < Base; end

Base3.new.is_a?(Base1 | Base2)
