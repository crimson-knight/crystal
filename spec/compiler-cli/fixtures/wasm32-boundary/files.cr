require "./wasm_boundary"

sandbox = WasmBoundary.sandbox

WasmBoundary.observe("io.stdout_stderr") do
  STDERR.puts "stderr line"
  {"works", "STDOUT and STDERR"}
end

WasmBoundary.observe("io.stdin") do
  text = STDIN.gets_to_end
  text == "line from the host\n" ? {"works", "STDIN.gets_to_end reads what the host pipes in"} : {"no", "read #{text.inspect}"}
end

WasmBoundary.observe("io.argv_env") do
  ARGV == ["first", "second"] && ENV["WASM_HOST"]? ? {"works", "ARGV and ENV from the host"} : {"no", "ARGV #{ARGV.inspect}"}
end

WasmBoundary.observe("io.env_set") do
  ENV["PROBE_SET"] = "value"
  ENV["PROBE_SET"]? == "value" ? {"works", "ENV[]= inside the module"} : {"no", "ENV[]= did not stick"}
end

path = File.join(sandbox, "probe.txt")

WasmBoundary.observe("files.write_read") do
  File.write(path, "hello file\n")
  File.open(path, "a", &.print("second line\n"))
  text = File.read(path)
  lines = File.read_lines(path)
  text == "hello file\nsecond line\n" && lines.size == 2 ? {"works", "File.write, append, File.read inside a preopened directory"} : {"no", text.inspect}
end

WasmBoundary.observe("files.seek_info") do
  File.open(path) do |file|
    file.seek(6)
    word = file.read_string(4)
    size = file.info.size
    word == "file" && size == 23 ? {"works", "File#seek and File#info"} : {"no", "#{word.inspect} #{size}"}
  end
end

WasmBoundary.observe("files.outside_preopen") do
  begin
    File.read("/etc/hosts")
    {"no", "read /etc/hosts outside every preopened directory"}
  rescue File::Error
    {"works", "a path outside the preopened directories raises File::Error"}
  end
end

WasmBoundary.observe("files.directories") do
  directory = File.join(sandbox, "probe_dir")
  Dir.mkdir(directory)
  Dir.mkdir(File.join(directory, "inner"))
  File.write(File.join(directory, "a.txt"), "a")
  list_of_names = Dir.children(directory).sort
  exists = Dir.exists?(File.join(directory, "inner"))
  if list_of_names == ["a.txt", "inner"] && exists
    {"works", "Dir.mkdir, Dir.children, Dir.exists?"}
  else
    {"no", list_of_names.inspect}
  end
end

WasmBoundary.observe("files.mkdir_p") do
  begin
    Dir.mkdir_p(File.join(sandbox, "deep", "deeper"))
    {"works", "Dir.mkdir_p"}
  rescue error : File::Error
    {"partly", "Dir.mkdir_p of an absolute path raises at a parent outside the preopened directory (#{error.message}); create each level with Dir.mkdir"}
  end
end

WasmBoundary.observe("files.rename") do
  renamed = File.join(sandbox, "renamed.txt")
  File.rename(path, renamed)
  File.exists?(renamed) && !File.exists?(path) ? {"works", "File.rename"} : {"no", "rename left the old name"}
end

WasmBoundary.observe("files.delete") do
  doomed = File.join(sandbox, "doomed.txt")
  File.write(doomed, "x")
  File.delete(doomed)
  File.exists?(doomed) ? {"no", "the file is still there"} : {"works", "File.delete"}
end

WasmBoundary.observe("files.tempfile") do
  tempfile = File.tempfile("probe", dir: sandbox)
  tempfile.print("temporary")
  tempfile.close
  text = File.read(tempfile.path)
  text == "temporary" ? {"works", "File.tempfile(dir: a preopened directory)"} : {"no", text.inspect}
end

WasmBoundary.observe("files.permissions") do
  File.chmod(File.join(sandbox, "renamed.txt"), 0o600)
  {"works", "File.chmod"}
end

WasmBoundary.observe("files.realpath") do
  real = File.realpath(sandbox)
  {"works", "File.realpath gives #{real}"}
end

WasmBoundary.observe("files.current_dir") do
  current = Dir.current
  {"works", "Dir.current is #{current}"}
end
