# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/**/*_test.rb"].exclude("test/herdr_smoke_test.rb")
  t.warning = false
end

desc "Run the acceptance tests only"
Rake::TestTask.new(:at) do |t|
  t.libs << "lib" << "test"
  t.test_files = ["test/acceptance_test.rb"]
end

desc "Adapter smoke test against a real herdr (skips when herdr is absent)"
Rake::TestTask.new(:smoke) do |t|
  t.libs << "lib" << "test"
  t.test_files = ["test/herdr_smoke_test.rb"]
end

task default: :test
