module Mxx(T); end
module Nxx; end
class Axx; include Mxx(Int32); end
class Bxx; include Nxx; end
class Cxx; include Mxx(Int32); include Nxx; end
class Dxx < Axx; include Nxx; end
class Exx < Bxx; include Mxx(Int32); end
