# frozen_string_literal: true

module Wf
  module Tui
    # The code a TUI runs, as one value: the newest modification time of the
    # files under lib/ and of exe/wf, from the gem's root (not the cwd). A TUI
    # whose start stamp is older than a fresh one runs older code than the
    # code on disk.
    module CodeStamp
      ROOT = File.expand_path("../../..", __dir__)

      module_function

      # nil when nothing could be read.
      def of(root = ROOT)
        files = Dir.glob(File.join(root, "lib", "**", "*")) << File.join(root, "exe", "wf")
        files.filter_map { |f| mtime(f) }.max
      end

      # A file that vanished between the glob and the stat counts for nothing.
      def mtime(path)
        File.file?(path) ? File.mtime(path) : nil
      rescue SystemCallError
        nil
      end
    end
  end
end
