# frozen_string_literal: true

require "digest"
require "find"
require "json"

# The runner owner supplies the digest of a read-only receipt and a fresh
# copy of the prefix. A file inside the writable job copy grants no trust.
module MacOSToolchain
  SHA = /\A[0-9a-f]{64}\z/
  class Invalid < StandardError; end
  module_function

  def pins(text)
    rows = text.lines.map(&:split)
    names = rows.map(&:first)
    rows.each do |row|
      name, version, tag, sha = row
      unless row.size == 4 && name.match?(/\A[a-z0-9][a-z0-9@+.-]*\z/) &&
             version.match?(/\A[0-9][a-zA-Z0-9.+-]*_[0-9]+\z/) &&
             tag.match?(/\A[a-z0-9_]+\z/) && sha.match?(SHA)
        raise Invalid, "invalid macOS bottle pin"
      end
    end
    raise Invalid, "missing macOS bottle pins" if rows.empty?
    raise Invalid, "duplicate macOS bottle pin" unless names.uniq == names
    rows
  end

  # SHA-256 of the installed, relocated files is distinct from a bottle's
  # SHA-256. Include the relative names, file types, modes and link targets.
  def tree_digest(path)
    sum = Digest::SHA256.new
    Find.find(path, ignore_error: false) do |item|
      stat = File.lstat(item)
      value = case stat.ftype
              when "directory" then nil
              when "link" then File.readlink(item)
              when "file" then Digest::SHA256.file(item).hexdigest
              else raise Invalid, "unexpected file type in #{path}"
              end
      sum << JSON.generate([item.delete_prefix(path), stat.ftype, stat.mode, value]) << "\n"
    end
    sum.hexdigest
  end

  def installation(prefix, bottles, rows)
    names = rows.map(&:first)
    rows.map do |name, version, _, sha|
      archive = File.join(bottles, sha)
      unless File.file?(archive) && !File.symlink?(archive) && Digest::SHA256.file(archive).hexdigest == sha
        raise Invalid, "archive checksum mismatch for #{name}"
      end
      installed = version.sub(/_0\z/, "")
      cellar = File.join(prefix, "Cellar", name)
      keg = File.join(cellar, installed)
      raise Invalid, "linked installed keg for #{name}" if File.symlink?(keg)
      unless File.directory?(keg) && Dir.children(cellar) == [installed] &&
             File.realpath(File.join(prefix, "opt", name)) == keg
        raise Invalid, "wrong installed version of #{name}"
      end
      begin
        receipt = JSON.parse(File.read(File.join(keg, "INSTALL_RECEIPT.json")))
      rescue JSON::ParserError, SystemCallError
        raise Invalid, "invalid installation receipt for #{name}"
      end
      unless receipt.is_a?(Hash) && receipt.key?("runtime_dependencies")
        raise Invalid, "invalid installation receipt for #{name}"
      end
      dependencies = receipt.fetch("runtime_dependencies")
      unless dependencies.is_a?(Array) && dependencies.all? { |dep| dep.is_a?(Hash) && names.include?(dep["full_name"]) }
        raise Invalid, "unpinned runtime dependency of #{name}"
      end
      [name, tree_digest(keg)]
    end.to_h
  end

  # Called once by the owner, after the normal checked installation.
  def record(prefix, bottles, text)
    rows = pins(text)
    JSON.generate("schema"=>1, "prefix"=>prefix, "pins"=>rows,
                  "installed"=>installation(prefix, bottles, rows)) + "\n"
  end

  def prepared?(env)
    rows = pins(env.fetch("HOMEBREW_BOTTLE_PINS"))
    return false unless env["RUNNER_ENVIRONMENT"] == "self-hosted"
    path = env["CRYSTAL_CI_TOOL_RECEIPT"]
    hash = env["CRYSTAL_CI_TOOL_SHA256"]
    return false if path.nil? && hash.nil?
    raise Invalid, "incomplete tool receipt" unless path && hash && hash.match?(SHA)
    raise Invalid, "invalid tool receipt file" unless File.file?(path) && !File.symlink?(path)
    raw = File.binread(path)
    raise Invalid, "tool receipt checksum mismatch" unless Digest::SHA256.hexdigest(raw) == hash
    receipt = JSON.parse(raw)
    unless receipt.is_a?(Hash) && receipt["schema"] == 1 && receipt["pins"].is_a?(Array) && receipt["installed"].is_a?(Hash)
      raise Invalid, "invalid tool receipt"
    end
    prefix = receipt.fetch("prefix")
    brew = env.fetch("PATH").split(":").map { |dir| File.join(dir, "brew") }.find { |file| File.executable?(file) }
    unless brew && File.dirname(File.dirname(brew)) == prefix && File.realpath(prefix) == prefix
      raise Invalid, "tool receipt belongs to another prefix"
    end
    # A checked, older generation is valid input to the original cold path.
    saved = receipt.fetch("pins")
    unless saved.all? { |row| row.is_a?(Array) && row.all? { |v| v.is_a?(String) } } &&
           pins(saved.map { |row| row.join(" ") }.join("\n")) == saved &&
           receipt["installed"].keys.sort == saved.map(&:first).sort &&
           receipt["installed"].values.all? { |v| v.is_a?(String) && v.match?(SHA) }
      raise Invalid, "invalid recorded pins"
    end
    return false if saved != rows
    actual = installation(prefix, File.join(File.dirname(path), "bottles"), rows)
    actual.each do |name, digest|
      raise Invalid, "installed content mismatch for #{name}" unless digest == receipt["installed"][name]
    end
    true
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    exit 3 unless MacOSToolchain.prepared?(ENV)
    puts "Verified the prepared macOS bottles and installed kegs"
  rescue StandardError => ex
    warn "macOS tools: #{ex.message}"
    exit 1
  end
end
