# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "rax/canonical_json"

module Rax
  # A project's directory in the session store (design 8.1):
  #
  #   $RAX_HOME/projects/<name>-<hash>/
  #     project.json  lock  journal.jsonl  blobs/  snapshots/<turn>.bin  index.json  scratch/
  #
  # Files are 0600 and directories 0700; snapshots, the index and project.json are written atomically.
  class Store
    KEEP_SNAPSHOTS = 3

    def self.home(env = ENV)
      return File.expand_path(env["RAX_HOME"]) if env["RAX_HOME"] && !env["RAX_HOME"].empty?

      data = env["XDG_DATA_HOME"].to_s.empty? ? File.join(Dir.home, ".local", "share") : env["XDG_DATA_HOME"]
      File.join(data, "rax")
    end

    # The git top level of dir, or dir itself when it is not in git; always a real path.
    def self.project_root(dir)
      dir = File.realpath(dir)
      at = dir
      loop do
        return at if File.exist?(File.join(at, ".git"))

        parent = File.dirname(at)
        return dir if parent == at

        at = parent
      end
    end

    def self.key(project)
      name = File.basename(project).gsub(/[^A-Za-z0-9._-]/, "_")
      name = "root" if name.empty? || name.start_with?(".")
      "#{name[0, 40]}-#{Digest::SHA256.hexdigest(project)[0, 16]}"
    end

    attr_reader :home, :project, :dir

    def initialize(home, project)
      @home = home
      @project = project
      @dir = File.join(home, "projects", self.class.key(project))
      @lock = nil
    end

    def path(*parts) = File.join(@dir, *parts)
    def scratch = path("scratch")
    def exist? = File.directory?(@dir)

    # Creates the directory and its fixed parts; the owner only.
    def create!
      [@home, File.join(@home, "projects"), @dir, path("snapshots"), scratch].each do |d|
        next if File.directory?(d)

        Dir.mkdir(d, 0o700)
        fsync_dir(File.dirname(d))
      end
      write_atomic(path("project.json"), JSON.generate("project" => @project) + "\n") unless File.exist?(path("project.json"))
    end

    # Takes the project's lock without waiting. True when this process now owns the session (design 8.6).
    def lock!
      FileUtils.mkdir_p(File.join(@home, "projects"), mode: 0o700)
      Dir.mkdir(@dir, 0o700) unless File.directory?(@dir)
      file = File.open(path("lock"), File::RDWR | File::CREAT, 0o600)
      if file.flock(File::LOCK_EX | File::LOCK_NB)
        @lock = file
        true
      else
        file.close
        false
      end
    end

    def unlock
      @lock&.close
      @lock = nil
    end

    def owner? = !@lock.nil?

    def write_atomic(target, bytes)
      tmp = "#{target}.tmp-#{Process.pid}"
      File.open(tmp, File::WRONLY | File::CREAT | File::TRUNC | File::BINARY, 0o600) do |f|
        f.write(bytes)
        f.fsync
      end
      File.rename(tmp, target)
      fsync_dir(File.dirname(target))
    end

    # Writes a snapshot's bytes without reading them, and keeps the last three.
    def write_snapshot(turn, bytes)
      write_atomic(path("snapshots", format("%06d.bin", turn)), bytes)
      snapshots.reverse.drop(KEEP_SNAPSHOTS).each { |t| File.delete(path("snapshots", format("%06d.bin", t))) }
    end

    def snapshots
      Dir.glob(path("snapshots", "*.bin")).filter_map { File.basename(_1, ".bin")[/\A\d+\z/]&.to_i }.sort
    end

    def read_snapshot(turn)
      file = path("snapshots", format("%06d.bin", turn))
      File.exist?(file) ? File.binread(file) : nil
    end

    def write_index(index) = write_atomic(path("index.json"), CanonicalJSON.generate(index) + "\n")

    def read_index
      JSON.parse(File.read(path("index.json")))
    rescue SystemCallError, JSON::ParserError
      nil
    end

    # Moves the project's directory, scratch included, to archive/ (design 8.7). Returns the archive's path.
    def archive!
      dest_root = File.join(@home, "archive")
      Dir.mkdir(dest_root, 0o700) unless File.directory?(dest_root)
      dest = File.join(dest_root, "#{File.basename(@dir)}-#{Time.now.utc.strftime('%Y%m%dT%H%M%S%LZ')}")
      File.rename(@dir, dest)
      fsync_dir(File.dirname(@dir))
      fsync_dir(dest_root)
      dest
    end

    private

    def fsync_dir(dir)
      File.open(dir, File::RDONLY) { |d| d.fsync }
    end
  end
end
