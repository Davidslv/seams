# frozen_string_literal: true

require "tmpdir"
require "rails/generators"
require "rails/generators/test_case"
require "generators/seams/install/install_generator"

RSpec.describe Seams::Generators::InstallGenerator do
  let(:destination_root) { File.expand_path("../../../tmp/install_generator", __dir__) }

  def prepare_destination
    FileUtils.rm_rf(destination_root)
    FileUtils.mkdir_p(destination_root)
    FileUtils.mkdir_p(File.join(destination_root, "config/initializers"))
    FileUtils.mkdir_p(File.join(destination_root, "lib/tasks"))
  end

  def run_generator(args = [])
    described_class.start(args, destination_root: destination_root)
  end

  def assert_file(path)
    full = File.join(destination_root, path)
    expect(File.exist?(full)).to be(true), "expected #{path} to be created"
    yield(File.read(full)) if block_given?
  end

  before { prepare_destination }

  describe "#create_initializer" do
    before { run_generator }

    it "creates config/initializers/seams.rb" do
      assert_file "config/initializers/seams.rb" do |content|
        expect(content).to include("Seams.configure")
        expect(content).to include("config.event_bus_adapter")
        expect(content).to include("config.observability_adapter")
      end
    end
  end

  describe "#create_engines_directory" do
    before { run_generator }

    it "creates an engines/ directory with a .keep file" do
      assert_file "engines/.keep"
    end
  end

  describe "#create_rake_tasks" do
    before { run_generator }

    it "creates lib/tasks/seams.rake with the canonical tasks" do
      assert_file "lib/tasks/seams.rake" do |content|
        [
          "namespace :seams",
          "task list:",
          "task :test, [:engine]",
          "task :quality, [:engine]",
          "task audit:",
          "orphan_subscriptions"
        ].each { |snippet| expect(content).to include(snippet.tr("\\", "")) }
      end
    end
  end

  describe "#append_engines_to_eager_load" do
    before { run_generator }

    it "creates config/seams_engines.rb that requires every engine" do
      assert_file "config/seams_engines.rb" do |content|
        expect(content).to include("$LOAD_PATH.unshift")
        expect(content).to include("require engine_name")
        expect(content).to include("engines/")
      end
    end
  end

  describe "#wire_engines_into_application_rb" do
    let(:application_rb) do
      <<~RB
        require_relative "boot"

        require "rails"
        Bundler.require(*Rails.groups)

        module Host
          class Application < Rails::Application
          end
        end
      RB
    end

    before do
      FileUtils.mkdir_p(File.join(destination_root, "config"))
      File.write(File.join(destination_root, "config/application.rb"), application_rb)
      run_generator
    end

    it "injects require_relative \"seams_engines\" after Bundler.require" do
      assert_file "config/application.rb" do |content|
        expect(content).to match(/Bundler\.require\(\*Rails\.groups\)\n+require_relative "seams_engines"/)
      end
    end
  end

  describe "#create_ci_workflow" do
    before { run_generator }

    it "creates .github/workflows/ci.yml with engine-matrix testing" do
      assert_file ".github/workflows/ci.yml" do |content|
        expect(content).to include("name: CI")
        expect(content).to include("test_engine")
        expect(content).to include("matrix:")
        expect(content).to include("brakeman")
        expect(content).to include("bundle-audit")
      end
    end
  end

  describe "#create_bin_seams" do
    before { run_generator }

    it "creates an executable bin/seams wrapper" do
      assert_file "bin/seams" do |content|
        expect(content).to include("Usage: bin/seams")
        expect(content).to include("seams:engine")
      end

      full = File.join(destination_root, "bin/seams")
      expect(File.executable?(full)).to be(true)
    end
  end

  describe "#create_host_rubocop" do
    it "creates .rubocop.yml so generated engines' inherit_from resolves" do
      run_generator
      assert_file ".rubocop.yml" do |content|
        expect(content).to include("AllCops:")
        expect(content).to include("Exclude:")
      end
    end

    it "does not overwrite an existing host .rubocop.yml, but appends an engines exclude" do
      File.write(File.join(destination_root, ".rubocop.yml"), "# host's own config\n")
      run_generator
      content = File.read(File.join(destination_root, ".rubocop.yml"))
      expect(content).to start_with("# host's own config\n")
      expect(content).to include('"engines/**/*"')
    end

    it "is idempotent — repeated runs do not duplicate the engines exclude" do
      File.write(File.join(destination_root, ".rubocop.yml"), "# host's own config\n")
      run_generator
      first = File.read(File.join(destination_root, ".rubocop.yml"))
      run_generator
      second = File.read(File.join(destination_root, ".rubocop.yml"))
      expect(second).to eq(first)
    end
  end

  describe "#create_deployment_templates" do
    before { run_generator }

    it "creates a Dockerfile that references engines/" do
      assert_file "Dockerfile" do |content|
        expect(content).to include("FROM ruby:")
        expect(content).to include("engines/")
      end
    end

    it "creates bin/docker-entrypoint that runs db:prepare" do
      assert_file "bin/docker-entrypoint" do |content|
        expect(content).to include("db:prepare")
      end
    end

    it "creates a Procfile with web + worker entries" do
      assert_file "Procfile" do |content|
        expect(content).to include("web:")
        expect(content).to include("worker:")
      end
    end

    it "creates a Kamal deploy.yml skeleton" do
      assert_file "config/deploy.yml" do |content|
        expect(content).to include("service:")
        expect(content).to include("STRIPE_SECRET_KEY")
        expect(content).to include("CACHE_DATABASE_URL")
      end
    end

    it "marks bin/docker-entrypoint as executable" do
      full = File.join(destination_root, "bin/docker-entrypoint")
      expect(File.executable?(full)).to be(true)
    end

    # Run the generated script with a stub `bundle` that logs its args,
    # so the test checks what the entrypoint does, not its text. The
    # Dockerfile's CMD is `bundle exec rails server -b 0.0.0.0`, where
    # `server` is the 4th argument.
    describe "running bin/docker-entrypoint" do
      let(:stub_dir) { Dir.mktmpdir("entrypoint-stub") }
      let(:log)      { File.join(stub_dir, "bundle.log") }

      before do
        File.write(File.join(stub_dir, "bundle"), "#!/bin/sh\necho \"$*\" >> \"#{log}\"\n")
        FileUtils.chmod(0o755, File.join(stub_dir, "bundle"))
      end

      after { FileUtils.rm_rf(stub_dir) }

      def run_entrypoint(*command)
        env = { "PATH" => "#{stub_dir}:#{ENV.fetch("PATH")}" }
        system(env, File.join(destination_root, "bin/docker-entrypoint"), *command, exception: true)
        File.exist?(log) ? File.readlines(log, chomp: true) : []
      end

      it "runs db:prepare before the Dockerfile's web command" do
        expect(run_entrypoint("bundle", "exec", "rails", "server", "-b", "0.0.0.0"))
          .to eq(["exec rails db:prepare", "exec rails server -b 0.0.0.0"])
      end

      it "runs db:prepare before ./bin/rails server" do
        expect(run_entrypoint("bundle", "exec", "./bin/rails", "server").first).to eq("exec rails db:prepare")
      end

      it "skips db:prepare for a worker" do
        expect(run_entrypoint("bundle", "exec", "rails", "solid_queue:start"))
          .to eq(["exec rails solid_queue:start"])
      end
    end
  end

  describe "#create_deployment_templates idempotence" do
    it "skips files the host already has (Rails 8 ships its own)" do
      FileUtils.mkdir_p(File.join(destination_root, "bin"))
      File.write(File.join(destination_root, "Dockerfile"), "# my Dockerfile\n")
      File.write(File.join(destination_root, "bin/docker-entrypoint"), "# my entrypoint\n")

      run_generator

      expect(File.read(File.join(destination_root, "Dockerfile"))).to eq("# my Dockerfile\n")
      expect(File.read(File.join(destination_root, "bin/docker-entrypoint"))).to eq("# my entrypoint\n")
    end
  end

  describe "Phase 1.5 — helper scripts + architecture doc" do
    before { run_generator }

    it "ships script/collate_coverage.rb" do
      assert_file "script/collate_coverage.rb" do |content|
        [
          "SimpleCov.collate",
          "engines/*/coverage/.resultset.json",
          "SimpleCov::Formatter::HTMLFormatter"
        ].each { |needle| expect(content).to include(needle) }
      end
    end

    it "ships executable script/run_affected_tests.sh" do
      assert_file "script/run_affected_tests.sh" do |content|
        [
          "#!/usr/bin/env bash",
          "set -euo pipefail",
          'BASE_BRANCH="${BASE_BRANCH:-main}"',
          "git merge-base",
          'bundle exec rspec "engines/$engine/spec"'
        ].each { |needle| expect(content).to include(needle) }
      end

      runner = File.join(destination_root, "script/run_affected_tests.sh")
      expect(File.executable?(runner)).to be(true)
    end

    it "ships doc/ARCHITECTURE.md adapted for the host" do
      assert_file "doc/ARCHITECTURE.md" do |content|
        [
          "Architecture (host)",
          "isolate_namespace",
          "Cross-engine rules",
          "script/run_affected_tests.sh"
        ].each { |needle| expect(content).to include(needle) }
      end
    end
  end

  describe "Phase 1.5 — auto-add gem 'seams' to Gemfile" do
    it "injects gem 'seams' pinned to the current version when Gemfile is present" do
      File.write(File.join(destination_root, "Gemfile"), "source \"https://rubygems.org\"\n")

      run_generator

      gemfile = File.read(File.join(destination_root, "Gemfile"))
      expect(gemfile).to match(/gem ["']seams["'],\s*["']~> 0\.\d+/)
    end

    it "is idempotent when seams is already in the Gemfile" do
      File.write(File.join(destination_root, "Gemfile"),
                 "source \"https://rubygems.org\"\ngem \"seams\", path: \"../seams\"\n")

      run_generator

      gemfile = File.read(File.join(destination_root, "Gemfile"))
      expect(gemfile.scan(/gem ["']seams["']/).size).to eq(1)
    end

    it "injects rspec-rails with a range that allows 8.x on Rails 7.2+ and 7.1.x on Rails 7.1" do
      File.write(File.join(destination_root, "Gemfile"), "source \"https://rubygems.org\"\n")

      run_generator

      gemfile = File.read(File.join(destination_root, "Gemfile"))
      expect(gemfile).to include(%(group :test do\n  gem "rspec-rails", ">= 7.1", "< 9"\nend))
    end
  end

  describe "Phase 1.8 — CLI rake tasks (test:changed + quality:all)" do
    before { run_generator }

    it "ships a seams:test:changed rake task that delegates to Seams::CLI.test_changed" do
      assert_file "lib/tasks/seams.rake" do |content|
        [
          "namespace :test do",
          "task changed:",
          "Seams::CLI.test_changed",
          'ENV.fetch("BASE", "main")'
        ].each { |needle| expect(content).to include(needle) }
      end
    end

    it "ships a seams:quality:all rake task that delegates to Seams::CLI.quality" do
      assert_file "lib/tasks/seams.rake" do |content|
        [
          "namespace :quality do",
          "task all:",
          "Seams::CLI.quality"
        ].each { |needle| expect(content).to include(needle) }
      end
    end

    # #182: without --default-path, `require "rails_helper"` in an engine
    # spec resolves to the host's spec/rails_helper.rb and the dummy app
    # raises "Application has been already initialized".
    it "runs seams:test[engine] with the engine's spec dir as --default-path" do
      assert_file "lib/tasks/seams.rake" do |content|
        task = content[/task :test, \[:engine\].*?^  end/m]
        expect(task).to include("\"--default-path\", \"engines/\#{name}/spec\"")
      end
    end

    it "keeps the existing per-engine seams:test[engine] + seams:quality[engine] tasks" do
      assert_file "lib/tasks/seams.rake" do |content|
        expect(content).to include("task :test, [:engine]")
        expect(content).to include("task :quality, [:engine]")
      end
    end
  end

  describe "Phase 5A — generated CI YAML is structurally valid" do
    before { run_generator }

    let(:ci_yaml) do
      require "yaml"
      YAML.safe_load_file(File.join(destination_root, ".github/workflows/ci.yml"), aliases: true,
                                                                                   permitted_classes: [Symbol])
    end

    it "parses as YAML without raising" do
      expect { ci_yaml }.not_to raise_error
    end

    it "sets the workflow name" do
      expect(ci_yaml["name"]).to eq("CI")
    end

    it "wires push + pull_request triggers" do
      raw = File.read(File.join(destination_root, ".github/workflows/ci.yml"))
      expect(raw).to match(/^on:\s*$/)
      expect(raw).to include("push:")
      expect(raw).to include("pull_request:")
    end

    it "ships the four required jobs (lint, security, discover, test_engine)" do
      jobs = ci_yaml.fetch("jobs")
      %w[lint security discover test_engine].each do |job|
        expect(jobs).to have_key(job), "expected job #{job.inspect} in CI YAML"
      end
    end

    it "every job that has steps declares runs-on Ubuntu" do
      ci_yaml.fetch("jobs").each_value do |job|
        next unless job.is_a?(Hash) && job.key?("steps")

        expect(job["runs-on"]).to be_a(String).and(satisfy { |runner| runner.start_with?("ubuntu") })
      end
    end

    it "uses pinned major versions for the GitHub Actions it depends on" do
      raw = File.read(File.join(destination_root, ".github/workflows/ci.yml"))
      expect(raw).to include("actions/checkout@v")
      expect(raw).to include("ruby/setup-ruby@v")
      expect(raw).not_to include("@latest")
      expect(raw).not_to include("@main")
    end

    it "uses current majors of checkout and the Postgres service image" do
      raw = File.read(File.join(destination_root, ".github/workflows/ci.yml"))
      expect(raw).to include("actions/checkout@v7")
      expect(raw).not_to match(%r{actions/checkout@v[1-6]\b})
      expect(raw).to include("image: postgres:18")
    end
  end

  describe "Phase 5B — generated Dockerfile is structurally valid" do
    before { run_generator }

    let(:dockerfile) { File.read(File.join(destination_root, "Dockerfile")) }

    it "ships a Dockerfile" do
      expect(File.exist?(File.join(destination_root, "Dockerfile"))).to be(true)
    end

    it "starts with at least one FROM line" do
      expect(dockerfile).to match(/^FROM \S+/)
    end

    it "declares a WORKDIR" do
      expect(dockerfile).to match(%r{^WORKDIR /\S+})
    end

    it "every multi-stage `COPY --from=` reference is a defined stage or a registry image" do
      defined_stages = dockerfile.scan(/^FROM\s+\S+\s+AS\s+(\S+)/i).flatten
      copy_targets   = dockerfile.scan(/^COPY\s+--from=(\S+)/i).flatten

      registry_image_pattern = %r{\A[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*:[A-Za-z0-9_.-]+\z}
      missing = copy_targets.reject do |target|
        defined_stages.include?(target) || target.match?(registry_image_pattern)
      end
      expect(missing).to be_empty, "Dockerfile COPY --from references unresolved stages: #{missing.inspect}"
    end

    it "exposes a port that the entrypoint listens on" do
      expect(dockerfile).to match(/^EXPOSE \d+/)
    end
  end

  describe "quality toolchain — installed by default" do
    before do
      File.write(File.join(destination_root, "Gemfile"), "source \"https://rubygems.org\"\n")
      run_generator
    end

    it "creates the config files", :aggregate_failures do
      assert_file "config/initializers/strong_migrations.rb" do |content|
        expect(content).to include("StrongMigrations.start_after = 0")
        # Guarded so a production boot (gem not loaded) is unaffected.
        expect(content).to include("return unless defined?(StrongMigrations)")
      end
      assert_file "lefthook.yml" do |content|
        expect(content).to include("pre-commit")
        expect(content).to include("rspec")
        # herb is opt-in (arm64-darwin-only), so its hook step is absent by default.
        expect(content).not_to include("herb lint")
      end
      # herb is opt-in, so no .herb.yml is written by default.
      expect(File.exist?(File.join(destination_root, ".herb.yml"))).to be(false)
    end

    it "injects the gems the CI workflow and hooks shell out to" do
      gemfile = File.read(File.join(destination_root, "Gemfile"))
      %w[rubocop brakeman bundler-audit lefthook strong_migrations].each do |g|
        expect(gemfile).to match(/gem ["']#{g}["']/), "expected gem #{g} in Gemfile"
      end
      # herb is opt-in — not injected unless --herb is passed.
      expect(gemfile).not_to match(/gem ["']herb["']/)
    end

    it "keeps strong_migrations out of the production path (dev/test group)" do
      gemfile = File.read(File.join(destination_root, "Gemfile"))
      expect(gemfile).to match(/group :development, :test do\n\s*gem ["']strong_migrations["']/)
    end

    it "wires strong_migrations into the generated CI, but not herb by default" do
      assert_file ".github/workflows/ci.yml" do |content|
        expect(content).to include("db:create db:migrate")
        # herb is opt-in, so its CI lint step is absent by default.
        expect(content).not_to include("herb lint")
      end
    end
  end

  describe "herb — opt-in with --herb" do
    before do
      File.write(File.join(destination_root, "Gemfile"), "source \"https://rubygems.org\"\n")
      run_generator(["--herb"])
    end

    it "installs the config, gem, CI step, and lefthook step", :aggregate_failures do
      assert_file ".herb.yml"
      expect(File.read(File.join(destination_root, "Gemfile"))).to match(/gem ["']herb["']/)
      assert_file ".github/workflows/ci.yml" do |content|
        expect(content).to include("herb lint")
      end
      assert_file "lefthook.yml" do |content|
        expect(content).to include("herb lint")
      end
    end
  end

  describe "quality toolchain — opt out" do
    before { File.write(File.join(destination_root, "Gemfile"), "source \"https://rubygems.org\"\n") }

    it "--no-herb skips the config, gem, and CI step" do
      run_generator(["--no-herb"])
      expect(File.exist?(File.join(destination_root, ".herb.yml"))).to be(false)
      gemfile = File.read(File.join(destination_root, "Gemfile"))
      expect(gemfile).not_to match(/gem ["']herb["']/)
      ci = File.read(File.join(destination_root, ".github/workflows/ci.yml"))
      expect(ci).not_to include("herb lint")
    end

    it "--no-strong-migrations skips the initializer, gem, and CI step" do
      run_generator(["--no-strong-migrations"])
      expect(File.exist?(File.join(destination_root, "config/initializers/strong_migrations.rb"))).to be(false)
      gemfile = File.read(File.join(destination_root, "Gemfile"))
      expect(gemfile).not_to match(/gem ["']strong_migrations["']/)
      ci = File.read(File.join(destination_root, ".github/workflows/ci.yml"))
      expect(ci).not_to include("db:create db:migrate")
    end

    it "--no-lefthook skips the config and gem" do
      run_generator(["--no-lefthook"])
      expect(File.exist?(File.join(destination_root, "lefthook.yml"))).to be(false)
      gemfile = File.read(File.join(destination_root, "Gemfile"))
      expect(gemfile).not_to match(/gem ["']lefthook["']/)
    end

    it "still generates valid CI YAML with all quality tools opted out" do
      run_generator(["--no-herb", "--no-strong-migrations", "--no-lefthook"])
      expect do
        YAML.safe_load_file(File.join(destination_root, ".github/workflows/ci.yml"), aliases: true)
      end.not_to raise_error
    end
  end
end
