#!/usr/bin/ruby
# frozen_string_literal: true

# Writes etc/vendored_lib/<shard>.json for every shard in shard.lock, and
# etc/vendored_lib/top_level.json for the files directly in lib/.
#
# Each shard manifest names the shard's upstream repository and the commit
# shard.lock pins, gives the sha256 of every file of the committed copy in
# lib/<shard> (and of the same file upstream), and lists the commits of this
# repository that made the copy differ from upstream, each with its reason.
# spec/std/crystal/vendor/vendored_lib_spec.cr checks the committed lib/
# against these manifests, so an edit, an added file or a deleted file fails
# the std specs until it is recorded here.
#
# To change a vendored shard: commit the change, add its commit to
# LIST_OF_FORK_CHANGE_REASONS with a reason, and run this script. It clones
# each upstream repository at the pinned commit, so it needs the network and
# the full history of this repository.
#
#   /usr/bin/ruby scripts/vendored_lib_manifest.rb          # write the manifests
#   /usr/bin/ruby scripts/vendored_lib_manifest.rb --check  # compare lib/ with them, offline

require "digest"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
LIB_DIRECTORY = File.join(ROOT, "lib")
MANIFEST_DIRECTORY = File.join(ROOT, "etc", "vendored_lib")
TOP_LEVEL_MANIFEST = "top_level.json"
MADE_BY = "scripts/vendored_lib_manifest.rb"

# Why each commit of this repository changed a vendored shard away from its
# upstream source. A commit that changes a file under lib/ and is missing here
# stops the script.
LIST_OF_FORK_CHANGE_REASONS = {
  "8031fa1d81ba32509a2f2fb38ce8f0dd312d5f9a" =>
    "Mica, the fork's regex engine, has no possessive quantifiers and no lookbehind. " \
    "markd 0.6.0's TABLE_HEADING_SEPARATOR drops its '+', and table cell separators are " \
    "found in Crystal (Markd::Rule.table_cell_separator? and .split_table_cells) instead " \
    "of TABLE_CELL_SEPARATOR's lookbehind. The results match PCRE2 on the original patterns.",
  "2b6f41a86352c79e71a059e5fbca0d4068e19302" =>
    "CODE_FENCE and CLOSING_CODE_FENCE used lookaheads, which Mica has no support for. " \
    "They are written without lookaround now, with the fence captured as a group, so " \
    "`crystal docs` works on every regex engine. markd's 681 examples pass on PCRE2 and Mica.",
  "6222b86a42b9c3a67d4763930359f27823aab96b" =>
    "Upstream Crystal (#17427) updated GitHub Actions versions; in this copy it bumped " \
    "actions/cache from v3 to v6 in markd's own CI workflow. The file is not compiled.",
  "6591f0dec6c408cc66ab507900985647c48548f6" =>
    "Upstream Crystal (#17024) ran the mbake formatter over every Makefile of the " \
    "repository, this vendored copy's included (`sort |\\` became `sort | \\`). " \
    "The file is not compiled.",
}.freeze

def run(*command, chdir: ROOT)
  output, status = Open3.capture2e(*command, chdir: chdir)
  abort "#{command.join(" ")} failed:\n#{output}" unless status.success?
  output
end

def sha256_of(path)
  Digest::SHA256.file(path).hexdigest
end

# Every file and symbolic link under *directory*, as relative paths, without
# following links (shards adds a `lib -> ..` link inside each shard).
def list_of_entries_under(directory)
  list_of_entries = []
  walk = lambda do |relative|
    Dir.children(File.join(directory, relative)).sort.each do |child|
      child_relative = relative.empty? ? child : File.join(relative, child)
      absolute = File.join(directory, child_relative)
      if File.symlink?(absolute)
        list_of_entries << child_relative
      elsif File.directory?(absolute)
        next if child == ".git"
        walk.call(child_relative)
      else
        list_of_entries << child_relative
      end
    end
  end
  walk.call("")
  list_of_entries.sort
end

def describe_entry(directory, relative)
  absolute = File.join(directory, relative)
  if File.symlink?(absolute)
    {"path" => relative, "symlink_target" => File.readlink(absolute)}
  else
    {"path" => relative, "sha256" => sha256_of(absolute)}
  end
end

def locked_shards
  lock = YAML.safe_load(File.read(File.join(ROOT, "shard.lock")))
  lock.fetch("shards").to_h do |name, entry|
    version = entry.fetch("version")
    commit = version[/\+git\.commit\.([0-9a-f]{40})\z/, 1] or abort "shard.lock pins no commit for #{name}: #{version}"
    [name, {"source" => entry.fetch("git"), "commit" => commit, "version" => version.split("+").first, "checksum" => entry["checksum"]}]
  end
end

def clone_upstream(source, commit, into)
  run("git", "init", "--quiet", into)
  run("git", "-C", into, "fetch", "--quiet", "--depth", "1", source, commit)
  run("git", "-C", into, "checkout", "--quiet", "FETCH_HEAD")
  checked_out = run("git", "-C", into, "rev-parse", "HEAD").strip
  abort "#{source}: expected #{commit}, got #{checked_out}" unless checked_out == commit
end

def git_blob_id(content)
  Digest::SHA1.hexdigest("blob #{content.bytesize}\0#{content}")
end

# The commits, newest first, that changed lib/<shard>/<path> since its content
# last equaled the upstream file (all of them when upstream has no such file).
def list_of_commits_since_upstream(shard, path, upstream_blob_id)
  repository_path = "lib/#{shard}/#{path}"
  head_blob_id, status = Open3.capture2("git", "rev-parse", "--verify", "--quiet", "HEAD:#{repository_path}", chdir: ROOT)
  abort "#{repository_path} is not committed: commit it, then run this script" unless status.success?
  head_blob_id = head_blob_id.strip
  working_blob_id = git_blob_id(File.binread(File.join(LIB_DIRECTORY, shard, path)))
  unless head_blob_id == working_blob_id
    abort "#{repository_path} differs from HEAD: commit the change, then run this script"
  end

  list_of_commits = []
  run("git", "log", "--format=%H", "--", repository_path).split.each do |commit|
    blob_id = run("git", "rev-parse", "#{commit}:#{repository_path}").strip
    break if blob_id == upstream_blob_id
    list_of_commits << commit
  end
  list_of_commits
end

def build_shard_manifest(name, locked, upstream_directory)
  copy_directory = File.join(LIB_DIRECTORY, name)
  abort "lib/#{name} is missing; shard.lock lists it" unless File.directory?(copy_directory)

  list_of_upstream_paths = list_of_entries_under(upstream_directory)
  list_of_files = list_of_entries_under(copy_directory).map do |path|
    entry = describe_entry(copy_directory, path)
    upstream_path = File.join(upstream_directory, path)
    if entry.key?("sha256")
      entry["source_sha256"] = File.file?(upstream_path) && !File.symlink?(upstream_path) ? sha256_of(upstream_path) : nil
    end
    entry
  end

  paths_by_commit = Hash.new { |hash, key| hash[key] = [] }
  list_of_files.each do |entry|
    next unless entry.key?("sha256")
    next if entry["sha256"] == entry["source_sha256"]
    upstream_path = File.join(upstream_directory, entry["path"])
    upstream_blob_id = entry["source_sha256"] && git_blob_id(File.binread(upstream_path))
    list_of_commits = list_of_commits_since_upstream(name, entry["path"], upstream_blob_id)
    abort "lib/#{name}/#{entry["path"]} differs from upstream but no commit changed it" if list_of_commits.empty?
    list_of_commits.each { |commit| paths_by_commit[commit] << entry["path"] }
  end

  list_of_copy_paths = list_of_files.map { |entry| entry["path"] }
  list_of_paths_left_out = (list_of_upstream_paths - list_of_copy_paths).sort

  list_of_fork_changes = paths_by_commit.map do |commit, list_of_paths|
    reason = LIST_OF_FORK_CHANGE_REASONS[commit] or
      abort "#{commit} changed lib/#{name} (#{list_of_paths.join(", ")}): add its reason to LIST_OF_FORK_CHANGE_REASONS"
    date, subject = run("git", "log", "-1", "--format=%cs%x00%s", commit).strip.split("\0", 2)
    {"commit" => commit, "date" => date, "subject" => subject, "reason" => reason, "list_of_paths" => list_of_paths.sort}
  end.sort_by { |change| [change["date"], change["commit"]] }

  list_of_changed_paths = list_of_fork_changes.flat_map { |change| change["list_of_paths"] }.uniq.sort
  note = "The copy of #{name} that the compiler builds from, pinned to #{locked["source"]} at " \
    "#{locked["commit"]} (the commit shard.lock pins). " \
    "shard.lock's checksum covers the upstream tree; this manifest covers the committed copy, " \
    "which every file's sha256 below pins. "
  note += if list_of_changed_paths.empty? && list_of_paths_left_out.empty?
    "The copy matches upstream file for file, apart from the `lib -> ..` link shards adds. "
  else
    "The copy differs from upstream in #{list_of_changed_paths.size} #{list_of_changed_paths.size == 1 ? "file" : "files"} " \
      "(#{list_of_changed_paths.join(", ")}): list_of_fork_changes says which commit changed each and why. " \
      "So `minecart install --frozen` refuses this lib/, and reinstalling from upstream would drop those changes. "
  end
  note += "To change the copy, commit the change, give the commit a reason in #{MADE_BY} and run it again; " \
    "spec/std/crystal/vendor/vendored_lib_spec.cr fails on any edit, added file or deleted file it has not recorded."

  {
    "shard" => name,
    "source" => locked["source"],
    "commit" => locked["commit"],
    "version" => locked["version"],
    "lock_checksum" => locked["checksum"],
    "made_by" => MADE_BY,
    "note" => note,
    "list_of_fork_changes" => list_of_fork_changes,
    "list_of_paths_left_out" => list_of_paths_left_out,
    "list_of_files" => list_of_files,
  }
end

def top_level_paths
  Dir.children(LIB_DIRECTORY).sort.reject { |child| File.directory?(File.join(LIB_DIRECTORY, child)) && !File.symlink?(File.join(LIB_DIRECTORY, child)) }
end

def build_top_level_manifest
  {
    "made_by" => MADE_BY,
    "note" => "The files directly in lib/, outside every shard: .shards.info, which shards writes " \
      "to record what it installed. Every directory in lib/ is a shard with its own manifest here.",
    "list_of_files" => top_level_paths.map { |path| describe_entry(LIB_DIRECTORY, path) },
  }
end

def write_manifests
  shards = locked_shards
  list_of_unlocked = Dir.children(LIB_DIRECTORY).select { |child| File.directory?(File.join(LIB_DIRECTORY, child)) } - shards.keys
  abort "lib/ holds shards shard.lock does not list: #{list_of_unlocked.join(", ")}" unless list_of_unlocked.empty?

  # Build every manifest before writing any, so a stop (a missing reason, say)
  # leaves the committed manifests as they were.
  manifest_by_name = {}
  Dir.mktmpdir("vendored_lib") do |scratch|
    shards.each do |name, locked|
      upstream_directory = File.join(scratch, name)
      clone_upstream(locked["source"], locked["commit"], upstream_directory)
      manifest_by_name[name] = build_shard_manifest(name, locked, upstream_directory)
    end
  end

  FileUtils.mkdir_p(MANIFEST_DIRECTORY)
  Dir.glob(File.join(MANIFEST_DIRECTORY, "*.json")).each { |path| File.delete(path) }
  manifest_by_name.each do |name, manifest|
    File.write(File.join(MANIFEST_DIRECTORY, "#{name}.json"), JSON.pretty_generate(manifest) + "\n")
    puts "#{name}: #{manifest["list_of_files"].size} entries, fork changes: #{manifest["list_of_fork_changes"].size}"
  end
  File.write(File.join(MANIFEST_DIRECTORY, TOP_LEVEL_MANIFEST), JSON.pretty_generate(build_top_level_manifest) + "\n")
end

def entry_matches?(directory, entry)
  absolute = File.join(directory, entry["path"])
  if (target = entry["symlink_target"])
    return File.readlink(absolute) == target if File.symlink?(absolute)
    # A Windows checkout without symbolic links writes the target as the file's content.
    Gem.win_platform? && File.file?(absolute) && File.binread(absolute) == target
  else
    File.file?(absolute) && !File.symlink?(absolute) && sha256_of(absolute) == entry["sha256"]
  end
end

def list_of_problems_in(directory, list_of_files, label)
  return ["#{label}: missing"] unless File.directory?(directory)
  list_of_pinned = list_of_files.map { |entry| entry["path"] }
  list_of_present = list_of_entries_under(directory)
  list_of_problems = list_of_files.reject { |entry| entry_matches?(directory, entry) }.map do |entry|
    File.exist?(File.join(directory, entry["path"])) || File.symlink?(File.join(directory, entry["path"])) ? "#{label}#{entry["path"]}: changed" : "#{label}#{entry["path"]}: missing"
  end
  list_of_problems + (list_of_present - list_of_pinned).map { |path| "#{label}#{path}: not in the manifest" }
end

# What the spec checks beyond the hashes: the manifest agrees with shard.lock,
# every fork change has a reason, and every file that differs from upstream
# is named by a fork change.
def list_of_lock_problems(name, manifest, shards)
  list_of_problems = []
  if (locked = shards[name])
    %w[source commit version].each do |key|
      list_of_problems << "etc/vendored_lib/#{name}.json: #{key} differs from shard.lock" unless manifest[key] == locked[key]
    end
    list_of_problems << "etc/vendored_lib/#{name}.json: lock_checksum differs from shard.lock" unless manifest["lock_checksum"] == locked["checksum"]
  else
    list_of_problems << "etc/vendored_lib/#{name}.json: shard.lock has no #{name}"
  end
  list_of_changed_paths = manifest["list_of_fork_changes"].flat_map { |change| change["list_of_paths"] }
  manifest["list_of_fork_changes"].each do |change|
    list_of_problems << "etc/vendored_lib/#{name}.json: #{change["commit"]} has no reason" if change["reason"].to_s.empty?
  end
  manifest["list_of_files"].each do |entry|
    next unless entry.key?("sha256") && entry["sha256"] != entry["source_sha256"]
    list_of_problems << "lib/#{name}/#{entry["path"]}: differs from upstream with no fork change" unless list_of_changed_paths.include?(entry["path"])
  end
  list_of_problems
end

def check_manifests
  shards = locked_shards
  list_of_problems = []
  list_of_shard_names = Dir.glob(File.join(MANIFEST_DIRECTORY, "*.json")).map { |path| File.basename(path, ".json") } - [File.basename(TOP_LEVEL_MANIFEST, ".json")]
  list_of_shard_names.sort.each do |name|
    manifest = JSON.parse(File.read(File.join(MANIFEST_DIRECTORY, "#{name}.json")))
    list_of_problems.concat(list_of_problems_in(File.join(LIB_DIRECTORY, name), manifest["list_of_files"], "lib/#{name}/"))
    list_of_problems.concat(list_of_lock_problems(name, manifest, shards))
  end
  list_of_problems.concat((shards.keys - list_of_shard_names).map { |name| "etc/vendored_lib/#{name}.json: missing for a shard in shard.lock" })
  top_level = JSON.parse(File.read(File.join(MANIFEST_DIRECTORY, TOP_LEVEL_MANIFEST)))
  list_of_pinned = top_level["list_of_files"].map { |entry| entry["path"] }
  list_of_problems.concat(top_level["list_of_files"].reject { |entry| entry_matches?(LIB_DIRECTORY, entry) }.map { |entry| "lib/#{entry["path"]}: changed or missing" })
  list_of_problems.concat((top_level_paths - list_of_pinned).map { |path| "lib/#{path}: not in the manifest" })
  list_of_directories = Dir.children(LIB_DIRECTORY).select { |child| File.directory?(File.join(LIB_DIRECTORY, child)) && !File.symlink?(File.join(LIB_DIRECTORY, child)) }
  list_of_problems.concat((list_of_directories - list_of_shard_names).map { |name| "lib/#{name}: a shard with no manifest" })

  if list_of_problems.empty?
    puts "lib/ matches etc/vendored_lib (#{list_of_shard_names.size} shards)"
  else
    warn list_of_problems.join("\n")
    exit 1
  end
end

case ARGV
when [] then write_manifests
when ["--check"] then check_manifests
else abort "usage: #{MADE_BY} [--check]"
end
