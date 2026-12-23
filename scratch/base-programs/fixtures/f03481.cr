class Base; end
class Base1 < Base; end
class Base2 < Base; end
class Base3 < Base; end

Base1.new.is_a?(Base1 | Base2) && Base2.new.is_a?(Base1 | Base2)
