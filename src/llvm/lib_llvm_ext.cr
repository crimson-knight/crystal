require "./lib_llvm"
{% if flag?(:win32) %}
  @[Link(ldflags: "#{__DIR__}/ext/llvm_ext.obj")]
{% else %}
  @[Link(ldflags: "#{__DIR__}/ext/llvm_ext.o")]
{% end %}
lib LibLLVMExt
  alias Char = LibC::Char
  alias Int = LibC::Int
  alias UInt = LibC::UInt
  alias SizeT = LibC::SizeT

  {% if LibLLVM::IS_LT_90 %}
    fun di_builder_create_enumerator = LLVMExtDIBuilderCreateEnumerator(builder : LibLLVM::DIBuilderRef, name : Char*, name_len : SizeT, value : Int64, is_unsigned : LibLLVM::Bool) : LibLLVM::MetadataRef
    fun clear_current_debug_location = LLVMExtClearCurrentDebugLocation(b : LibLLVM::BuilderRef)
  {% end %}

  fun create_operand_bundle = LLVMExtCreateOperandBundle(tag : Char*, tag_len : SizeT,
                                                         args : LibLLVM::ValueRef*,
                                                         num_args : UInt) : LibLLVM::OperandBundleRef

  fun dispose_operand_bundle = LLVMExtDisposeOperandBundle(bundle : LibLLVM::OperandBundleRef)

  fun build_call_with_operand_bundles = LLVMExtBuildCallWithOperandBundles(LibLLVM::BuilderRef, LibLLVM::TypeRef, fn : LibLLVM::ValueRef,
                                                                           args : LibLLVM::ValueRef*, num_args : UInt,
                                                                           bundles : LibLLVM::OperandBundleRef*, num_bundles : UInt,
                                                                           name : Char*) : LibLLVM::ValueRef

  fun build_invoke_with_operand_bundles = LLVMExtBuildInvokeWithOperandBundles(LibLLVM::BuilderRef, ty : LibLLVM::TypeRef, fn : LibLLVM::ValueRef,
                                                                               args : LibLLVM::ValueRef*, num_args : UInt,
                                                                               then : LibLLVM::BasicBlockRef, catch : LibLLVM::BasicBlockRef,
                                                                               bundles : LibLLVM::OperandBundleRef*, num_bundles : UInt,
                                                                               name : Char*) : LibLLVM::ValueRef

  fun set_target_machine_global_isel = LLVMExtSetTargetMachineGlobalISel(t : LibLLVM::TargetMachineRef, enable : LibLLVM::Bool)
  fun set_wasm_exception_handling = LLVMExtSetWasmExceptionHandling(t : LibLLVM::TargetMachineRef)

  fun sort_function_declarations_by_name = LLVMExtSortFunctionDeclarationsByName(m : LibLLVM::ModuleRef)
  fun sort_by_name = LLVMExtSortModuleByName(m : LibLLVM::ModuleRef)
  fun get_md_node_context = LLVMExtGetMDNodeContext(md : LibLLVM::MetadataRef) : LibLLVM::ContextRef

  fun module_can_be_split = LLVMExtModuleCanBeSplit(m : LibLLVM::ModuleRef) : LibLLVM::Bool
  fun split_module_to_bitcode = LLVMExtSplitModuleToBitcode(m : LibLLVM::ModuleRef, parts : UInt,
                                                            callback : (Void*, UInt, LibLLVM::MemoryBufferRef ->),
                                                            data : Void*) : UInt
  fun split_off_island_to_bitcode = LLVMExtSplitOffIslandToBitcode(m : LibLLVM::ModuleRef, prefixes : Char**, prefix_count : UInt,
                                                                   import_instruction_limit : UInt,
                                                                   import_depth : UInt) : LibLLVM::MemoryBufferRef
  type PartitionPlanRef = Void*

  fun plan_module_partitions = LLVMExtPlanModulePartitions(m : LibLLVM::ModuleRef, parts : UInt,
                                                           cluster_share : LibC::Double,
                                                           import_instruction_limit : UInt,
                                                           import_depth : UInt,
                                                           local_import_instruction_limit : UInt,
                                                           wider_import_instruction_limit : UInt,
                                                           import_limit_decay : LibC::Double) : PartitionPlanRef
  fun partition_plan_part_bitcode = LLVMExtPartitionPlanPartBitcode(plan : PartitionPlanRef, index : UInt,
                                                                    error_message : Char**) : LibLLVM::MemoryBufferRef
  fun partition_plan_bitcode_size = LLVMExtPartitionPlanBitcodeSize(plan : PartitionPlanRef) : SizeT
  fun dispose_partition_plan = LLVMExtDisposePartitionPlan(plan : PartitionPlanRef)
  fun for_each_referenced_declaration = LLVMExtForEachReferencedDeclaration(m : LibLLVM::ModuleRef,
                                                                            callback : (Void*, Char*, SizeT ->),
                                                                            data : Void*)
  fun for_each_recorded_promotion = LLVMExtForEachRecordedPromotion(m : LibLLVM::ModuleRef,
                                                                    callback : (Void*, Char*, SizeT ->),
                                                                    data : Void*)
  fun internalize_unreferenced_promotions = LLVMExtInternalizeUnreferencedPromotions(m : LibLLVM::ModuleRef, referenced_names : Char**,
                                                                                     name_count : UInt) : UInt
  fun run_function_passes_in_batches = LLVMExtRunFunctionPassesInBatches(m : LibLLVM::ModuleRef,
                                                                         functions : LibLLVM::ValueRef*,
                                                                         function_count : UInt,
                                                                         passes : Char*,
                                                                         tm : LibLLVM::TargetMachineRef,
                                                                         batch_size : UInt,
                                                                         release_free_memory : LibLLVM::Bool,
                                                                         batches_cleared : UInt64*,
                                                                         first_batch : UInt*,
                                                                         last_batch : UInt*,
                                                                         error_message : Char**) : LibLLVM::Bool
end
