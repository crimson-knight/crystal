module Mxx(T); end
module Nxx(T); end
class Axx; include Mxx(Int32); end
class Bxx; include Nxx(Int32); end
class Cxx; include Mxx(Int32); include Nxx(Int32); end
class Dxx < Axx; include Nxx(Int32); end
class Exx < Bxx; include Mxx(Int32); end
class Fxx; include Mxx(Int32); include Nxx(Char); end
class Gxx; include Mxx(Char); include Nxx(Int32); end
