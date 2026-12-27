# crystal: strict

require "./frontend_check_request"
require "./memory_limit"

module Crystal
  class FrontendIncrementalSession
    # Pure decisions shared by the session, the state walk and its solver
    # input. The caller supplies observations in check order so an earlier
    # refusal never needs a later file read or target lookup.
    module SessionRules
      ADMISSION    = "A valid retained request can verify unless forced or confirming"
      CONFIRMATION = "Only a confirmation carries a retype count across a full pass"
      PROJECT      = "A retained answer requires the same entry, search paths, profile, options and target"
      SETTINGS     = "The source, library, configured and cache paths and regex engine must all match"
      EVIDENCE     = "Every attempted observation must agree with the source and helper inventories"
      HELPER       = "Only equal successful answers to the same helper call can share one observation"
      OBSERVED     = "Missing and empty observations differ, and commands must report success"
      PUBLICATION  = "Only a warning-free program with complete reusable inputs may be retained"
      RENEWAL      = "Only unchanged inputs and locations on warm requests 1 through 63 can keep a program"

      # Names the next operation, before the caller touches a retained program.
      enum Action : UInt8
        Error
        Verify
        Pause
        Full
        Confirm
      end

      # Validation precedes the heap handoff. Retrying a failed warm read
      # uses the same full pass as an initial request, including a nil count.
      struct Plan
        getter problem : String?
        getter target : String
        getter action : Action
        getter full_action : Action
        getter confirming : UInt32?

        # Chooses the first operation and the fallback for a valid full pass.
        def initialize(request : FrontendCheckRequest, retained : Bool, pause : Bool, @confirming : UInt32?)
          @target = request.target
          @problem = FrontendMemoryLimit.validation_error(request.memory_limit_bytes)
          if @problem.nil? && request.entry_filename.empty?
            @problem = "entry_filename is required"
            @target = ""
          end
          @full_action = if pause
                           Action::Pause
                         elsif @confirming
                           Action::Confirm
                         else
                           Action::Full
                         end
          @action = if @problem
                      Action::Error
                    elsif retained && !request.forces_full_recheck? && @confirming.nil?
                      Action::Verify
                    else
                      @full_action
                    end
        end

        # Names the work completed by a successful full pass.
        def mode : String
          @full_action.confirm? ? "incremental_retype" : "cold_full"
        end

        # Keep the warm origin of a diagnostic separate from the work
        # reported after a successful recovery.
        def diagnostic_mode(recovering : Bool) : String
          recovering ? "incremental_retype" : mode
        end
      end

      # Raw source and library paths are visible as compiler constants even
      # when CrystalPath expands them into the same search directories.
      record CompilerSettings,
        source_path : String,
        library_path : String,
        configured_path : String,
        cache_directory : String,
        uses_mica_regex_engine : Bool

      # Stores the exact input values from the last successful full pass.
      record Project,
        entry_filename : String,
        prelude : String,
        working_directory : String,
        list_of_search_paths : Array(String),
        target_profile_path : String,
        list_of_defines : Array(String),
        list_of_excluded_warning_paths : Array(String),
        target : String,
        settings : CompilerSettings

      struct Project
        # Checks the entry before the prelude, ahead of any search path probes.
        def entry_change(entry : String, prelude : String) : String?
          return "entry file changed" unless entry == @entry_filename
          "prelude changed" unless prelude == @prelude
        end

        # Checks search order before opening the requested profile.
        def path_change(directory : String, paths : Array(String), profile : String) : String?
          return "CRYSTAL_PATH changed" unless directory == @working_directory && paths == @list_of_search_paths
          "target profile changed" unless profile == @target_profile_path
        end

        # Reports profile, define and warning path changes in admission order.
        def option_change(profile_changed : Bool, defines : Array(String), exclusions : Array(String)) : String?
          return "target profile content changed" if profile_changed
          return "defines changed" unless defines == @list_of_defines
          "excluded warning paths changed" unless exclusions == @list_of_excluded_warning_paths
        end

        # Compares the resolved target before the five visible compiler settings.
        def compiler_change(target : String, settings : CompilerSettings) : String?
          return "target changed" unless target == @target
          "compiler settings changed" unless settings == @settings
        end
      end

      # Returns nil only when the caller must use the host triple.
      def self.effective_target(request : String, profile : String?) : String?
        request.empty? ? profile : request
      end

      # The interpreter counts attempts independently of the recording
      # methods. Equal sizes alone cannot detect replacement of a key.
      record Observations,
        blocked : Bool,
        attempts : UInt64,
        completed : UInt64,
        same_source_count : Bool,
        same_sources : Bool,
        same_contents : Bool,
        same_run_count : Bool,
        same_runs : Bool

      struct Observations
        # Requires matching keys and values as well as matching counts.
        def complete? : Bool
          !blocked && attempts == completed && same_source_count && same_sources &&
            same_contents && same_run_count && same_runs
        end
      end

      # Compares a helper invocation with the first answer for those arguments.
      record HelperAnswer, known : Bool, previous : String?, current : String?

      struct HelperAnswer
        # Detects a second, different answer, including loss of output.
        def conflict? : Bool
          known && previous != current
        end

        # Keeps a first answer or a conflicting one as evidence.
        def append? : Bool
          !known || conflict?
        end

        # Accepts only a successful result consistent with any earlier answer.
        def complete? : Bool
          !current.nil? && !conflict?
        end
      end

      # Distinguishes a missing key from a recorded optional read that returned nil.
      def self.observed?(present : Bool, saved : String?, current : String?, *, required : Bool = false) : Bool
        present && saved == current && (!required || !current.nil?)
      end

      # Accepts the same ordered list, including an empty wildcard result.
      def self.same_lookup?(saved : Array(String), current : Array(String)?) : Bool
        !current.nil? && saved == current
      end

      # Allows a successful full pass to retain only independently verifiable inputs.
      def self.publish?(warnings : UInt32, complete : Bool, reusable : Bool) : Bool
        warnings.zero? && complete && reusable
      end

      # Requires the original inventory, stamps and manifest directories at reuse.
      def self.intact?(complete : Bool, inventory : Bool, stamps : Bool, directories : Bool) : Bool
        complete && inventory && stamps && directories
      end

      # Keeps a verified program until renewal, a source edit or location growth.
      def self.keep?(request : UInt8, unmodified : Bool, original_locations : UInt32, locations : UInt32) : Bool
        unmodified && original_locations == locations && 0_u8 < request < 64_u8
      end
    end
  end
end
