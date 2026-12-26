#!/usr/bin/ruby
# Packs public frontend inputs as UTF-8 JSON. "dirs" holds absolute guest
# directories (including empty wildcard roots), "files" maps guest paths to
# text, and optional "crystal_path" and "default_args" set page defaults.
#
# Usage: build_bundle.rb out.json [--crystal-path=/stdlib:/work/lib] [--default-args="..."] /stdlib=src /work=app /profile.json=profile.json
#
# Directory mounts include regular .cr, .ecr and shard.yml files. A stdlib
# root with prelude.cr also includes the compiler syntax files and their
# helpers for crystal/syntax_highlighter. Each additional public asset needs
# its own explicit file mount. Every mounted file is browser-downloadable.
# Report skipped trees on stderr. Support directories like examples and
# docs can contain required sources below src. Skip those names only at
# project and lib/<shard> roots, including nested dependencies.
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
abort "usage: build_bundle.rb <out.json> /mount=<directory or file> ..." if out.nil? || mounts.empty?

SKIPPED_DIRECTORIES = %w[compiler spec .git .build node_modules].freeze
PROJECT_DIRECTORIES = %w[samples examples benchmarks docs .amber .minecart tmp].freeze
SYNTAX_DIRECTORIES = %w[compiler compiler/crystal compiler/crystal/syntax].freeze
SYNTAX_HELPERS = %w[syntax.cr error.cr exception.cr util.cr warnings.cr].freeze

def public_text(path)
  text = File.read(path, encoding: "UTF-8")
  abort "invalid UTF-8 source: #{path}" unless text.valid_encoding?
  text
end

files = {}
dirs = {}
skipped = []
mounts.each do |pair|
  mount, source = pair.split("=", 2)
  # Ruby can preserve leading double slashes that the guest normalizes away.
  unless mount.to_s.start_with?("/") && !mount.start_with?("//") && File.expand_path(mount) == mount && !source.to_s.empty?
    abort "invalid mount: #{pair}"
  end
  root = File.expand_path(source)
  abort "missing source: #{source}" unless File.exist?(root)
  abort "invalid mount: #{pair}" if File.symlink?(root)
  if File.file?(root)
    abort "invalid mount: #{pair}" if mount == "/"
    files[mount] = public_text(root)
    next
  end
  abort "invalid mount: #{pair}" unless File.directory?(root)

  prelude = File.join(root, "prelude.cr")
  stdlib = !File.symlink?(prelude) && File.file?(prelude)
  source_tree = File.basename(root) == "src" || File.basename(mount) == "src"
  Find.find(root, ignore_error: false) do |path|
    stat = File.lstat(path)
    relative = path.delete_prefix(root).delete_prefix("/")
    guest = relative.empty? ? mount : File.join(mount, relative)
    if stat.symlink?
      skipped << "skipped symlink: #{guest}"
      Find.prune
    end
    base = File.basename(path)
    if stat.directory?
      unless relative.empty?
        skip = if relative == "compiler" || relative.start_with?("compiler/")
                 !stdlib || !SYNTAX_DIRECTORIES.include?(relative)
               elsif PROJECT_DIRECTORIES.include?(base)
                 !source_tree && relative.match?(%r{\A(?:lib/[^/]+/)*[^/]+\z})
               else
                 SKIPPED_DIRECTORIES.include?(base)
               end
        if skip
          skipped << "skipped directory: #{guest}"
          Find.prune
        end
      end
      dirs[guest] = true
      next
    end
    next unless stat.file?
    if relative.start_with?("compiler/")
      parent = File.dirname(relative)
      next unless (parent == "compiler/crystal/syntax" && base.end_with?(".cr")) ||
                  (parent == "compiler/crystal" && SYNTAX_HELPERS.include?(base))
    else
      next unless base.end_with?(".cr", ".ecr") || base == "shard.yml"
    end
    files[guest] = public_text(path)
  end
end

# Check implicit parents too, in either order of the mounts.
(dirs.keys + files.keys).each do |guest|
  directory = dirs.key?(guest) ? guest : File.dirname(guest)
  until directory == "/"
    abort "mount conflict: #{directory}" if files.key?(directory)
    directory = File.dirname(directory)
  end
end

bundle = { "dirs" => dirs.keys.sort, "files" => files }
bundle["crystal_path"] = crystal_path if crystal_path
bundle["default_args"] = default_args if default_args
File.write(out, JSON.generate(bundle))
skipped.each { |message| warn message }
bytes = files.values.sum(&:bytesize)
puts "#{files.size} files, #{bytes} bytes of source, #{File.size(out)} bytes of JSON -> #{out}"
