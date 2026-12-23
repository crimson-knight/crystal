module Mxx; end
module Nxx; end
class Axx; include Mxx; end
class Bxx; include Nxx; end
class Cxx; include Mxx; include Nxx; end
class Dxx < Axx; include Nxx; end
class Exx < Bxx; include Mxx; end
