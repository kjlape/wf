#!/bin/sh
# Installs wf on macOS or Linux, for anyone without Homebrew
# (with it: brew install kjlape/tap/wf):
#
#   curl -fsSL https://github.com/kjlape/wf/releases/latest/download/install.sh | sh
#
# It fetches a release's wf.gem, checks it against its wf.gem.sha256, and
# installs it with the Wf::Install inside it: wf at ~/.local/bin/wf, with
# its own gems, run by the Ruby found here whatever a project pins. The
# result is what bin/install-gem makes, so `wf self-update` updates it.
#
#   WF_VERSION    a release (0.3.0) instead of the latest
#   WF_RUBY       the Ruby to use (3.3 or newer); else ruby on PATH, else
#                 one mise installs, if mise is there
#   WF_PREFIX     where versions and the shim go (default ~/.local/share/wf)
#   WF_LINK_DIR   where the wf link goes (default ~/.local/bin)
#   WF_RELEASES   where releases are (default https://github.com/kjlape/wf/releases)
#   WF_GEM_CACHE  a directory of wf's dependency .gem files, to install offline

set -eu

say() { printf 'install.sh: %s\n' "$*" >&2; }
fail() {
  say "$*"
  exit 1
}

ruby_ok() {
  "$1" -e 'exit(Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("3.3") ? 0 : 1)' >/dev/null 2>&1
}

no_ruby() {
  fail "wf needs Ruby 3.3 or newer${1:+ ($1 is not)}. Get one with your package manager, Homebrew or mise
(mise use -g ruby@3) and run this again, or set WF_RUBY to one; or install wf with
Homebrew instead: brew install kjlape/tap/wf"
}

# Prints the Ruby to install with.
find_ruby() {
  if [ -n "${WF_RUBY:-}" ]; then
    ruby_ok "$WF_RUBY" || no_ruby "$WF_RUBY"
    printf '%s\n' "$WF_RUBY"
    return
  fi
  if command -v ruby >/dev/null 2>&1 && ruby_ok ruby; then
    command -v ruby
    return
  fi
  if command -v mise >/dev/null 2>&1; then
    say "no Ruby 3.3 or newer on PATH; installing one with mise"
    mise install ruby@3 >&2 || fail "mise install ruby@3 failed"
    r="$(mise where ruby@3)/bin/ruby"
    ruby_ok "$r" || no_ruby "$r"
    printf '%s\n' "$r"
    return
  fi
  no_ruby
}

fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1" -o "$2" || fail "could not download $1"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$2" "$1" || fail "could not download $1"
  else
    fail "needs curl or wget to download $1"
  fi
}

main() {
  releases="${WF_RELEASES:-https://github.com/kjlape/wf/releases}"
  releases="${releases%/}"
  if [ -n "${WF_VERSION:-}" ]; then
    url="$releases/download/v${WF_VERSION#v}/wf.gem"
  else
    url="$releases/latest/download/wf.gem"
  fi

  ruby=$(find_ruby)
  tmp=$(mktemp -d 2>/dev/null || mktemp -d -t wf-install)
  trap 'rm -rf "$tmp"' EXIT
  trap 'exit 130' INT TERM

  fetch "$url" "$tmp/wf.gem"
  fetch "$url.sha256" "$tmp/wf.gem.sha256"

  "$ruby" - "$tmp" "$url" <<'RUBY'
require "digest"
require "fileutils"
require "rubygems/package"

tmp, url = ARGV
gem = File.join(tmp, "wf.gem")
sum = File.read("#{gem}.sha256").split.first
unless Digest::SHA256.file(gem).hexdigest == sum
  abort "install.sh: #{url} does not match its sha256 (#{url}.sha256); nothing installed"
end

# The release's own installer, from inside its gem.
src = File.join(tmp, "src")
Gem::Package.new(gem).extract_files(src)
$LOAD_PATH.unshift File.join(src, "lib")
require "wf"
require "wf/install"

home = ENV.fetch("HOME")
cache = ENV["WF_GEM_CACHE"].to_s
install = Wf::Install.new(
  gem: gem, build: "release", from: url,
  local: !cache.empty?, caches: (cache.empty? ? nil : [File.expand_path(cache)]),
  prefix: ENV["WF_PREFIX"].to_s.empty? ? File.join(home, ".local", "share", "wf") : ENV["WF_PREFIX"],
  link_dir: ENV["WF_LINK_DIR"].to_s.empty? ? File.join(home, ".local", "bin") : ENV["WF_LINK_DIR"]
)
begin
  puts install.call
rescue Wf::Install::Failed => e
  abort "install.sh: #{e.message}"
end
puts "update it with: wf self-update"
RUBY
}

# Last, so a download cut short runs nothing.
main "$@"
