require "../spec_helper"
require "../support/tempfile"

def compiler_datapath(*components)
  File.join("spec", "compiler", "data", *components)
end

# Makes the example pending on LLVM 16 and earlier, where the compiler keeps a
# module in one piece (`LLVM::Module#plan_partitions` returns `nil` there). It
# ends by itself on LLVM 17. Name the example in spec/compiler/needs_llvm_17.txt.
def needs_module_splitting(file : String = __FILE__, line : Int32 = __LINE__) : Nil
  {% if LibLLVM::IS_LT_170 %}
    pending!("needs LLVM 17 or later: the compiler splits no module before it", file, line)
  {% end %}
end
