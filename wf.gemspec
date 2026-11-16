# frozen_string_literal: true

require_relative "lib/wf"

Gem::Specification.new do |s|
  s.name = "wf"
  s.version = Wf::VERSION
  s.summary = "Run workflows of AI coding agents in terminal tabs, recorded as an append-only event log"
  s.authors = ["Kaleb Lape"]
  s.license = "MIT"
  s.required_ruby_version = ">= 3.2"
  s.files = Dir["lib/**/*.rb", "exe/*"]
  s.bindir = "exe"
  s.executables = ["wf"]
end
