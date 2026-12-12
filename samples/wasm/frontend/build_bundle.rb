#!/usr/bin/ruby
# Pack Crystal sources into one JSON bundle for the in-browser frontend:
# { "files": { "/mount/relative/path.cr": "source text", ... } }
#
# usage: build_bundle.rb <out.json> [--crystal-path=/a:/b] [--default-args="..."] <mount>=<directory or file> ...
#   Every *.cr file under <directory> lands under <mount>. The std library's
#   compiler and specs are left out: a user program never
#   requires them. A <file> (for example a target profile) lands at <mount>
#   itself. --crystal-path is stored for the page to pass as CRYSTAL_PATH, and
#   --default-args for the page to pass before the file (e.g. a target profile).
require "json"
require "find"

out, *mounts = ARGV
crystal_path = nil
default_args = nil
mounts = mounts.reject do |arg|
  if arg.start_with?("--crystal-path=")
    crystal_path = arg.delete_prefix("--crystal-path=")
  elsif arg.start_with?("--default-args=")
    default_args = arg.delete_prefix("--default-args=").split
  end
end
abort "usage: build_bundle.rb <out.json> <mount>=<dir> ..." if out.nil? || mounts.empty?

SKIPPED_DIRECTORIES = %w[compiler spec samples examples benchmarks docs .git .build node_modules .amber .minecart tmp].freeze
BUNDLED_EXTENSIONS = %w[.cr .ecr .html .js .css .json .yml .pem .dat].freeze
BUNDLED_FILENAMES = %w[shard.yml VERSION SOURCE_DATE_EPOCH].freeze

files = {}
dirs = []
mounts.each do |pair|
  mount, directory = pair.split("=", 2)
  directory = File.expand_path(directory)
  if File.file?(directory)
    files[mount] = File.read(directory, encoding: "UTF-8")
    next
  end
  dirs << mount unless dirs.include?(mount)
  Find.find(directory) do |path|
    if File.directory?(path)
      if path != directory && SKIPPED_DIRECTORIES.include?(File.basename(path))
        Find.prune
      else
        rel_dir = path.delete_prefix(directory).sub(%r{\A/}, "")
        guest_dir = rel_dir.empty? ? mount : (mount == "/" ? "/#{rel_dir}" : File.join(mount, rel_dir))
        dirs << guest_dir unless dirs.include?(guest_dir)
      end
      next
    end
    base = File.basename(path)
    ext = File.extname(path)
    next unless BUNDLED_EXTENSIONS.include?(ext) || BUNDLED_FILENAMES.include?(base)

    relative = path.delete_prefix(directory + "/")
    target_path = mount == "/" ? "/#{relative}" : File.join(mount, relative)
    files[target_path] = File.read(path, encoding: "UTF-8")
  end

  # When mounting the Crystal standard library, keep `compiler/crystal/syntax`
  # and its four lightweight support files so `crystal/syntax_highlighter`
  # (required by Amber V2's exception page) resolves in-browser.
  if File.file?(File.join(directory, "prelude.cr"))
    %w[syntax.cr error.cr exception.cr util.cr warnings.cr].each do |helper|
      src_file = File.join(directory, "compiler", "crystal", helper)
      next unless File.file?(src_file)
      guest = mount == "/" ? "/compiler/crystal/#{helper}" : File.join(mount, "compiler", "crystal", helper)
      files[guest] = File.read(src_file, encoding: "UTF-8")
    end
    syntax_dir = File.join(directory, "compiler", "crystal", "syntax")
    if File.directory?(syntax_dir)
      guest_syntax_dir = mount == "/" ? "/compiler/crystal/syntax" : File.join(mount, "compiler", "crystal", "syntax")
      dirs << guest_syntax_dir unless dirs.include?(guest_syntax_dir)
      Dir.children(syntax_dir).sort.each do |entry|
        next unless entry.end_with?(".cr")
        files[File.join(guest_syntax_dir, entry)] = File.read(File.join(syntax_dir, entry), encoding: "UTF-8")
      end
    end
  end
end

bundle = { "dirs" => dirs.sort, "files" => files }
bundle["crystal_path"] = crystal_path if crystal_path
bundle["default_args"] = default_args if default_args
File.write(out, JSON.generate(bundle))
bytes = files.values.sum(&:bytesize)
puts "#{files.size} files, #{bytes} bytes of source, #{File.size(out)} bytes of JSON -> #{out}"
