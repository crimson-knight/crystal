require "json"

# Fields present on all inference decisions, plus the evidence produced
# only by retyping, verification or a successful snapshot load.
struct InferenceReport
  include JSON::Serializable

  getter? reused : Bool
  getter reason : String
  getter server_pid : UInt32
  getter retyped_instances : UInt32?
  getter added_methods : UInt32?
  getter removed_methods : UInt32?
  getter replayed_expansions : UInt32?
  getter program_runs : UInt32?
  getter verify_differences : UInt32?
  getter snapshot_load_seconds : Float64?
end
