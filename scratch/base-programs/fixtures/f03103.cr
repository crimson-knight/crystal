require "prelude"

module Crystal
  def self.main_user_code(argc : Int32, argv : UInt8**)
    LibCrystalMain.__crystal_main(argc, argv)
  rescue ex
    print "error: #{ex.message}"
  end
end

class Foo
  @@x : Int32 = init

  def self.init
    @@x + 1
  end

  def self.x
    @@x
  end
end

nil
