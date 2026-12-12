#include <llvm/Config/llvm-config.h>
#include <llvm/ADT/DenseMap.h>
#include <llvm/ADT/STLExtras.h>
#include <llvm/ADT/StringExtras.h>
#include <llvm/ADT/StringSet.h>
#include <llvm/Bitcode/BitcodeReader.h>
#include <llvm/Bitcode/BitcodeWriter.h>
#include <llvm/IR/Module.h>
#include <llvm/IR/IRBuilder.h>
#include <llvm/IR/IntrinsicInst.h>
#include <cmath>
#include <cstring>
#include <functional>
#include <llvm/MC/MCAsmInfo.h>
#include <llvm/Support/CodeGen.h>
#include <llvm/Support/CommandLine.h>
#include <llvm/Support/MemoryBuffer.h>
#include <llvm/Support/raw_ostream.h>
#include <llvm/Target/TargetMachine.h>
#include <llvm/Transforms/Utils/Cloning.h>
#if LLVM_VERSION_MAJOR >= 17
#include <llvm/Support/BLAKE3.h>
#include <llvm/TargetParser/Triple.h>
#else
#include <llvm/ADT/Triple.h>
#endif
#include <llvm-c/TargetMachine.h>

using namespace llvm;

typedef struct LLVMOpaqueExtPartitionPlan *LLVMExtPartitionPlanRef;

#define LLVM_VERSION_GE(major, minor) \
  (LLVM_VERSION_MAJOR > (major) || LLVM_VERSION_MAJOR == (major) && LLVM_VERSION_MINOR >= (minor))

#if !LLVM_VERSION_GE(9, 0)
#include <llvm/IR/DIBuilder.h>
#endif

#if LLVM_VERSION_GE(16, 0)
#define makeArrayRef ArrayRef
#endif

#if !LLVM_VERSION_GE(18, 0)
typedef struct LLVMOpaqueOperandBundle *LLVMOperandBundleRef;
DEFINE_SIMPLE_CONVERSION_FUNCTIONS(OperandBundleDef, LLVMOperandBundleRef)
#endif

namespace {

void LLVMExtSetCommandLineOptionIfPresent(const char *name,
                                          const char *value = nullptr) {
  auto &options = cl::getRegisteredOptions();
  auto it = options.find(name);
  if (it == options.end())
    return;

  auto *option = it->second;
  StringRef arg_name = option->ArgStr;
  StringRef arg_value = value ? StringRef(value) : StringRef();
  (void)option->addOccurrence(0, arg_name, arg_value);
}

void LLVMExtEnableLegacyWasmExceptionHandlingOptions() {
  LLVMExtSetCommandLineOptionIfPresent("wasm-enable-eh");

  auto &options = cl::getRegisteredOptions();
  if (options.find("wasm-use-legacy-eh") != options.end()) {
    LLVMExtSetCommandLineOptionIfPresent("wasm-use-legacy-eh");
  } else if (options.find("wasm-enable-exnref") != options.end()) {
    LLVMExtSetCommandLineOptionIfPresent("wasm-enable-exnref", "false");
  }
}

#if LLVM_VERSION_MAJOR >= 17
// Gives the local definitions of a module that is emitted as several objects
// the names and the linkage they need so that one object can refer to what
// another one defines (see `LLVMExtSplitModuleToBitcode` for the rules).
class LinkPromoter {
public:
  explicit LinkPromoter(const Module &module)
      // A leading \1 asks the mangler to keep the name as written, without
      // the `_` global prefix Mach-O adds, so the promoted name starts with
      // `l`.
      : private_prefix(Triple(module.getTargetTriple()).isOSBinFormatMachO()
                           ? "\1l__crystal_private."
                           : "__crystal_private.") {}

  // Renames a local definition whose name could meet another object's
  // symbol in the link.
  void rename(GlobalValue &value) const {
    if (value.isDeclaration() || !value.hasLocalLinkage())
      return;
    // A promoted name is used by these objects alone, so it is mangled as
    // usual (apart from the Mach-O prefix above) even if the local's name
    // asked the mangler to keep it as written.
    StringRef name = value.getName();
    if (name.starts_with("\1"))
      name = name.drop_front(1);
    if (value.hasPrivateLinkage() || isa<GlobalVariable>(value)) {
      value.setName(private_prefix + (name.empty() ? StringRef("unnamed") : name));
      return;
    }
    bool keeps_its_name = !name.empty() && !name.starts_with("__crystal_") &&
                          !llvm::all_of(name, is_plain_symbol_character);
    if (keeps_its_name)
      return;
    value.setName(Twine("__crystal_local.") + (name.empty() ? StringRef("unnamed") : name));
  }

  // Makes a local definition external and hidden, and names an unnamed one.
  static void externalize(GlobalValue &value) {
    if (value.hasLocalLinkage()) {
      value.setLinkage(GlobalValue::ExternalLinkage);
      value.setVisibility(GlobalValue::HiddenVisibility);
    }
    if (!value.hasName())
      value.setName("__llvmsplit_unnamed");
  }

  // Renames and then externalizes *value*.
  void promote(GlobalValue &value) const {
    rename(value);
    externalize(value);
  }

private:
  static bool is_plain_symbol_character(char character) {
    return isAlnum(character) || character == '_' || character == '.' ||
           character == '$';
  }

  StringRef private_prefix;
};

// Calls `callback` with every global value that `constant` refers to,
// looking through constant expressions and aggregates (but not through
// global variables' initializers). `visited` keeps a constant from being
// looked into twice.
template <typename Callback>
void LLVMExtForEachGlobalIn(const Constant *constant,
                            SmallPtrSetImpl<const Constant *> &visited,
                            Callback &&callback) {
  if (auto *value = dyn_cast<GlobalValue>(constant)) {
    callback(const_cast<GlobalValue *>(value));
    return;
  }
  if (!visited.insert(constant).second)
    return;
  for (const Use &operand : constant->operands())
    if (auto *operand_constant = dyn_cast<Constant>(operand.get()))
      LLVMExtForEachGlobalIn(operand_constant, visited, callback);
}

// Returns true when `constant` refers to more than `limit` distinct global
// values (short-circuiting as soon as the limit is exceeded). Used to keep
// giant constant lookup tables such as the type-id-to-class-name table from
// being copied as `available_externally` (along with thousands of referenced
// string literals) into every release partition.
bool LLVMExtConstantExceedsGlobalRefLimit(const Constant *constant,
                                          SmallPtrSetImpl<const Constant *> &visited,
                                          unsigned &count, unsigned limit) {
  if (!visited.insert(constant).second)
    return false;
  if (isa<GlobalValue>(constant))
    return ++count > limit;
  for (const Use &operand : constant->operands())
    if (auto *operand_constant = dyn_cast<Constant>(operand.get()))
      if (LLVMExtConstantExceedsGlobalRefLimit(operand_constant, visited, count, limit))
        return true;
  return false;
}

// One conservative movability predicate for R1: only named, non-COMDAT symbols
// with plain external or local (internal/private) linkage may be moved out of
// part 0 by R1 global placement or referenced by a moved global's initializer.
// Every linkonce, linkonce_odr, weak, weak_odr, common, appending,
// extern_weak, available_externally, COMDAT, or unnamed symbol stays where the
// baseline puts it.
bool LLVMExtHasPlainPartitionableLinkage(const GlobalValue &value) {
  return !value.hasComdat() && value.hasName() &&
         (value.hasExternalLinkage() || value.hasLocalLinkage());
}

// Deterministic 64-bit FNV-1a hash of a symbol name for edit-stable placement
// of shared global variables across release partitions.
uint64_t LLVMExtHashGlobalName(StringRef name) {
  uint64_t hash = 14695981039346656037ULL;
  for (unsigned char byte : name) {
    hash ^= byte;
    hash *= 1099511628211ULL;
  }
  return hash;
}

// Calls `callback` with every global value that the body of `function`
// refers to (its instructions' operands and its personality function).
template <typename Callback>
void LLVMExtForEachGlobalUsedBy(const Function &function,
                                SmallPtrSetImpl<const Constant *> &visited,
                                Callback &&callback) {
  if (function.hasPersonalityFn())
    LLVMExtForEachGlobalIn(function.getPersonalityFn(), visited, callback);
  for (const BasicBlock &block : function)
    for (const Instruction &instruction : block)
      for (const Use &operand : instruction.operands())
        if (auto *constant = dyn_cast<Constant>(operand.get()))
          LLVMExtForEachGlobalIn(constant, visited, callback);
}

// The named metadata in which a module split by
// `LLVMExtSplitOffIslandToBitcode` lists the definitions it promoted.
const char *const LLVMExtPromotionsMetadataName = "crystal.island.promotions";

// Records the names of `values` in the module's list of promotions.
void LLVMExtRecordPromotions(Module &module, ArrayRef<GlobalValue *> values) {
  if (values.empty())
    return;
  LLVMContext &context = module.getContext();
  NamedMDNode *promotions = module.getOrInsertNamedMetadata(LLVMExtPromotionsMetadataName);
  for (GlobalValue *value : values)
    promotions->addOperand(MDNode::get(context, MDString::get(context, value->getName())));
}

// Calls `callback` with every function that `function` calls directly.
template <typename Callback>
void LLVMExtForEachDirectCallee(const Function &function, Callback &&callback) {
  for (const BasicBlock &block : function)
    for (const Instruction &instruction : block)
      if (auto *call = dyn_cast<CallBase>(&instruction))
        if (Function *callee = call->getCalledFunction())
          callback(callee);
}

// The number of instructions of `function` that are likely to remain once it
// is optimized: unoptimized Crystal code keeps every local variable in a stack
// slot, so its allocas, the loads and stores of those slots, and debug and
// lifetime intrinsics, which `mem2reg` and `SROA` remove, are not counted. A
// better measure of a function's size after optimization (what the inliner
// weighs) than its instruction count.
unsigned LLVMExtEstimatedOptimizedSize(const Function &function) {
  unsigned size = 0;
  for (const BasicBlock &block : function)
    for (const Instruction &instruction : block) {
      if (isa<AllocaInst>(instruction) || isa<DbgInfoIntrinsic>(instruction) ||
          instruction.isLifetimeStartOrEnd())
        continue;
      if (auto *load = dyn_cast<LoadInst>(&instruction))
        if (isa<AllocaInst>(load->getPointerOperand()->stripPointerCasts()))
          continue;
      if (auto *store = dyn_cast<StoreInst>(&instruction))
        if (isa<AllocaInst>(store->getPointerOperand()->stripPointerCasts()))
          continue;
      size += 1;
    }
  return std::max(size, 1u);
}

// A module split into parts by `LLVMExtPlanModulePartitions`: its bitcode,
// written once after the promotion, and for each part what it keeps of it.
struct PartitionPlan {
  // A function's or variable's role in a part.
  enum Role : uint8_t {
    // Defined in another part, and declared here if this part uses it.
    Drop,
    // Defined in this part.
    Home,
    // Copied from another part as `available_externally`.
    Import,
    // Copied from another part as `internal` when only called directly.
    ImportLocally,
  };

  SmallString<0> bitcode;
  // Per part, by position in the module's list of functions (variables).
  std::vector<std::vector<uint8_t>> list_of_function_roles;
  std::vector<std::vector<uint8_t>> list_of_variable_roles;
  // Per part, the local definitions of its own that were promoted.
  std::vector<std::vector<std::string>> list_of_promotion_names;
};

// Materializes part `index` of `plan` directly into `context`, reading only the
// bodies of the part's home and imported functions from `plan.bitcode`.
Expected<std::unique_ptr<Module>> LLVMExtMaterializePartitionModule(const PartitionPlan &plan,
                                                                    unsigned index,
                                                                    LLVMContext &context) {
  if (index >= plan.list_of_function_roles.size())
    return createStringError(inconvertibleErrorCode(), "no such release partition");

  Expected<std::unique_ptr<Module>> module_or_error = getLazyBitcodeModule(
      MemoryBufferRef(StringRef(plan.bitcode.data(), plan.bitcode.size()), "crystal-release-partitions"),
      context, /* ShouldLazyLoadMetadata */ true);
  if (!module_or_error)
    return module_or_error.takeError();
  Module &module = **module_or_error;

  const auto &function_roles = plan.list_of_function_roles[index];
  const auto &variable_roles = plan.list_of_variable_roles[index];
  if (module.size() != function_roles.size() || module.global_size() != variable_roles.size())
    return createStringError(inconvertibleErrorCode(),
                             "release partition bitcode lists other values than its plan");

  unsigned position = 0;
  for (Function &function : module) {
    uint8_t role = function_roles[position++];
    if (function.isDeclaration())
      continue;
    if (role == PartitionPlan::Drop) {
      function.deleteBody();
      function.setComdat(nullptr);
    } else if (Error error = function.materialize()) {
      return std::move(error);
    }
  }
  position = 0;
  for (GlobalVariable &variable : module.globals()) {
    uint8_t role = variable_roles[position++];
    if (variable.isDeclaration())
      continue;
    if (role == PartitionPlan::Drop) {
      variable.setInitializer(nullptr);
      variable.setLinkage(GlobalValue::ExternalLinkage);
      variable.setComdat(nullptr);
    } else if (role == PartitionPlan::Import) {
      variable.setLinkage(GlobalValue::AvailableExternallyLinkage);
    }
  }
  // Aliases and ifuncs live in part 0; the other parts declare what they
  // name (an alias cannot refer to another object).
  if (index != 0) {
    auto replace_by_declaration = [&](GlobalValue &value) {
      GlobalValue *declaration;
      if (auto *function_type = dyn_cast<FunctionType>(value.getValueType()))
        declaration = Function::Create(function_type, GlobalValue::ExternalLinkage,
                                       value.getAddressSpace(), "", &module);
      else
        declaration = new GlobalVariable(module, value.getValueType(), false,
                                         GlobalValue::ExternalLinkage, nullptr, "", nullptr,
                                         value.getThreadLocalMode(), value.getAddressSpace());
      declaration->takeName(&value);
      value.replaceAllUsesWith(declaration);
    };
    for (GlobalAlias &alias : make_early_inc_range(module.aliases())) {
      replace_by_declaration(alias);
      alias.eraseFromParent();
    }
    for (GlobalIFunc &ifunc : make_early_inc_range(module.ifuncs())) {
      replace_by_declaration(ifunc);
      ifunc.eraseFromParent();
    }
  }
  if (Error error = module.materializeAll())
    return std::move(error);

  auto is_only_called_directly = [](const Function &function) {
    return llvm::all_of(function.uses(), [](const Use &use) {
      auto *call = dyn_cast<CallBase>(use.getUser());
      return call && call->isCallee(&use);
    });
  };
  const size_t original_function_count = function_roles.size();
  position = 0;
  for (Function &function : module) {
    if (position >= original_function_count)
      break;
    uint8_t role = function_roles[position++];
    if (role == PartitionPlan::ImportLocally) {
      // The plan found only direct calls to it in this part, and exports
      // no definition of it for this part.
      function.removeDeadConstantUsers();
      if (!is_only_called_directly(function))
        return createStringError(inconvertibleErrorCode(),
                                 "a local copy in a release partition is used other than by calls");
      function.setLinkage(GlobalValue::InternalLinkage);
      function.setVisibility(GlobalValue::DefaultVisibility);
      function.setDLLStorageClass(GlobalValue::DefaultStorageClass);
    } else if (role == PartitionPlan::Import) {
      function.setLinkage(GlobalValue::AvailableExternallyLinkage);
    }
  }

  for (Function &function : make_early_inc_range(module)) {
    if (function.isDeclaration()) {
      function.removeDeadConstantUsers();
      if (function.use_empty())
        function.eraseFromParent();
    }
  }
  for (GlobalVariable &variable : make_early_inc_range(module.globals())) {
    if (variable.isDeclaration()) {
      variable.removeDeadConstantUsers();
      if (variable.use_empty())
        variable.eraseFromParent();
    }
  }

  SmallVector<GlobalValue *, 0> list_of_promotions;
  for (const std::string &name : plan.list_of_promotion_names[index])
    if (GlobalValue *value = module.getNamedValue(name))
      list_of_promotions.push_back(value);
  LLVMExtRecordPromotions(module, list_of_promotions);
  module.setModuleIdentifier("crystal-release-partition");

  return std::move(*module_or_error);
}
#endif

} // namespace

extern "C" {

#if !LLVM_VERSION_GE(9, 0)
LLVMMetadataRef LLVMExtDIBuilderCreateEnumerator(LLVMDIBuilderRef Builder,
                                                 const char *Name, size_t NameLen,
                                                 int64_t Value,
                                                 LLVMBool IsUnsigned) {
  return wrap(unwrap(Builder)->createEnumerator({Name, NameLen}, Value,
                                                IsUnsigned != 0));
}

void LLVMExtClearCurrentDebugLocation(LLVMBuilderRef B) {
  unwrap(B)->SetCurrentDebugLocation(DebugLoc::get(0, 0, nullptr));
}
#endif

#if !LLVM_VERSION_GE(18, 0)
LLVMOperandBundleRef LLVMExtCreateOperandBundle(const char *Tag, size_t TagLen,
                                                LLVMValueRef *Args,
                                                unsigned NumArgs) {
  return wrap(new OperandBundleDef(std::string(Tag, TagLen),
                                   makeArrayRef(unwrap(Args), NumArgs)));
}

void LLVMExtDisposeOperandBundle(LLVMOperandBundleRef Bundle) {
  delete unwrap(Bundle);
}

LLVMValueRef
LLVMExtBuildCallWithOperandBundles(LLVMBuilderRef B, LLVMTypeRef Ty,
                                   LLVMValueRef Fn, LLVMValueRef *Args,
                                   unsigned NumArgs, LLVMOperandBundleRef *Bundles,
                                   unsigned NumBundles, const char *Name) {
  FunctionType *FTy = unwrap<FunctionType>(Ty);
  SmallVector<OperandBundleDef, 8> OBs;
  for (auto *Bundle : makeArrayRef(Bundles, NumBundles)) {
    OperandBundleDef *OB = unwrap(Bundle);
    OBs.push_back(*OB);
  }
  return wrap(unwrap(B)->CreateCall(
      FTy, unwrap(Fn), makeArrayRef(unwrap(Args), NumArgs), OBs, Name));
}

LLVMValueRef LLVMExtBuildInvokeWithOperandBundles(
    LLVMBuilderRef B, LLVMTypeRef Ty, LLVMValueRef Fn, LLVMValueRef *Args,
    unsigned NumArgs, LLVMBasicBlockRef Then, LLVMBasicBlockRef Catch,
    LLVMOperandBundleRef *Bundles, unsigned NumBundles, const char *Name) {
  SmallVector<OperandBundleDef, 8> OBs;
  for (auto *Bundle : makeArrayRef(Bundles, NumBundles)) {
    OperandBundleDef *OB = unwrap(Bundle);
    OBs.push_back(*OB);
  }
  return wrap(unwrap(B)->CreateInvoke(
      unwrap<FunctionType>(Ty), unwrap(Fn), unwrap(Then), unwrap(Catch),
      makeArrayRef(unwrap(Args), NumArgs), OBs, Name));
}
#endif

#if !LLVM_VERSION_GE(18, 0)
static TargetMachine *unwrap(LLVMTargetMachineRef P) {
  return reinterpret_cast<TargetMachine *>(P);
}

void LLVMExtSetTargetMachineGlobalISel(LLVMTargetMachineRef T, LLVMBool Enable) {
  unwrap(T)->setGlobalISel(Enable);
}
#endif

// Enable WASM exception handling on a target machine.
//
// On LLVM < 22, this function does four things:
// 1. Sets TargetOptions.ExceptionModel to Wasm (used by the new pass manager
//    and by getExceptionModel())
// 2. Sets MCAsmInfo.ExceptionsType to Wasm (used by the MC layer to emit
//    exception tables). The LLVM C API constructor fails to propagate this.
// 3. Enables the WebAssembly backend EH flags through LLVM's registered
//    command-line option table. This avoids directly linking against backend
//    globals that are not exported by some shared LLVM packages.
// 4. Prefers legacy try/catch emission when the backend exposes a switch for
//    that mode.
//
// On LLVM 23+, steps 1-2 are handled by LLVMTargetMachineOptionsSetExceptionModel
// in the C API, so this function only sets the cl::opt flags (steps 3-4).
//
// We use legacy EH (try/catch) instead of new EH (try_table/exnref) because
// Binaryen's Asyncify pass does not support the new try_table instructions.
// After Asyncify, we run --translate-to-exnref to convert to the new format.
void LLVMExtSetWasmExceptionHandling(LLVMTargetMachineRef T) {
#if !LLVM_VERSION_GE(23, 0)
  // Pre-LLVM 23: Must set ExceptionModel manually since the C API doesn't
  // expose LLVMTargetMachineOptionsSetExceptionModel.
  auto *TM = reinterpret_cast<TargetMachine *>(T);
  TM->Options.ExceptionModel = ExceptionHandling::Wasm;
  const_cast<MCAsmInfo *>(TM->getMCAsmInfo())
      ->setExceptionsType(ExceptionHandling::Wasm);
#endif
  LLVMExtEnableLegacyWasmExceptionHandlingOptions();
}

// Moves the function declarations (functions without a body) of a module to
// its end, ordered by name. Definitions keep their order, and no use of a
// function changes. The bitcode of a module then does not depend on the
// order its declarations were made in.
void LLVMExtSortFunctionDeclarationsByName(LLVMModuleRef M) {
  Module &module = *unwrap(M);
  std::vector<Function *> declarations;
  for (Function &function : module)
    if (function.isDeclaration())
      declarations.push_back(&function);
  llvm::sort(declarations, [](Function *a, Function *b) {
    return a->getName() < b->getName();
  });
  auto &functions = module.getFunctionList();
  for (Function *function : declarations)
    functions.splice(functions.end(), functions, function->getIterator());
}

// Orders the module's functions and global variables by name, definitions
// first and then declarations, so that its bitcode does not depend on the
// order they were made in. (Unnamed ones keep their order.)
void LLVMExtSortModuleByName(LLVMModuleRef M) {
  Module &module = *unwrap(M);
  auto comes_first = [](GlobalValue *a, GlobalValue *b) {
    if (a->isDeclaration() != b->isDeclaration())
      return !a->isDeclaration();
    return a->getName() < b->getName();
  };

  std::vector<Function *> functions;
  for (Function &function : module)
    functions.push_back(&function);
  llvm::stable_sort(functions, comes_first);
  auto &function_list = module.getFunctionList();
  for (Function *function : functions)
    function_list.splice(function_list.end(), function_list, function->getIterator());

  std::vector<GlobalVariable *> globals;
  for (GlobalVariable &global : module.globals())
    globals.push_back(&global);
  llvm::stable_sort(globals, comes_first);
#if LLVM_VERSION_MAJOR >= 17
  for (GlobalVariable *global : globals) {
    module.removeGlobalVariable(global);
    module.insertGlobalVariable(global);
  }
#else
  auto &global_list = module.getGlobalList();
  for (GlobalVariable *global : globals)
    global_list.splice(global_list.end(), global_list, global->getIterator());
#endif
}

// Whether `LLVMExtSplitModuleToBitcode` can split this module: it needs
// LLVM 17 or later, and a module without module-level assembly, which
// SplitModule cannot keep consistent across parts.
LLVMBool LLVMExtModuleCanBeSplit(LLVMModuleRef M) {
#if LLVM_VERSION_MAJOR >= 17
  return unwrap(M)->getModuleInlineAsm().empty();
#else
  return false;
#endif
}

// Split a module into `parts` modules and hand each one to `callback` as
// bitcode, in partition order, as soon as it is written.
//
// Each part holds a contiguous run of the module's functions (and of its global
// variables), cut so the parts have about the same number of instructions.
// The linker lays the part objects out one after another, so the executable
// keeps the single-object build's order of functions, and code that runs
// together stays on the same memory pages. (LLVM's SplitModule deals functions
// out round-robin, which spreads a request's hot path over every part: a small
// Amber server touched about 0.4 MiB more of its executable.)
//
// The module is changed in place. Every local definition becomes an external
// symbol with hidden visibility, as SplitModule does, so references across
// parts resolve when the objects are linked. Before that, each local definition whose name
// could meet another object's symbol in the link is renamed:
//
// - private definitions (string literals, constant tables) and internal
//   global variables get the prefix `__crystal_private.`. A single-object
//   build lists none of the private ones in the executable's symbol table and
//   merges most of the variables into one symbol, so these names are kept out
//   of the executable: on Mach-O the name also starts with `l`, which Apple's
//   linker resolves across objects and leaves out of the output's symbol
//   table and debug map (the compiler also passes them to the linker as a
//   strip list, for ld64.lld); on ELF the compiler removes them after
//   linking;
// - internal functions whose names are plain C identifiers get the prefix
//   `__crystal_local.`;
// - internal functions whose names hold a character that no C, C++,
//   Objective-C, Rust or Swift global symbol uses (Crystal method names such
//   as `*Foo#bar:Int32`) keep their names, so the executable lists the same
//   functions under the same names as a single-object build.
//
// No C or Crystal external symbol uses either prefix, so a promoted name
// cannot collide with a symbol of another object in the link. Each part is
// serialized because LLVM contexts are not thread-safe: the receiver parses
// it into a context of its own and compiles it on any thread (LLVM's LTO
// `splitCodeGen` does the same). The callback owns the buffer it receives and
// must dispose of it; it must not unwind (it is called from C++).
//
// Returns the number of parts handed to `callback` (always `parts`), or 0
// without changing the module when `LLVMExtModuleCanBeSplit` is false for it.
unsigned LLVMExtSplitModuleToBitcode(LLVMModuleRef M, unsigned parts,
                                     void (*callback)(void *data, unsigned index,
                                                      LLVMMemoryBufferRef buffer),
                                     void *data) {
  if (!LLVMExtModuleCanBeSplit(M))
    return 0;
#if LLVM_VERSION_MAJOR >= 17
  Module &module = *unwrap(M);

  LinkPromoter promoter(module);
  for (Function &function : module)
    promoter.rename(function);
  for (GlobalVariable &variable : module.globals())
    promoter.rename(variable);
  for (GlobalAlias &alias : module.aliases())
    promoter.rename(alias);
  for (GlobalIFunc &ifunc : module.ifuncs())
    promoter.rename(ifunc);

  // Make every local definition external and hidden, and name the unnamed
  // ones, so each part can refer to what another part defines.
  for (Function &function : module)
    LinkPromoter::externalize(function);
  for (GlobalVariable &variable : module.globals())
    LinkPromoter::externalize(variable);
  for (GlobalAlias &alias : module.aliases())
    LinkPromoter::externalize(alias);
  for (GlobalIFunc &ifunc : module.ifuncs())
    LinkPromoter::externalize(ifunc);

// Assign each definition its part. Functions and global variables are cut
// into contiguous runs in module order; members of a comdat stay with the
// first member; an alias or ifunc goes with the object it names.
DenseMap<const GlobalValue *, unsigned> part_of_value;
DenseMap<const Comdat *, unsigned> part_of_comdat;
auto assign = [&](const GlobalObject &object, unsigned part) {
  if (const Comdat *comdat = object.getComdat()) {
    auto [entry, inserted] = part_of_comdat.try_emplace(comdat, part);
    part = entry->second;
  }
  part_of_value[&object] = part;
};

uint64_t total_instructions = 0;
for (const Function &function : module)
  if (!function.isDeclaration())
    total_instructions += std::max(function.getInstructionCount(), 1u);
uint64_t instructions_before = 0;
for (const Function &function : module) {
  if (function.isDeclaration())
    continue;
  assign(function, std::min<uint64_t>(instructions_before * parts / total_instructions, parts - 1));
  instructions_before += std::max(function.getInstructionCount(), 1u);
}

uint64_t total_variables = 0;
for (const GlobalVariable &variable : module.globals())
  if (!variable.isDeclaration())
    total_variables += 1;
uint64_t variables_before = 0;
for (const GlobalVariable &variable : module.globals()) {
  if (variable.isDeclaration())
    continue;
  assign(variable, std::min<uint64_t>(variables_before * parts / total_variables, parts - 1));
  variables_before += 1;
}

auto part_of = [&](const GlobalValue *value) -> unsigned {
  if (auto *alias = dyn_cast<GlobalAlias>(value))
    if (const GlobalObject *object = alias->getAliaseeObject())
      value = object;
  if (auto *ifunc = dyn_cast<GlobalIFunc>(value))
    if (const GlobalObject *object = ifunc->getResolverFunction())
      value = object;
  auto entry = part_of_value.find(value);
  return entry == part_of_value.end() ? 0 : entry->second;
};

unsigned index = 0;
for (unsigned part_index = 0; part_index < parts; ++part_index) {
  ValueToValueMapTy value_map;
  std::unique_ptr<Module> part = CloneModule(module, value_map, [&](const GlobalValue *value) {
    return part_of(value) == part_index;
  });
  SmallString<0> bitcode;
  raw_svector_ostream stream(bitcode);
  WriteBitcodeToFile(*part, stream);
  part.reset();
  auto buffer = MemoryBuffer::getMemBufferCopy(
      StringRef(bitcode.data(), bitcode.size()), "crystal-release-part");
  callback(data, index++, wrap(buffer.release()));
}
  return index;
#else
  return 0;
#endif
}

// Move the functions of self-contained namespaces out of an unoptimized
// module into an "island" module of their own and hand that module back as
// bitcode, so the two modules can be optimized and emitted on two threads.
//
// The island holds every defined function whose name, after an optional
// leading `*` or `~`, starts with one of the `prefix_count` strings of
// `prefixes`, and every defined function whose only uses are direct calls
// from island functions (repeated to a fixed point, which brings in the
// generic instances only the island calls, such as `Array(Crystal::Mica::Regex::Hir::Node)`
// methods). Functions in a comdat or named by an alias stay where they are.
//
// So that inlining across the boundary keeps the hot paths fast, each module
// also gets `available_externally` copies of what it calls in the other: the
// island of the functions with at most `import_instruction_limit`
// instructions that its functions call directly (and of the small functions
// those call, `import_depth` levels deep), and of the constant global
// variables they read; the main module of the island's small functions that
// it calls. Global variables are defined in the main module only. Every
// function and variable keeps exactly one real definition, in its home
// module.
//
// Every definition one module refers to in the other is promoted the way
// `LLVMExtSplitModuleToBitcode` promotes local definitions, and everything
// else in the island is a declaration. The main module is changed in place:
// the island's functions become declarations (or `available_externally`
// copies) in it. The island is serialized because LLVM contexts are not
// thread-safe: the receiver parses it into a context of its own. The caller
// owns the returned buffer and must dispose of it.
//
// Returns null without changing the module when no function belongs to the
// island, or when `LLVMExtModuleCanBeSplit` is false for it.
LLVMMemoryBufferRef LLVMExtSplitOffIslandToBitcode(LLVMModuleRef M,
                                                   const char *const *prefixes,
                                                   unsigned prefix_count,
                                                   unsigned import_instruction_limit,
                                                   unsigned import_depth) {
  if (!LLVMExtModuleCanBeSplit(M))
    return nullptr;
#if LLVM_VERSION_MAJOR >= 17
  Module &module = *unwrap(M);

  SmallPtrSet<const GlobalObject *, 16> aliased_objects;
  for (const GlobalAlias &alias : module.aliases())
    if (const GlobalObject *object = alias.getAliaseeObject())
      aliased_objects.insert(object);
  auto can_move = [&](const Function &function) {
    return !function.isDeclaration() && !function.hasAvailableExternallyLinkage() &&
           !function.hasComdat() && function.hasName() &&
           !aliased_objects.contains(&function);
  };
  auto has_island_name = [&](const Function &function) {
    StringRef name = function.getName();
    if (name.starts_with("*") || name.starts_with("~"))
      name = name.drop_front(1);
    for (unsigned prefix_index = 0; prefix_index < prefix_count; ++prefix_index)
      if (name.starts_with(prefixes[prefix_index]))
        return true;
    return false;
  };

  // The island's functions: the named ones, then the ones that only they
  // call. A function can only join once one of its callers has joined.
  SmallPtrSet<Function *, 32> members;
  SmallVector<Function *, 1024> worklist;
  for (Function &function : module)
    if (can_move(function) && has_island_name(function)) {
      members.insert(&function);
      worklist.push_back(&function);
    }
  if (members.empty())
    return nullptr;
  auto is_island_call = [&](const Use &use) {
    auto *call = dyn_cast<CallBase>(use.getUser());
    return call && call->isCallee(&use) && members.contains(call->getFunction());
  };
  while (!worklist.empty()) {
    Function *member = worklist.pop_back_val();
    LLVMExtForEachDirectCallee(*member, [&](Function *callee) {
      if (members.contains(callee) || !can_move(*callee))
        return;
      if (!llvm::all_of(callee->uses(), is_island_call))
        return;
      members.insert(callee);
      worklist.push_back(callee);
    });
  }

  // The small functions each module calls in the other, followed
  // `import_depth` levels into their home module.
  auto can_import = [&](const Function &function) {
    return can_move(function) &&
           function.getInstructionCount() <= import_instruction_limit &&
           !function.hasFnAttribute(Attribute::NoInline);
  };
  auto collect_imports = [&](ArrayRef<Function *> roots, bool from_island,
                             SmallPtrSetImpl<Function *> &imports) {
    SmallVector<Function *, 256> level(roots.begin(), roots.end());
    for (unsigned depth = 0; depth <= import_depth && !level.empty(); ++depth) {
      SmallVector<Function *, 256> next_level;
      for (Function *caller : level)
        LLVMExtForEachDirectCallee(*caller, [&](Function *callee) {
          // A function from the island imports from the main module, and
          // the other way around; a copy calls within its home module.
          bool is_home = members.contains(callee) != from_island;
          if (!is_home || !can_import(*callee) || !imports.insert(callee).second)
            return;
          next_level.push_back(callee);
        });
      level = std::move(next_level);
    }
  };
  SmallVector<Function *, 1024> list_of_members(members.begin(), members.end());
  SmallVector<Function *, 1024> list_of_main_functions;
  for (Function &function : module)
    if (!function.isDeclaration() && !members.contains(&function))
      list_of_main_functions.push_back(&function);
  SmallPtrSet<Function *, 32> island_imports;
  SmallPtrSet<Function *, 32> main_imports;
  collect_imports(list_of_members, /* from_island */ true, island_imports);
  collect_imports(list_of_main_functions, /* from_island */ false, main_imports);

  // What the island's code refers to: the constants it reads are imported,
  // and every definition of the main module it names is promoted.
  SmallPtrSet<const Constant *, 32> visited;
  SmallPtrSet<GlobalValue *, 32> island_references;
  auto note_island_reference = [&](GlobalValue *value) { island_references.insert(value); };
  for (Function *function : members)
    LLVMExtForEachGlobalUsedBy(*function, visited, note_island_reference);
  for (Function *function : island_imports)
    LLVMExtForEachGlobalUsedBy(*function, visited, note_island_reference);
  SmallPtrSet<GlobalVariable *, 32> imported_constants;
  SmallVector<GlobalVariable *, 256> constant_worklist;
  for (GlobalValue *value : island_references)
    if (auto *variable = dyn_cast<GlobalVariable>(value))
      constant_worklist.push_back(variable);
  while (!constant_worklist.empty()) {
    GlobalVariable *variable = constant_worklist.pop_back_val();
    if (!variable->isConstant() || !variable->hasInitializer() ||
        variable->hasAvailableExternallyLinkage() || variable->hasComdat() ||
        variable->isThreadLocal() || !imported_constants.insert(variable).second)
      continue;
    LLVMExtForEachGlobalIn(variable->getInitializer(), visited, [&](GlobalValue *value) {
      island_references.insert(value);
      if (auto *referenced_variable = dyn_cast<GlobalVariable>(value))
        constant_worklist.push_back(referenced_variable);
    });
  }

  // What the main module's code (its functions, the copies it imports, its
  // variables' initializers, aliases and ifuncs) refers to in the island.
  SmallPtrSet<GlobalValue *, 32> main_references;
  auto note_main_reference = [&](GlobalValue *value) { main_references.insert(value); };
  visited.clear();
  for (Function *function : list_of_main_functions)
    LLVMExtForEachGlobalUsedBy(*function, visited, note_main_reference);
  for (Function *function : main_imports)
    LLVMExtForEachGlobalUsedBy(*function, visited, note_main_reference);
  for (const GlobalVariable &variable : module.globals())
    if (variable.hasInitializer())
      LLVMExtForEachGlobalIn(variable.getInitializer(), visited, note_main_reference);
  for (const GlobalAlias &alias : module.aliases())
    LLVMExtForEachGlobalIn(alias.getAliasee(), visited, note_main_reference);
  for (const GlobalIFunc &ifunc : module.ifuncs())
    LLVMExtForEachGlobalIn(ifunc.getResolver(), visited, note_main_reference);

  auto is_island_definition = [&](const GlobalValue *value) {
    auto *function = dyn_cast<Function>(value);
    return function && members.contains(function);
  };
  // Promoted in module order, so the names given to unnamed values do not
  // depend on where the sets keep their pointers.
  auto crosses_boundary = [&](GlobalValue &value) {
    if (is_island_definition(&value))
      return main_references.contains(&value);
    return !value.isDeclaration() && island_references.contains(&value);
  };
  // Each module records the local definitions it promoted, so they can be
  // made local again once both modules are optimized and the other one no
  // longer refers to them (see `LLVMExtInternalizeUnreferencedPromotions`).
  LinkPromoter promoter(module);
  SmallVector<GlobalValue *, 256> list_of_promoted_main_values;
  SmallVector<GlobalValue *, 256> list_of_promoted_island_functions;
  auto promote = [&](GlobalValue &value) {
    bool was_local = value.hasLocalLinkage();
    promoter.promote(value);
    if (!was_local)
      return;
    if (is_island_definition(&value))
      list_of_promoted_island_functions.push_back(&value);
    else
      list_of_promoted_main_values.push_back(&value);
  };
  for (Function &function : module)
    if (crosses_boundary(function))
      promote(function);
  for (GlobalVariable &variable : module.globals())
    if (crosses_boundary(variable))
      promote(variable);
  for (GlobalAlias &alias : module.aliases())
    if (crosses_boundary(alias))
      promote(alias);
  for (GlobalIFunc &ifunc : module.ifuncs())
    if (crosses_boundary(ifunc))
      promote(ifunc);

  ValueToValueMapTy value_map;
  std::unique_ptr<Module> island = CloneModule(module, value_map, [&](const GlobalValue *value) {
    if (auto *function = dyn_cast<Function>(value))
      return members.contains(function) || island_imports.contains(function);
    if (auto *variable = dyn_cast<GlobalVariable>(value))
      return imported_constants.contains(variable);
    return false;
  });
  for (Function *function : island_imports)
    cast<GlobalValue>(value_map[function])->setLinkage(GlobalValue::AvailableExternallyLinkage);
  for (GlobalVariable *variable : imported_constants)
    cast<GlobalValue>(value_map[variable])->setLinkage(GlobalValue::AvailableExternallyLinkage);
  // The declarations of everything else the main module holds.
  auto erase_unused_declarations = [](Module &target) {
    for (Function &function : make_early_inc_range(target))
      if (function.isDeclaration() && function.use_empty())
        function.eraseFromParent();
    for (GlobalVariable &variable : make_early_inc_range(target.globals()))
      if (variable.isDeclaration() && variable.use_empty())
        variable.eraseFromParent();
  };
  erase_unused_declarations(*island);
  LLVMExtRecordPromotions(*island, list_of_promoted_island_functions);
  LLVMExtRecordPromotions(module, list_of_promoted_main_values);

  SmallString<0> bitcode;
  raw_svector_ostream stream(bitcode);
  WriteBitcodeToFile(*island, stream);
  island.reset();

  // The main module keeps a copy of the small island functions it calls and
  // a declaration of the others it refers to.
  for (Function *function : members)
    if (main_imports.contains(function))
      function->setLinkage(GlobalValue::AvailableExternallyLinkage);
    else
      function->deleteBody();
  for (Function *function : members)
    if (function->isDeclaration() && function->use_empty())
      function->eraseFromParent();

  auto buffer = MemoryBuffer::getMemBufferCopy(StringRef(bitcode.data(), bitcode.size()),
                                               "crystal-release-island");
  return wrap(buffer.release());
#else
  return nullptr;
#endif
}

// Plan the split of an unoptimized module into `parts` modules that can each
// be optimized and emitted on a thread of their own, promote what crosses the
// parts, and write the module's bitcode once: each part is then read from it
// by `LLVMExtPartitionPlanPartBitcode`, on any thread, all at the same time.
//
// The functions are first grouped into clusters: a function joins the cluster
// of its callers when every use of it is a direct call from that one cluster
// (repeated to a fixed point, so a function's private helpers, and the
// helpers' helpers, end up next to it), as long as the cluster stays within
// `cluster_share` of the instructions per part (so no part grows much larger
// than the others). A cluster's functions stay in one
// part, so the inliner sees every call to them, as it does in the whole
// module. The clusters are ordered by the name of their root (the function
// that is called from more than one cluster, or not at all) and cut into
// contiguous runs of about the same number of instructions: an edit that adds
// or removes a few functions moves only the clusters next to a cut, so the
// other parts' bitcode stays the same and their objects can be reused.
//
// So that inlining across the parts keeps the hot paths fast, each part also
// gets copies of the functions of other parts that its functions call
// directly and that have at most `import_instruction_limit` instructions
// (counted by `LLVMExtEstimatedOptimizedSize`), or at most
// `wider_import_instruction_limit` for a call that passes a constant number,
// or are always inlined; followed `import_depth` levels deep, the limits
// scaled by `import_limit_decay` at each level, and only together with the
// private helpers they call (see below); and `available_externally` copies
// of the small constant global variables its code reads (skipping large
// constant tables that reference more than 32 globals, so every partition
// does not duplicate thousands of class-name or symbol strings). A copy of at
// most `local_import_instruction_limit` instructions that the part only calls
// directly is `internal` (see `LLVMExtPartitionPlanPartBitcode`) and is not
// promoted for that part; other copies are `available_externally`. Global
// variables that fail `LLVMExtHasPlainPartitionableLinkage` (linkonce,
// linkonce_odr, weak, weak_odr, common, appending, extern_weak,
// available_externally, COMDAT, or unnamed), variables pinned by an alias or
// ifunc, and any variable whose initializer directly or transitively touches
// an excluded global or function (or an alias/ifunc) stay in part 0 (where the
// baseline puts every global) and are never imported as `available_externally`. Eligible globals
// are placed in priority order: (1) a variable not used directly by any
// function and referenced by only one parent variable's initializer follows
// its parent; (2) a large constant table (>32 distinct global references)
// lives in the highest-index non-zero part whose functions use it directly, or
// the last part when only part 0 or no function uses it directly; (3) a
// variable used only by one part's functions (and not by initializers) lives
// in that part; (4) other shared variables are spread deterministically by
// name across the parts that use them (preferring parts other than part 0,
// which holds pinned functions, aliases, and ifuncs). Functions follow
// baseline placement (with ifunc resolvers kept in part 0 alongside their
// ifuncs). Every function and variable keeps exactly one exported definition,
// in its home part.
//
// Every definition that one part refers to in another is promoted the way
// `LLVMExtSplitModuleToBitcode` promotes local definitions, and each part
// records the local definitions of its own that were promoted (see
// `LLVMExtInternalizeUnreferencedPromotions`). The module itself is changed
// by the promotion and is not a part: the caller disposes of it (the plan
// does not refer to it) and of the plan (`LLVMExtDisposePartitionPlan`).
//
// Returns null without changing the module when `parts` is less than 2 or
// `LLVMExtModuleCanBeSplit` is false for the module.
LLVMExtPartitionPlanRef LLVMExtPlanModulePartitions(LLVMModuleRef M, unsigned parts,
                                                    double cluster_share,
                                                    unsigned import_instruction_limit,
                                                    unsigned import_depth,
                                                    unsigned local_import_instruction_limit,
                                                    unsigned wider_import_instruction_limit,
                                                    double import_limit_decay) {
  if (parts < 2 || !LLVMExtModuleCanBeSplit(M))
    return nullptr;
#if LLVM_VERSION_MAJOR >= 17
  Module &module = *unwrap(M);

  SmallPtrSet<const GlobalObject *, 16> aliased_objects;
  for (const GlobalAlias &alias : module.aliases())
    if (const GlobalObject *object = alias.getAliaseeObject())
      aliased_objects.insert(object);
  for (const GlobalIFunc &ifunc : module.ifuncs())
    if (const Function *resolver = ifunc.getResolverFunction())
      aliased_objects.insert(resolver);
  auto can_move = [&](const Function &function) {
    return !function.isDeclaration() && !function.hasAvailableExternallyLinkage() &&
           !function.hasComdat() && function.hasName() &&
           !aliased_objects.contains(&function);
  };

  // The defined functions, numbered in module order.
  std::vector<Function *> list_of_functions;
  DenseMap<const Function *, unsigned> number_of_function;
  for (Function &function : module)
    if (!function.isDeclaration()) {
      number_of_function[&function] = list_of_functions.size();
      list_of_functions.push_back(&function);
    }
  unsigned function_count = list_of_functions.size();
  if (function_count == 0)
    return nullptr;

  // Clusters, as a union-find forest over the function numbers. A root's
  // weight is its cluster's instruction count; a pinned cluster holds a
  // function that cannot move and stays in part 0.
  std::vector<unsigned> parent(function_count);
  std::vector<uint64_t> weight(function_count);
  std::vector<bool> pinned(function_count);
  for (unsigned number = 0; number < function_count; ++number) {
    parent[number] = number;
    weight[number] = std::max(list_of_functions[number]->getInstructionCount(), 1u);
    pinned[number] = !can_move(*list_of_functions[number]);
  }
  // Each function's own size, before the roots' weights grow.
  const std::vector<uint64_t> instruction_count = weight;
  auto root_of = [&](unsigned number) {
    while (parent[number] != number) {
      parent[number] = parent[parent[number]];
      number = parent[number];
    }
    return number;
  };

  uint64_t all_instructions = 0;
  for (uint64_t count : weight)
    all_instructions += count;
  const uint64_t cluster_instruction_limit =
      std::max<uint64_t>(1, static_cast<uint64_t>(cluster_share * all_instructions / parts));
  const unsigned no_cluster = ~0u;
  // Rounds over every function until no function joins a cluster; each
  // round can only merge clusters, so the rounds end.
  for (bool joined = true; joined;) {
    joined = false;
    for (unsigned number = 0; number < function_count; ++number) {
      Function *function = list_of_functions[number];
      unsigned own_root = root_of(number);
      if (pinned[own_root] || function->use_empty())
        continue;
      unsigned callers_root = no_cluster;
      bool called_from_one_cluster = true;
      for (const Use &use : function->uses()) {
        auto *call = dyn_cast<CallBase>(use.getUser());
        if (!call || !call->isCallee(&use)) {
          called_from_one_cluster = false;
          break;
        }
        auto caller = number_of_function.find(call->getFunction());
        if (caller == number_of_function.end()) {
          called_from_one_cluster = false;
          break;
        }
        unsigned caller_root = root_of(caller->second);
        if (caller_root == own_root)
          continue;
        if (callers_root == no_cluster) {
          callers_root = caller_root;
        } else if (callers_root != caller_root) {
          called_from_one_cluster = false;
          break;
        }
      }
      if (!called_from_one_cluster || callers_root == no_cluster)
        continue;
      if (!pinned[callers_root] &&
          weight[own_root] + weight[callers_root] > cluster_instruction_limit)
        continue;
      parent[own_root] = callers_root;
      weight[callers_root] += weight[own_root];
      joined = true;
    }
  }

  // Cut the clusters, in order of their roots' names, into runs of about
  // the same number of instructions. A cluster goes to the part its middle
  // falls in.
  std::vector<unsigned> list_of_roots;
  uint64_t movable_instructions = 0;
  uint64_t total_instructions = 0;
  for (unsigned number = 0; number < function_count; ++number)
    if (root_of(number) == number) {
      total_instructions += weight[number];
      if (!pinned[number]) {
        list_of_roots.push_back(number);
        movable_instructions += weight[number];
      }
    }
  llvm::sort(list_of_roots, [&](unsigned a, unsigned b) {
    StringRef name_a = list_of_functions[a]->getName();
    StringRef name_b = list_of_functions[b]->getName();
    return name_a == name_b ? a < b : name_a < name_b;
  });
  std::vector<unsigned> part_of_root(function_count, 0);
  // Part 0 also holds the pinned clusters, so the cut starts it shorter.
  uint64_t pinned_instructions = total_instructions - movable_instructions;
  uint64_t position = pinned_instructions;
  for (unsigned root : list_of_roots) {
    uint64_t middle = position + weight[root] / 2;
    part_of_root[root] = std::min<uint64_t>(middle * parts / total_instructions, parts - 1);
    position += weight[root];
  }

  DenseMap<const GlobalValue *, unsigned> home_of_value;
  std::vector<SmallVector<Function *, 0>> members_of_part(parts);
  for (unsigned number = 0; number < function_count; ++number) {
    unsigned part = part_of_root[root_of(number)];
    home_of_value[list_of_functions[number]] = part;
    members_of_part[part].push_back(list_of_functions[number]);
  }
  auto home_of = [&](const GlobalValue *value) -> unsigned {
    auto entry = home_of_value.find(value);
    return entry == home_of_value.end() ? 0 : entry->second;
  };

  // Constant global variables whose initializers reference more than this many
  // other globals (for example `__crystal_type_id_to_class_name_map` or
  // `:symbol_table`) are left as external declarations in non-home parts
  // rather than copied as `available_externally` with all their targets.
  constexpr unsigned max_imported_constant_global_refs = 32;
  SmallPtrSet<const GlobalVariable *, 32> large_constant_variables;
  SmallPtrSet<const Constant *, 32> visited;
  for (const GlobalVariable &variable : module.globals()) {
    if (!variable.hasInitializer() || !variable.isConstant())
      continue;
    visited.clear();
    unsigned ref_count = 0;
    if (LLVMExtConstantExceedsGlobalRefLimit(variable.getInitializer(), visited,
                                             ref_count, max_imported_constant_global_refs))
      large_constant_variables.insert(&variable);
  }

  // Place each global variable in a home part without overloading part 0, in
  // priority order:
  // 1. Any variable failing `LLVMExtHasPlainPartitionableLinkage` (linkonce,
  //    linkonce_odr, weak, weak_odr, common, appending, extern_weak,
  //    available_externally, COMDAT, or unnamed), pinned by an alias/ifunc, or
  //    whose initializer directly or transitively touches an excluded symbol,
  //    alias, or ifunc stays in part 0 (matching baseline placement).
  // 2. Variables not used directly by any function and referenced by only one
  //    parent variable's initializer follow that parent, avoiding promotions
  //    for entries of large constant tables.
  // 3. Large constant tables (>32 distinct global references) live in the
  //    highest-index non-zero part whose functions use them directly (or the
  //    last part overall when only part 0 or no function uses them directly),
  //    keeping them off part 0.
  // 4. Variables used only by one part's functions (and not by initializers)
  //    live in that part.
  // 5. Other shared named variables are placed deterministically by name among
  //    the parts that use them (excluding part 0 when another part also uses
  //    them, or across parts 1..parts-1 when unused directly by functions).
  DenseMap<const GlobalVariable *, SmallVector<unsigned, 4>> using_parts_of_variable;
  for (unsigned part = 0; part < parts; ++part) {
    visited.clear();
    for (Function *function : members_of_part[part]) {
      LLVMExtForEachGlobalUsedBy(*function, visited, [&](GlobalValue *value) {
        auto *variable = dyn_cast<GlobalVariable>(value);
        if (!variable || variable->isDeclaration())
          return;
        auto &list_of_parts = using_parts_of_variable[variable];
        if (list_of_parts.empty() || list_of_parts.back() != part)
          list_of_parts.push_back(part);
      });
    }
  }
  SmallPtrSet<const GlobalVariable *, 32> named_by_initializer;
  DenseMap<const GlobalVariable *, const GlobalVariable *> sole_parent_variable;
  SmallPtrSet<const GlobalVariable *, 32> multi_parent_variables;
  for (const GlobalVariable &variable : module.globals()) {
    if (!variable.hasInitializer())
      continue;
    visited.clear();
    LLVMExtForEachGlobalIn(variable.getInitializer(), visited, [&](GlobalValue *value) {
      if (auto *child = dyn_cast<GlobalVariable>(value)) {
        named_by_initializer.insert(child);
        auto [entry, inserted] = sole_parent_variable.try_emplace(child, &variable);
        if (!inserted && entry->second != &variable)
          multi_parent_variables.insert(child);
      }
    });
  }

  DenseMap<const GlobalVariable *, SmallVector<const GlobalVariable *, 4>> referrer_variables_of;
  SmallPtrSet<const GlobalVariable *, 32> pinned_to_part_zero;
  SmallVector<const GlobalVariable *, 32> pin_worklist;
  auto pin_to_part_zero = [&](const GlobalVariable *variable) {
    if (pinned_to_part_zero.insert(variable).second)
      pin_worklist.push_back(variable);
  };
  auto note_pinned_variable = [&](GlobalValue *value) {
    if (auto *variable = dyn_cast<GlobalVariable>(value))
      pin_to_part_zero(variable);
  };
  visited.clear();
  for (const GlobalAlias &alias : module.aliases())
    LLVMExtForEachGlobalIn(alias.getAliasee(), visited, note_pinned_variable);
  for (const GlobalIFunc &ifunc : module.ifuncs())
    LLVMExtForEachGlobalIn(ifunc.getResolver(), visited, note_pinned_variable);
  for (const GlobalVariable &variable : module.globals()) {
    if (variable.isDeclaration())
      continue;
    if (!LLVMExtHasPlainPartitionableLinkage(variable) || aliased_objects.contains(&variable))
      pin_to_part_zero(&variable);
    if (!variable.hasInitializer())
      continue;
    visited.clear();
    LLVMExtForEachGlobalIn(variable.getInitializer(), visited, [&](GlobalValue *value) {
      if (!LLVMExtHasPlainPartitionableLinkage(*value) || isa<GlobalAlias>(value) ||
          isa<GlobalIFunc>(value))
        pin_to_part_zero(&variable);
      if (auto *child = dyn_cast<GlobalVariable>(value))
        referrer_variables_of[child].push_back(&variable);
    });
  }
  while (!pin_worklist.empty()) {
    const GlobalVariable *current = pin_worklist.pop_back_val();
    auto entry = referrer_variables_of.find(current);
    if (entry == referrer_variables_of.end())
      continue;
    for (const GlobalVariable *referrer : entry->second)
      pin_to_part_zero(referrer);
  }

  std::vector<GlobalVariable *> deferred_child_variables;
  for (GlobalVariable &variable : module.globals()) {
    if (variable.isDeclaration())
      continue;
    if (pinned_to_part_zero.contains(&variable)) {
      home_of_value[&variable] = 0;
      continue;
    }
    auto using_entry = using_parts_of_variable.find(&variable);
    bool used_by_function = using_entry != using_parts_of_variable.end();
    bool is_named_by_initializer = named_by_initializer.contains(&variable);
    if (!used_by_function && is_named_by_initializer && !multi_parent_variables.contains(&variable)) {
      const GlobalVariable *parent_variable = sole_parent_variable.lookup(&variable);
      if (parent_variable && parent_variable != &variable) {
        deferred_child_variables.push_back(&variable);
        continue;
      }
    }
    if (large_constant_variables.contains(&variable)) {
      unsigned target_part =
          (used_by_function && using_entry->second.back() > 0) ? using_entry->second.back() : (parts - 1);
      home_of_value[&variable] = target_part;
      continue;
    }
    if (used_by_function && using_entry->second.size() == 1 && !is_named_by_initializer) {
      home_of_value[&variable] = using_entry->second.front();
      continue;
    }
    uint64_t name_hash = LLVMExtHashGlobalName(variable.getName());
    if (used_by_function) {
      const auto &list_of_parts = using_entry->second;
      if (list_of_parts.size() == 1) {
        home_of_value[&variable] = list_of_parts.front();
      } else if (list_of_parts.front() == 0) {
        // Prefer non-zero using parts so part 0 does not accumulate shared globals.
        home_of_value[&variable] = list_of_parts[1 + (name_hash % (list_of_parts.size() - 1))];
      } else {
        home_of_value[&variable] = list_of_parts[name_hash % list_of_parts.size()];
      }
    } else {
      home_of_value[&variable] = 1 + (name_hash % (parts - 1));
    }
  }
  SmallVector<const GlobalVariable *, 16> unresolved_chain;
  SmallPtrSet<const GlobalVariable *, 16> visited_in_chain;
  for (GlobalVariable *child : deferred_child_variables) {
    if (home_of_value.contains(child))
      continue;
    unresolved_chain.clear();
    visited_in_chain.clear();
    const GlobalVariable *current = child;
    unsigned assigned_part = 0;
    while (current) {
      auto entry = home_of_value.find(current);
      if (entry != home_of_value.end()) {
        assigned_part = entry->second;
        break;
      }
      if (!visited_in_chain.insert(current).second)
        break;
      unresolved_chain.push_back(current);
      current = sole_parent_variable.lookup(current);
    }
    for (const GlobalVariable *node : unresolved_chain)
      home_of_value[node] = assigned_part;
  }

  // The size by which a copy is chosen: what is likely to remain of the
  // function once it is optimized.
  std::vector<unsigned> import_size(function_count);
  for (unsigned number = 0; number < function_count; ++number)
    import_size[number] = LLVMExtEstimatedOptimizedSize(*list_of_functions[number]);
  auto weight_of = [&](const Function &function) -> uint64_t {
    return import_size[number_of_function.lookup(&function)];
  };
  // Each part's copies of the small functions it calls in other parts, and
  // of the constants its code reads in other parts; and everything its code
  // refers to.
  // A call that passes a constant number lets the inliner fold the
  // branches of the callee that depend on it (`io << '.'` keeps only the
  // ASCII path of `Char#to_s`), so such a callee is copied up to the larger
  // `wider_import_instruction_limit`.
  // Each level of calls below the part's own functions copies functions of
  // `import_limit_decay` times the size of the level above, as ThinLTO's
  // importer does: long chains of tiny wrappers are followed, large callees
  // of copies are not.
  //
  // A function the link may replace by another definition (`weak`, or
  // `linkonce` without the one-definition rule) is never copied: a copy
  // would bind this part's calls to this body.
  auto can_import = [&](const Function &function, bool is_wider, unsigned depth) {
    if (!can_move(function) || function.isInterposable() ||
        function.hasFnAttribute(Attribute::NoInline))
      return false;
    double scale = std::pow(import_limit_decay, depth);
    double size = weight_of(function);
    return size <= import_instruction_limit * scale ||
           (is_wider && size <= wider_import_instruction_limit * scale) ||
           function.hasFnAttribute(Attribute::AlwaysInline);
  };
  // Which parameters of each function some call passes a constant number,
  // directly or through a parameter of its caller that is one (`IO#<<(Char)`
  // passes on the constant character it was given): a mask of the first 64.
  std::vector<uint64_t> constant_parameters(function_count);
  auto mask_of_constant_arguments = [&](const CallBase &call) {
    uint64_t mask = 0;
    uint64_t caller_mask = constant_parameters[number_of_function.lookup(call.getFunction())];
    for (unsigned position = 0; position < std::min<unsigned>(call.arg_size(), 64); ++position) {
      Value *argument = call.getArgOperand(position);
      bool is_constant = isa<ConstantInt>(argument) || isa<ConstantFP>(argument);
      if (auto *parameter = dyn_cast<Argument>(argument))
        is_constant = parameter->getArgNo() < 64 && (caller_mask >> parameter->getArgNo()) & 1;
      if (is_constant)
        mask |= uint64_t(1) << position;
    }
    return mask;
  };
  {
    std::vector<unsigned> worklist(function_count);
    for (unsigned number = 0; number < function_count; ++number)
      worklist[number] = function_count - 1 - number;
    while (!worklist.empty()) {
      unsigned number = worklist.back();
      worklist.pop_back();
      for (BasicBlock &block : *list_of_functions[number])
        for (Instruction &instruction : block) {
          auto *call = dyn_cast<CallBase>(&instruction);
          Function *callee = call ? call->getCalledFunction() : nullptr;
          if (!callee || callee->isDeclaration())
            continue;
          unsigned callee_number = number_of_function.lookup(callee);
          uint64_t mask = constant_parameters[callee_number] | mask_of_constant_arguments(*call);
          if (mask != constant_parameters[callee_number]) {
            constant_parameters[callee_number] = mask;
            worklist.push_back(callee_number);
          }
        }
    }
  }
  auto passes_constant = [&](const CallBase &call) { return mask_of_constant_arguments(call) != 0; };
  // A private helper (a local function that one function alone calls, and
  // that no other part's own code refers to) is inlined into its caller
  // whatever its size in the whole module, and the interprocedural passes
  // there know every argument it gets. A copy of its caller in another part
  // would call it across the parts: the helper would be exported, and lose
  // both in its home part too. So a function is copied into a part only if
  // each private helper it calls in another part is copied there as well, as
  // a local copy (small, and only called directly), followed the same way.
  SmallPtrSet<const Function *, 32> referenced_by_other_parts;
  for (unsigned part = 0; part < parts; ++part) {
    visited.clear();
    for (Function *function : members_of_part[part])
      LLVMExtForEachGlobalUsedBy(*function, visited, [&](GlobalValue *value) {
        if (auto *function_used = dyn_cast<Function>(value))
          if (!function_used->isDeclaration() && home_of(function_used) != part)
            referenced_by_other_parts.insert(function_used);
      });
  }
  auto is_private_helper = [&](const Function &function) {
    if (!function.hasLocalLinkage() || referenced_by_other_parts.contains(&function))
      return false;
    const Function *only_caller = nullptr;
    for (const Use &use : function.uses()) {
      auto *call = dyn_cast<CallBase>(use.getUser());
      if (!call || !call->isCallee(&use) || (only_caller && only_caller != call->getFunction()))
        return false;
      only_caller = call->getFunction();
    }
    return only_caller != nullptr;
  };
  std::function<bool(const Function &, unsigned, unsigned)> copies_with_private_helpers =
      [&](const Function &copy, unsigned part, unsigned depth) -> bool {
    for (const BasicBlock &block : copy)
      for (const Instruction &instruction : block) {
        auto *call = dyn_cast<CallBase>(&instruction);
        const Function *helper = call ? call->getCalledFunction() : nullptr;
        if (!helper || helper == &copy || helper->isDeclaration() || home_of(helper) == part ||
            !is_private_helper(*helper))
          continue;
        if (depth + 1 > import_depth || weight_of(*helper) > local_import_instruction_limit ||
            !can_import(*helper, passes_constant(*call), depth + 1) ||
            !copies_with_private_helpers(*helper, part, depth + 1))
          return false;
      }
    return true;
  };
  std::vector<SmallPtrSet<Function *, 32>> imports_of_part(parts);
  std::vector<SmallPtrSet<GlobalVariable *, 32>> imported_constants_of_part(parts);
  std::vector<SmallPtrSet<GlobalValue *, 32>> references_of_part(parts);
  std::vector<SmallPtrSet<Function *, 32>> local_imports_of_part(parts);
  for (unsigned part = 0; part < parts; ++part) {
    auto &imports = imports_of_part[part];
    SmallVector<Function *, 256> level(members_of_part[part].begin(), members_of_part[part].end());
    for (unsigned depth = 0; depth <= import_depth && !level.empty(); ++depth) {
      SmallVector<Function *, 256> next_level;
      for (Function *caller : level)
        for (BasicBlock &block : *caller)
          for (Instruction &instruction : block) {
            auto *call = dyn_cast<CallBase>(&instruction);
            Function *callee = call ? call->getCalledFunction() : nullptr;
            // A copy calls functions of any other part, and they are copied
            // in turn; the part's own functions are already there.
            if (!callee || callee->isDeclaration() || home_of(callee) == part ||
                !can_import(*callee, passes_constant(*call), depth) ||
                !copies_with_private_helpers(*callee, part, depth) ||
                !imports.insert(callee).second)
              continue;
            next_level.push_back(callee);
          }
      level = std::move(next_level);
    }

    auto &references = references_of_part[part];
    visited.clear();
    auto note_reference = [&](GlobalValue *value) { references.insert(value); };
    for (Function *function : members_of_part[part])
      LLVMExtForEachGlobalUsedBy(*function, visited, note_reference);
    for (Function *function : imports)
      LLVMExtForEachGlobalUsedBy(*function, visited, note_reference);
    SmallVector<GlobalVariable *, 256> variable_worklist;
    for (GlobalVariable &variable : module.globals())
      if (!variable.isDeclaration() && home_of(&variable) == part)
        variable_worklist.push_back(&variable);
    if (part == 0) {
      for (const GlobalAlias &alias : module.aliases())
        LLVMExtForEachGlobalIn(alias.getAliasee(), visited, note_reference);
      for (const GlobalIFunc &ifunc : module.ifuncs())
        LLVMExtForEachGlobalIn(ifunc.getResolver(), visited, note_reference);
    }
    for (GlobalValue *value : references)
      if (auto *variable = dyn_cast<GlobalVariable>(value))
        variable_worklist.push_back(variable);
    // The initializers of the part's variables and of the constants it
    // copies refer to more values (and copy more constants).
    SmallPtrSet<GlobalVariable *, 32> looked_into;
    auto &imported_constants = imported_constants_of_part[part];
    while (!variable_worklist.empty()) {
      GlobalVariable *variable = variable_worklist.pop_back_val();
      if (!variable->hasInitializer() || !looked_into.insert(variable).second)
        continue;
      if (home_of(variable) != part) {
        if (!variable->isConstant() || !LLVMExtHasPlainPartitionableLinkage(*variable) ||
            pinned_to_part_zero.contains(variable) || variable->isThreadLocal() ||
            large_constant_variables.contains(variable))
          continue;
        imported_constants.insert(variable);
      }
      LLVMExtForEachGlobalIn(variable->getInitializer(), visited, [&](GlobalValue *value) {
        references.insert(value);
        if (auto *referenced_variable = dyn_cast<GlobalVariable>(value))
          variable_worklist.push_back(referenced_variable);
      });
    }

    // A copy that the part's code only calls directly becomes local to the
    // part (see `LLVMExtPartitionPlanPartBitcode`) when it is small: the
    // part then needs no exported definition of it, so
    // its home part can keep it local too, as the whole module does.
    auto is_in_part = [&](const Function *function) {
      return home_of(function) == part || imports.contains(const_cast<Function *>(function));
    };
    auto &local_imports = local_imports_of_part[part];
    for (Function *function : imports) {
      if (weight_of(*function) > local_import_instruction_limit)
        continue;
      bool is_only_called_directly = llvm::all_of(function->uses(), [&](const Use &use) {
        auto *instruction = dyn_cast<Instruction>(use.getUser());
        if (!instruction)
          return false;
        if (!is_in_part(instruction->getFunction()))
          return true;
        auto *call = dyn_cast<CallBase>(instruction);
        return call && call->isCallee(&use);
      });
      if (is_only_called_directly)
        local_imports.insert(function);
    }
    for (Function *function : local_imports)
      references.erase(function);
  }

  // Promote every definition a part refers to in another part, in module
  // order, so the names given to unnamed values do not depend on where the
  // sets keep their pointers.
  auto is_home_value = [&](const GlobalValue *value) {
    if (isa<Function>(value) || isa<GlobalVariable>(value))
      return !value->isDeclaration();
    return true;
  };
  auto crosses_parts = [&](GlobalValue &value) {
    if (!is_home_value(&value))
      return false;
    unsigned home = home_of(&value);
    for (unsigned part = 0; part < parts; ++part)
      if (part != home && references_of_part[part].contains(&value))
        return true;
    return false;
  };
  LinkPromoter promoter(module);
  std::vector<SmallVector<GlobalValue *, 0>> promotions_of_part(parts);
  auto promote = [&](GlobalValue &value) {
    bool was_local = value.hasLocalLinkage();
    promoter.promote(value);
    if (was_local)
      promotions_of_part[home_of(&value)].push_back(&value);
  };
  for (Function &function : module)
    if (crosses_parts(function))
      promote(function);
  for (GlobalVariable &variable : module.globals())
    if (crosses_parts(variable))
      promote(variable);
  for (GlobalAlias &alias : module.aliases())
    if (crosses_parts(alias))
      promote(alias);
  for (GlobalIFunc &ifunc : module.ifuncs())
    if (crosses_parts(ifunc))
      promote(ifunc);

  // What each part keeps of the promoted module: by position in the
  // module's lists of functions and variables, which its bitcode keeps.
  auto *plan = new PartitionPlan();
  plan->list_of_function_roles.assign(parts, std::vector<uint8_t>());
  plan->list_of_variable_roles.assign(parts, std::vector<uint8_t>());
  plan->list_of_promotion_names.assign(parts, std::vector<std::string>());
  for (unsigned part = 0; part < parts; ++part) {
    auto &function_roles = plan->list_of_function_roles[part];
    function_roles.reserve(module.size());
    for (Function &function : module) {
      uint8_t role = PartitionPlan::Drop;
      if (!function.isDeclaration()) {
        if (home_of(&function) == part)
          role = PartitionPlan::Home;
        else if (local_imports_of_part[part].contains(&function))
          role = PartitionPlan::ImportLocally;
        else if (imports_of_part[part].contains(&function))
          role = PartitionPlan::Import;
      }
      function_roles.push_back(role);
    }
    auto &variable_roles = plan->list_of_variable_roles[part];
    variable_roles.reserve(module.global_size());
    for (GlobalVariable &variable : module.globals()) {
      uint8_t role = PartitionPlan::Drop;
      if (!variable.isDeclaration()) {
        if (home_of(&variable) == part)
          role = PartitionPlan::Home;
        else if (imported_constants_of_part[part].contains(&variable))
          role = PartitionPlan::Import;
      }
      variable_roles.push_back(role);
    }
    for (GlobalValue *value : promotions_of_part[part])
      plan->list_of_promotion_names[part].push_back(value->getName().str());
  }

  // The module is written once; each part reads only its own functions'
  // bodies from it (see `LLVMExtPartitionPlanPartModule` and
  // `LLVMExtPartitionPlanPartBitcode`).
  plan->bitcode.reserve(std::max<size_t>(65536, total_instructions * 24));
  raw_svector_ostream stream(plan->bitcode);
  WriteBitcodeToFile(module, stream);
  return reinterpret_cast<LLVMExtPartitionPlanRef>(plan);
#else
  return nullptr;
#endif
}

// The bitcode of part `index` of a module planned by
// `LLVMExtPlanModulePartitions`. It reads the promoted module's bitcode into
// an LLVM context of its own, materializing only the bodies of the part's
// functions and of the functions it copies, so it can run on any thread, at
// the same time as the other parts. What the part does not keep becomes a
// declaration (a function or variable defined in another part) or is
// removed (one it does not use).
//
// A copy the plan chose to make local (small, and every use of it in the part
// a direct call) becomes `internal`: as in the whole module, the inliner and the
// interprocedural passes then see a local function all of whose calls they
// know, and an address taken in another part stays the one real definition's.
// Other copies are `available_externally`.
//
// Returns null and sets `*error_message` (to be freed with
// `LLVMDisposeMessage`) when the bitcode cannot be read.
LLVMMemoryBufferRef LLVMExtPartitionPlanPartBitcode(LLVMExtPartitionPlanRef P, unsigned index,
                                                    char **error_message) {
#if LLVM_VERSION_MAJOR >= 17
  const PartitionPlan &plan = *reinterpret_cast<const PartitionPlan *>(P);
  *error_message = nullptr;
  LLVMContext context;
  Expected<std::unique_ptr<Module>> module_or_error =
      LLVMExtMaterializePartitionModule(plan, index, context);
  if (!module_or_error) {
    *error_message = strdup(toString(module_or_error.takeError()).c_str());
    return nullptr;
  }

  SmallString<0> bitcode;
  bitcode.reserve(plan.bitcode.size() / plan.list_of_function_roles.size() + 65536);
  raw_svector_ostream stream(bitcode);
  WriteBitcodeToFile(**module_or_error, stream);
  auto buffer = MemoryBuffer::getMemBufferCopy(StringRef(bitcode.data(), bitcode.size()),
                                               "crystal-release-partition");
  return wrap(buffer.release());
#else
  *error_message = strdup("release partitions need LLVM 17 or later");
  return nullptr;
#endif
}

// Materializes part `index` of a plan directly into caller-owned context `C`,
// avoiding an extra bitcode round-trip through `MemoryBuffer` and
// `LLVMParseBitcodeInContext2`. `C` must be a fresh `LLVMContext` (as created
// by `LLVM::PartitionPlan#load_part`) so identified struct names and serialized
// bitcode match `LLVMExtPartitionPlanPartBitcode`. When `bitcode_hash_out` is
// non-null, writes the 32-byte BLAKE3 digest of the part's serialized bitcode
// (identical to `BitcodeHash.of_part` on `LLVMExtPartitionPlanPartBitcode`).
//
// Returns null and sets `*error_message` (to be freed with
// `LLVMDisposeMessage`) on failure.
LLVMModuleRef LLVMExtPartitionPlanPartModule(LLVMExtPartitionPlanRef P, unsigned index,
                                             LLVMContextRef C, uint8_t *bitcode_hash_out,
                                             char **error_message) {
#if LLVM_VERSION_MAJOR >= 17
  const PartitionPlan &plan = *reinterpret_cast<const PartitionPlan *>(P);
  *error_message = nullptr;
  Expected<std::unique_ptr<Module>> module_or_error =
      LLVMExtMaterializePartitionModule(plan, index, *unwrap(C));
  if (!module_or_error) {
    *error_message = strdup(toString(module_or_error.takeError()).c_str());
    return nullptr;
  }

  if (bitcode_hash_out) {
    SmallString<0> bitcode;
    bitcode.reserve(plan.bitcode.size() / plan.list_of_function_roles.size() + 65536);
    raw_svector_ostream stream(bitcode);
    WriteBitcodeToFile(**module_or_error, stream);
    auto digest = BLAKE3::hash<32>(
        ArrayRef<uint8_t>(reinterpret_cast<const uint8_t *>(bitcode.data()), bitcode.size()));
    std::memcpy(bitcode_hash_out, digest.data(), digest.size());
  }

  return wrap(module_or_error->release());
#else
  *error_message = strdup("release partitions need LLVM 17 or later");
  return nullptr;
#endif
}

// The size in bytes of the promoted module's bitcode that a plan made by
// `LLVMExtPlanModulePartitions` holds, which its parts read from.
size_t LLVMExtPartitionPlanBitcodeSize(LLVMExtPartitionPlanRef P) {
#if LLVM_VERSION_MAJOR >= 17
  return reinterpret_cast<const PartitionPlan *>(P)->bitcode.size();
#else
  return 0;
#endif
}

void LLVMExtDisposePartitionPlan(LLVMExtPartitionPlanRef P) {
#if LLVM_VERSION_MAJOR >= 17
  delete reinterpret_cast<PartitionPlan *>(P);
#endif
}

// Call `callback` with the name of every function and global variable that
// the module declares and uses: what it needs another object of the link to
// define. Declarations of intrinsics are left out.
void LLVMExtForEachReferencedDeclaration(LLVMModuleRef M,
                                         void (*callback)(void *data, const char *name,
                                                          size_t length),
                                         void *data) {
  Module &module = *unwrap(M);
  for (const Function &function : module)
    if (function.isDeclaration() && !function.isIntrinsic() && !function.use_empty())
      callback(data, function.getName().data(), function.getName().size());
  for (const GlobalVariable &variable : module.globals())
    if (variable.isDeclaration() && !variable.use_empty())
      callback(data, variable.getName().data(), variable.getName().size());
}

// Call `callback` with the name of every definition that
// `LLVMExtSplitOffIslandToBitcode` or `LLVMExtPlanModulePartitions`
// promoted in this module and recorded, in the order they were recorded.
void LLVMExtForEachRecordedPromotion(LLVMModuleRef M,
                                     void (*callback)(void *data, const char *name,
                                                      size_t length),
                                     void *data) {
#if LLVM_VERSION_MAJOR >= 17
  NamedMDNode *promotions = unwrap(M)->getNamedMetadata(LLVMExtPromotionsMetadataName);
  if (!promotions)
    return;
  for (const MDNode *promotion : promotions->operands()) {
    StringRef name = cast<MDString>(promotion->getOperand(0))->getString();
    callback(data, name.data(), name.size());
  }
#endif
}

// Make local again (internal, default visibility) every definition that
// `LLVMExtSplitOffIslandToBitcode` or `LLVMExtPlanModulePartitions`
// promoted in this module and whose name is
// not among the `name_count` strings of `referenced_names` (the declarations
// the other, optimized module still uses), so that an optimization pass such
// as `globaldce` can remove the ones no longer used here either. The record
// of promotions is removed.
//
// Returns the number of definitions made local.
unsigned LLVMExtInternalizeUnreferencedPromotions(LLVMModuleRef M,
                                                  const char *const *referenced_names,
                                                  unsigned name_count) {
#if LLVM_VERSION_MAJOR >= 17
  Module &module = *unwrap(M);
  NamedMDNode *promotions = module.getNamedMetadata(LLVMExtPromotionsMetadataName);
  if (!promotions)
    return 0;

  StringSet<> referenced;
  for (unsigned name_index = 0; name_index < name_count; ++name_index)
    referenced.insert(referenced_names[name_index]);

  unsigned internalized = 0;
  for (const MDNode *promotion : promotions->operands()) {
    StringRef name = cast<MDString>(promotion->getOperand(0))->getString();
    GlobalValue *value = module.getNamedValue(name);
    if (!value || value->isDeclaration() || value->hasLocalLinkage() ||
        referenced.contains(name))
      continue;
    value->setLinkage(GlobalValue::InternalLinkage);
    value->setVisibility(GlobalValue::DefaultVisibility);
    internalized += 1;
  }
  module.eraseNamedMetadata(promotions);
  return internalized;
#else
  return 0;
#endif
}

// The context that owns the metadata node *MD*, or null when *MD* is not a
// node (a string, or a value wrapped as metadata).
LLVMContextRef LLVMExtGetMDNodeContext(LLVMMetadataRef MD) {
  if (auto *node = dyn_cast_or_null<MDNode>(unwrap(MD)))
    return wrap(&node->getContext());
  return nullptr;
}

} // extern "C"
