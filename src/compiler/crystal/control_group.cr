module Crystal
  # Reading the limits a Linux control group (cgroup) sets on the compiler,
  # shared by the memory limit (`MemoryBudget.cgroup_limit_bytes`) and the
  # CPU limit (`MachineCores.cgroup_cpu_limit`).
  module ControlGroup
    # Yields the directory of *group* under *root*, then each directory
    # above it, up to *root* itself: a parent's limit binds the process too.
    def self.each_group_up_to_root(root : String, group : String, &) : Nil
      list_of_names = group.split('/').reject(&.empty?)
      list_of_names.size.downto(0) do |count|
        yield File.join([root] + list_of_names.first(count))
      end
    end

    # The stripped text of the control-group file at *path*, `nil` when it
    # is missing or empty.
    def self.read_limit_file(path : String) : String?
      File.read(path).strip.presence
    rescue File::Error
      nil
    end
  end
end
