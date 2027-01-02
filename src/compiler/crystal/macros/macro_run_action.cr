# crystal: strict

# Chooses the next step for a cached helper or a private linker output.
enum Crystal::MacroRunAction : UInt8
  Write
  Rename
  Run
  Refuse

  # Only a finished private link can replace the public name. A cached
  # file also needs matching dependencies before a reader can run it.
  def self.decide(*, staged : Bool, regular : Bool, nonempty : Bool, executable : Bool, current : Bool) : self
    ready = regular && nonempty && executable
    if staged
      ready ? Rename : Refuse
    else
      ready && current ? Run : Write
    end
  end

  # Checks the file left by the linker or found at the published name.
  def self.for_file(path : String, *, staged : Bool, current : Bool) : self
    entry = File.info?(path, follow_symlinks: false)
    decide(staged: staged, regular: !!entry && entry.file?, nonempty: !!entry && entry.size > 0_u8,
      executable: File::Info.executable?(path), current: current)
  end
end
