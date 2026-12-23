module Axx; end
module Bxx(T); include Axx; end
class Cxx; include Bxx(Int32); end
