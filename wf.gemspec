# frozen_string_literal: true

require_relative "lib/wf"

Gem::Specification.new do |s|
  s.name = "wf"
  s.version = Wf::VERSION
  s.summary = "Run workflows of AI coding agents in terminal tabs, recorded as an append-only event log"
  s.authors = ["Kaleb Lape"]
  s.license = "MIT"
  s.required_ruby_version = ">= 3.3" # prism (Bundle) is a default gem from 3.3
  s.files = Dir["lib/**/*.rb", "exe/*", "skill/**/*", "adapters/**/*"]
  s.bindir = "exe"
  s.executables = ["wf"]
  s.add_dependency "tty-cursor", "~> 0.7"
  s.add_dependency "tty-reader", "~> 0.9"
  s.add_dependency "tty-screen", "~> 0.8"
end
