# frozen_string_literal: true

require "rails/generators"
require "rails/generators/test_case"
require "generators/seams/design/design_generator"

RSpec.describe Seams::Generators::DesignGenerator do
  let(:destination_root) { File.expand_path("../../../tmp/design_generator", __dir__) }

  def prepare_destination
    FileUtils.rm_rf(destination_root)
    FileUtils.mkdir_p(File.join(destination_root, "engines"))
    seed_host_files
  end

  # Seed the host files the generator's wire_into_host edits, so the
  # idempotent injections have something to write into. Mirrors a freshly
  # `rails new`d host.
  def seed_host_files
    write_host "Gemfile", host_gemfile
    write_host "config/application.rb", host_application_rb
    write_host "config/routes.rb", host_routes_rb
    write_host "app/views/layouts/application.html.erb", host_layout
  end

  def host_gemfile
    <<~RUBY
      # frozen_string_literal: true
      source "https://rubygems.org"
      gem "rails"
    RUBY
  end

  def host_application_rb
    <<~RUBY
      # frozen_string_literal: true
      require_relative "boot"
      require "rails/all"

      module Dummy
        class Application < Rails::Application
          config.load_defaults 8.0
        end
      end
    RUBY
  end

  def host_routes_rb
    <<~RUBY
      # frozen_string_literal: true
      Rails.application.routes.draw do
      end
    RUBY
  end

  def host_layout
    <<~ERB
      <!DOCTYPE html>
      <html>
        <head><title>Dummy</title></head>
        <body>
          <%= yield %>
        </body>
      </html>
    ERB
  end

  def write_host(relative, contents)
    full = File.join(destination_root, relative)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, contents)
  end

  def run_generator
    described_class.start([], destination_root: destination_root)
  end

  def assert_file(path)
    full = File.join(destination_root, path)
    expect(File.exist?(full)).to be(true), "expected #{path} to be created"
    yield(File.read(full)) if block_given?
  end

  def host(relative)
    File.read(File.join(destination_root, relative))
  end

  before do
    prepare_destination
    run_generator
  end

  describe "next-steps summary" do
    it "marks the Tailwind build as required and names the error you get without it" do
      text = described_class.new([], {}, destination_root: destination_root).send(:report_summary_text)
      expect(text).to include("bin/rails tailwindcss:build   (required)")
      expect(text).to include("The asset 'tailwind.css' was")
    end
  end

  describe "engine entry point" do
    it "places the engine under the bare Design namespace, NON-isolated" do
      assert_file "engines/design/lib/design/engine.rb" do |content|
        expect(content).to include("module Design")
        expect(content).to include("class Engine < ::Rails::Engine")
        # The whole point (D4): no isolate_namespace.
        expect(content).not_to include("isolate_namespace")
      end
    end

    it "wires the helper into ActionController::Base via to_prepare" do
      assert_file "engines/design/lib/design/engine.rb" do |content|
        expect(content).to include("config.to_prepare")
        expect(content).to include("Design.reset_component_names!")
        expect(content).to include("Design::UiHelper.define_component_helpers!")
        expect(content).to include("ActionController::Base.helper(Design::UiHelper)")
      end
    end

    it "requires version + components + engine from lib/design.rb" do
      assert_file "engines/design/lib/design.rb" do |content|
        expect(content).to include("module Design")
        expect(content).to include('require "design/version"')
        expect(content).to include('require "design/components"')
        expect(content).to include('require "design/engine"')
      end
    end
  end

  describe "auto-wire registry" do
    it "derives component_names from the ui/previews partials" do
      assert_file "engines/design/lib/design/components.rb" do |content|
        expect(content).to include("def component_names")
        expect(content).to include("def reset_component_names!")
        expect(content).to include("def previews_root")
        expect(content).to include('"ui", "previews"')
      end
    end
  end

  describe "ui helper" do
    it "ships UiHelper with ui_icon + the ui_<name> auto-wire", :aggregate_failures do
      assert_file "engines/design/app/helpers/design/ui_helper.rb" do |content|
        expect(content).to include("module Design")
        expect(content).to include("module UiHelper")
        expect(content).to include("def ui_icon")
        expect(content).to include("def self.define_component_helpers!")
        expect(content).to include("method_name = \"ui_\#{name}\"")
        expect(content).to include("render \"ui/\#{name}\"")
      end
    end
  end

  describe "form builder" do
    it "ships Design::FormBuilder adding ui_* field methods only", :aggregate_failures do
      assert_file "engines/design/app/form_builders/design/form_builder.rb" do |content|
        expect(content).to include("module Design")
        expect(content).to include("class FormBuilder < ActionView::Helpers::FormBuilder")
        expect(content).to include("define_method(:\"ui_\#{kind}_field\")")
        expect(content).to include('@template.render("ui/field"')
        expect(content).to include("def ui_text_area")
        expect(content).to include("def ui_select")
        expect(content).to include("def ui_submit")
      end
    end
  end

  describe "icon partials" do
    it "ships the icon partial referencing the ui-icon-<name> sprite fragment" do
      assert_file "engines/design/app/views/ui/_icon.html.erb" do |content|
        expect(content).to include("#ui-icon-")
      end
    end

    it "ships the icon sprite with ui-icon-* symbols" do
      assert_file "engines/design/app/views/ui/_icon_sprite.html.erb" do |content|
        expect(content).to include('id="ui-icon-close"')
        expect(content).to include('id="ui-icon-check"')
      end
    end
  end

  describe "seed components" do
    it "ships the button partial + preview (content block + variant/size)", :aggregate_failures do
      assert_file "engines/design/app/views/ui/_button.html.erb" do |content|
        expect(content).to include("locals:")
        expect(content).to include("variant: :default")
        expect(content).to include("content: nil")
        expect(content).to include("tag.button")
        # neutral default — no quire copy bled through
        expect(content).not_to include("EPUB")
        expect(content).not_to include("compositor")
      end
      assert_file "engines/design/app/views/ui/previews/_button.html.erb" do |content|
        expect(content).to include("ui_button")
        expect(content).not_to include("compositor_button")
      end
    end

    it "ships the tag partial + preview with a REQUIRED label: local", :aggregate_failures do
      assert_file "engines/design/app/views/ui/_tag.html.erb" do |content|
        # label: is a required strict local — the contract test depends on it.
        expect(content).to include("label:")
        expect(content).to include("status: :neutral")
        expect(content).to include("tag.span")
      end
      assert_file "engines/design/app/views/ui/previews/_tag.html.erb" do |content|
        expect(content).to include("ui_tag")
        expect(content).to include("label:")
      end
    end
  end

  describe "form components" do
    it "ships the field partial with the aria-invalid / aria-describedby wiring", :aggregate_failures do
      assert_file "engines/design/app/views/ui/_field.html.erb" do |content|
        expect(content).to include("locals:")
        # required strict locals
        expect(content).to include("label:")
        expect(content).to include("name:")
        # the accessibility wiring is baked into the markup, not the builder
        expect(content).to include("aria-invalid")
        expect(content).to include("aria-describedby")
        expect(content).to include("field-error")
        # neutral default — no quire copy bled through
        expect(content).not_to include("compositor")
      end
      assert_file "engines/design/app/views/ui/previews/_field.html.erb" do |content|
        expect(content).to include("ui_field")
        expect(content).not_to include("compositor_field")
        # the preview drives both the value path and the error path
        expect(content).to include("error:")
      end
    end

    it "ships checkbox / radio / switch / input_group partials + previews", :aggregate_failures do
      %w[checkbox radio switch input_group].each do |name|
        assert_file "engines/design/app/views/ui/_#{name}.html.erb" do |content|
          expect(content).to include("locals:")
          expect(content).not_to include("compositor")
        end
        assert_file "engines/design/app/views/ui/previews/_#{name}.html.erb" do |content|
          expect(content).to include("ui_#{name}")
          expect(content).not_to include("compositor_#{name}")
        end
      end
    end

    it "makes the form components public — they appear in the auto-wire previews", :aggregate_failures do
      # The auto-wire derives the public component list from the preview names,
      # so a preview is what makes ui_<name> exist + list in the gallery.
      %w[field checkbox radio switch input_group].each do |name|
        full = File.join(destination_root, "engines/design/app/views/ui/previews/_#{name}.html.erb")
        expect(File.exist?(full)).to be(true), "expected ui/previews/_#{name} so #{name} is public"
      end
    end

    it "switch declares role=switch for assistive tech" do
      assert_file "engines/design/app/views/ui/_switch.html.erb" do |content|
        expect(content).to include('role: "switch"')
      end
    end
  end

  describe "form builder spec" do
    # #182: the error message renders HTML-escaped (can&#39;t be blank).
    it "compares the error message in its escaped form" do
      assert_file "engines/design/spec/runtime/form_builder_spec.rb" do |content|
        expect(content).to include("ERB::Util.html_escape(model.errors[:title].first)")
      end
    end

    it "ships the runtime FormBuilder spec covering the default builder + error aria", :aggregate_failures do
      assert_file "engines/design/spec/runtime/form_builder_spec.rb" do |content|
        expect(content).to include("Design::FormBuilder")
        expect(content).to include("ui_text_field")
        expect(content).to include("the error state")
        expect(content).to include('aria-invalid="true"')
        expect(content).to include("aria-describedby")
      end
    end
  end

  describe "living gallery (guide)" do
    it "ships the dev/test-only guide controller (404 in production)", :aggregate_failures do
      assert_file "engines/design/app/controllers/design/guide_controller.rb" do |content|
        expect(content).to include("module Design")
        expect(content).to include("class GuideController < ActionController::Base")
        expect(content).to include("Design.component_names")
        expect(content).to include("Rails.env.local?")
        expect(content).to include("head :not_found")
      end
    end

    it "ships the guide layout + index view rendering each preview", :aggregate_failures do
      assert_file "engines/design/app/views/layouts/design/guide.html.erb" do |content|
        expect(content).to include('render "ui/icon_sprite"')
        # Regression (#41): must link the compiled "tailwind" build, not just
        # the empty "application" manifest, or the guide renders unstyled.
        expect(content).to include('stylesheet_link_tag "tailwind"')
      end
      assert_file "engines/design/app/views/design/guide/index.html.erb" do |content|
        expect(content).to include("@components")
        # The index renders each component from its own preview partial.
        expect(content).to include('render "ui/previews/')
      end
    end

    # #182: the guide request spec runs inside the engine's dummy app, which
    # has no host routes. The dummy must draw the same route the host does.
    it "draws the guide route into the engine's dummy app", :aggregate_failures do
      assert_file "engines/design/spec/dummy/config/routes.rb" do |content|
        expect(content).to include('mount Design::Engine, at: "/design"')
        expect(content).to include('get "design/guide" => "design/guide#index"')
      end
    end

    # #182: the guide layout links the "tailwind" and "application" builds.
    # The dummy can't see the host's compiled CSS, so Propshaft raised
    # MissingAssetError. The dummy ships empty stand-ins for both.
    it "gives the dummy app the stylesheets the guide layout links", :aggregate_failures do
      assert_file "engines/design/spec/dummy/app/assets/builds/tailwind.css"
      assert_file "engines/design/spec/dummy/app/assets/stylesheets/application.css"
    end

    it "draws the dev/test-only guide route into the HOST routes", :aggregate_failures do
      expect(host("config/routes.rb")).to include("Rails.env.local?")
      expect(host("config/routes.rb")).to include('get "design/guide" => "design/guide#index"')
      expect(host("config/routes.rb")).to include("as: :design_guide")
    end
  end

  describe "app shell (--shell)" do
    before do
      prepare_destination
      described_class.start(["--shell"], destination_root: destination_root)
    end

    # Regression (#41): the shell layout must link the compiled "tailwind"
    # entrypoint (which carries the @theme tokens + ui_* component layer),
    # not only the empty "application" manifest, or the host boots unstyled.
    it "links the compiled tailwind build in the generated app layout" do
      expect(host("app/views/layouts/application.html.erb"))
        .to include('stylesheet_link_tag "tailwind"')
    end
  end

  describe "runtime specs (gallery + contract)" do
    it "ships the strict-locals contract + render smoke spec", :aggregate_failures do
      assert_file "engines/design/spec/runtime/ui_components_spec.rb" do |content|
        expect(content).to include("the strict-locals contract")
        # #182: Rails 8.1 wraps the strict-locals ArgumentError in an
        # ActionView::Template::Error, so the spec checks the cause.
        expect(content).not_to include("raise_error(ArgumentError)")
        expect(content).to include("error.cause")
        expect(content).to include("be_a(ArgumentError)")
        expect(content).to include("Design.component_names")
      end
    end

    it "ships the living-gallery request spec", :aggregate_failures do
      assert_file "engines/design/spec/runtime/guide_spec.rb" do |content|
        expect(content).to include('get "/design/guide"')
        expect(content).to include("type: :request")
        expect(content).to include("have_http_status(:ok)")
      end
    end
  end

  # #20 — the design:component generator ships INSIDE the generated engine at
  # engines/design/lib/generators/design/component/, so a host can run
  # `rails g design:component <name>` to add a strict-locals partial + its
  # preview, and the gallery picks it up automatically (the preview is what makes
  # ui_<name> public). The generator's own .tt templates are double-edged: the
  # engine ships them verbatim (NOT processed by the meta-generator's ERB), then
  # `rails g design:component` runs ERB over them. These specs cover both the
  # shipped files and an end-to-end run of the component generator.
  describe "design:component generator" do
    it "ships the generator class under Design::Generators, writing into ui/", :aggregate_failures do
      assert_file "engines/design/lib/generators/design/component/component_generator.rb" do |content|
        expect(content).to include("module Design")
        expect(content).to include("module Generators")
        expect(content).to include("class ComponentGenerator < Rails::Generators::NamedBase")
        # writes the partial + the preview into the engine's ui/ tree
        expect(content).to include("view_path(\"ui/_\#{file_name}.html.erb\")")
        expect(content).to include("view_path(\"ui/previews/_\#{file_name}.html.erb\")")
        # resolves the engine root at host runtime (non-isolated engine)
        expect(content).to include("Design::Engine.root")
        # the verb the host types + the helper the host gets (literal text in
        # the generator's say output — Ruby interpolation at run time)
        expect(content).to include("rails g design:component")
        expect(content).to include("ui_\#{file_name} is now callable")
      end
    end

    it "ships the partial + preview .tt templates VERBATIM (escapes intact)", :aggregate_failures do
      # The meta-generator copies these (copy_file, not template), so the `<%%`
      # escapes survive: `rails g design:component` un-escapes them to `<%`. If
      # the meta-generator had run ERB over them, the escapes would be gone and
      # the `<%= file_name %>` placeholders would nest inside a real tag.
      assert_file "engines/design/lib/generators/design/component/templates/component.html.erb.tt" do |content|
        expect(content).to include("<%%# locals:")
        expect(content).to include("<%= file_name %>")
        expect(content).to include("<%%= tag.div")
        expect(content).to include("class_names")
      end
      assert_file "engines/design/lib/generators/design/component/templates/preview.html.erb.tt" do |content|
        expect(content).to include("<%%= ui_<%= file_name %>")
        expect(content).to include("file_name.humanize")
      end
    end

    describe "running design:component end-to-end" do
      # Load the shipped generator from the generated engine, stub
      # Design::Engine.root so it writes into that engine, and run it. Proves the
      # double-templating contract holds: the produced partial is valid,
      # single-pass ERB and the preview registers the component for the auto-wire.
      let(:engine_root) { File.join(destination_root, "engines/design") }

      before do
        # The shipped generator resolves Design::Engine.root at host runtime;
        # stub it to the generated engine so it writes back into that tree.
        root = Pathname.new(engine_root)
        stub_const("Design::Engine", Module.new)
        Design::Engine.define_singleton_method(:root) { root }

        generator_file = File.join(engine_root,
                                   "lib/generators/design/component/component_generator.rb")
        load generator_file
        Design::Generators::ComponentGenerator.start(["badge"], destination_root: destination_root)
      end

      it "writes ui/_badge.html.erb as a single-pass strict-locals partial", :aggregate_failures do
        assert_file "engines/design/app/views/ui/_badge.html.erb" do |content|
          # the meta-generator's `<%%` escapes are now un-escaped to real ERB
          expect(content).to include("<%# locals: (variant: :default, content: nil, **attrs) -%>")
          # the name is interpolated into the class names
          expect(content).to include("class_names(\"badge\", \"badge-\#{variant}\"")
          # no leftover escape markers or un-interpolated placeholders
          expect(content).not_to include("<%%")
          expect(content).not_to include("<%= file_name %>")
        end
      end

      it "writes ui/previews/_badge.html.erb calling the ui_badge helper", :aggregate_failures do
        assert_file "engines/design/app/views/ui/previews/_badge.html.erb" do |content|
          expect(content).to include("<%# locals: () -%>")
          expect(content).to include('<%= ui_badge { "Badge" } %>')
          expect(content).not_to include("<%%")
          expect(content).not_to include("compositor_badge")
        end
      end

      it "makes the component public — its preview joins the auto-wire list" do
        # Design.component_names derives the public list from ui/previews/_*.erb,
        # so a freshly generated preview means ui_badge exists + lists in /design/guide.
        previews = Dir[File.join(engine_root, "app/views/ui/previews/_*.html.erb")]
                   .map { |p| File.basename(p).delete_prefix("_").delete_suffix(".html.erb") }
        expect(previews).to include("badge")
      end
    end
  end

  describe "isolated-engine leftovers removed" do
    it "removes the base Design::ApplicationController" do
      full = File.join(destination_root, "engines/design/app/controllers/design/application_controller.rb")
      expect(File.exist?(full)).to be(false)
    end

    it "removes the base Design::ApplicationRecord" do
      full = File.join(destination_root, "engines/design/app/models/design/application_record.rb")
      expect(File.exist?(full)).to be(false)
    end

    it "KEEPS an empty config/routes.rb so the engine stays mountable" do
      assert_file "engines/design/config/routes.rb" do |content|
        expect(content).to include("Design::Engine.routes.draw do")
      end
    end
  end

  describe "runtime spec" do
    it "ships a boot spec covering the non-isolated wiring + auto-wire + form builder" do
      assert_file "engines/design/spec/runtime/design_boot_spec.rb" do |content|
        [
          "Design engine boot",
          "Design::Engine",
          "isolated?",
          "Design.component_names",
          "Design::UiHelper",
          "ActionController::Base.helpers",
          "Design::FormBuilder"
        ].each { |needle| expect(content).to include(needle) }
      end
    end

    # #182: Engine.isolated? is nil, not false, on a non-isolated engine.
    it "accepts nil from isolated? on the non-isolated engine", :aggregate_failures do
      assert_file "engines/design/spec/runtime/design_boot_spec.rb" do |content|
        expect(content).to include("Design::Engine.isolated?).to be_falsey")
        expect(content).not_to include("isolated?).to be(false)")
      end
    end
  end

  describe "README" do
    it "documents the non-isolated wiring + Tailwind dependency + ui_* usage" do
      assert_file "engines/design/README.md" do |content|
        %w[ui_button Tailwind Non-isolated FormBuilder ui_text_field].each do |needle|
          expect(content).to include(needle)
        end
      end
    end
  end

  describe "host wiring — Gemfile" do
    it "injects tailwindcss-rails" do
      expect(host("Gemfile")).to include('gem "tailwindcss-rails", "~> 4.0"')
    end
  end

  describe "host wiring — Tailwind tokens" do
    it "writes the neutral @theme token block into the host application.css", :aggregate_failures do
      assert_file "app/assets/tailwind/application.css" do |content|
        expect(content).to include('@import "tailwindcss"')
        expect(content).to include("seams:design tokens")
        expect(content).to include("@theme")
        expect(content).to include("--color-paper")
        expect(content).to include("--color-accent")
        # NEUTRAL default — NOT quire's garnet/Spectral.
        expect(content).not_to include("garnet")
        expect(content).not_to include("Spectral")
      end
    end

    it "ships the single-source @theme palette + type tokens", :aggregate_failures do
      assert_file "app/assets/tailwind/application.css" do |content|
        %w[
          --color-ink --color-ink-2 --color-muted --color-faint
          --color-line --color-line-2 --color-accent-deep
          --color-ready --color-progress --color-alert
          --font-display --font-sans --font-mono
        ].each { |token| expect(content).to include(token) }
      end
    end

    it "ships the :root alias layer the components read", :aggregate_failures do
      assert_file "app/assets/tailwind/application.css" do |content|
        expect(content).to include(":root{")
        # alias indirection: short name -> @theme value
        expect(content).to include("--ink:var(--color-ink)")
        expect(content).to include("--accent:var(--color-accent)")
        expect(content).to include("--focus:var(--color-accent)")
        # scale tokens the layout/spacing/radius/shadow system depends on
        %w[--t-h1 --s-4 --r-lg --shadow --ease --measure --z-overlay --bp-md].each do |token|
          expect(content).to include(token)
        end
      end
    end

    it "ships the base focus / selection / skip-link rules" do
      assert_file "app/assets/tailwind/application.css" do |content|
        expect(content).to include("@layer base{")
        expect(content).to include("focus-visible")
        expect(content).to include(".skip")
      end
    end

    it "adds an @source line so Tailwind scans the engine's ui/ partials" do
      assert_file "app/assets/tailwind/application.css" do |content|
        expect(content).to include('@source "../../../engines/design/app/views"')
      end
    end
  end

  describe "host wiring — Tailwind tokens (host already has application.css)" do
    let(:existing_css) { File.join(destination_root, "app/assets/tailwind/application.css") }

    it "appends the @source + tokens without clobbering the host stylesheet", :aggregate_failures do
      write_host "app/assets/tailwind/application.css", %(@import "tailwindcss";\n\n.host-rule{}\n)
      run_generator

      content = File.read(existing_css)
      expect(content).to include(".host-rule{}")              # host's own CSS preserved
      expect(content).to include("seams:design tokens")       # tokens appended
      expect(content).to include('@source "../../../engines/design/app/views"')
      # idempotent: no duplicate @source / token block on the second run above
      expect(content.scan("seams:design tokens").size).to eq(1)
      expect(content.scan('@source "../../../engines/design/app/views"').size).to eq(1)
    end
  end

  # The neutral default theme's acceptance criterion (#17): every text token
  # must clear WCAG-AA on the surfaces it sits on. Parse the shipped token file
  # and compute contrast so a future palette edit that breaks AA fails CI.
  describe "WCAG-AA contrast of the default text tokens" do
    let(:tokens) do
      css = File.read(
        File.expand_path(
          "../../../lib/generators/seams/design/templates/app/assets/tailwind/_tokens.css",
          __dir__
        )
      )
      css.scan(/--(color-[\w-]+)\s*:\s*(#[0-9a-fA-F]{6})/).to_h
    end

    def linearize(channel)
      ratio = channel / 255.0
      ratio <= 0.03928 ? ratio / 12.92 : (((ratio + 0.055) / 1.055)**2.4)
    end

    def relative_luminance(hex)
      red, green, blue = hex.delete("#").scan(/../).map { |pair| linearize(pair.to_i(16)) }
      (0.2126 * red) + (0.7152 * green) + (0.0722 * blue)
    end

    def contrast(foreground, background)
      luminances = [relative_luminance(foreground), relative_luminance(background)]
      (luminances.max + 0.05) / (luminances.min + 0.05)
    end

    # Body-text tokens that carry essential copy must clear AA (4.5:1) on every
    # neutral surface. `faint` is decorative-only (IDs, separators, placeholder
    # hints), so it is held to AA-large (3:1) instead — see the token comments.
    surfaces = %w[color-paper color-paper-raised color-card]

    %w[color-ink color-ink-2 color-muted].each do |text_token|
      surfaces.each do |surface_token|
        it "#{text_token} on #{surface_token} clears AA (4.5:1)" do
          ratio = contrast(tokens.fetch(text_token), tokens.fetch(surface_token))
          expect(ratio).to be >= 4.5
        end
      end
    end

    surfaces.each do |surface_token|
      it "color-faint on #{surface_token} clears AA-large (3:1)" do
        ratio = contrast(tokens.fetch("color-faint"), tokens.fetch(surface_token))
        expect(ratio).to be >= 3.0
      end
    end

    # State foregrounds must clear AA on their own tinted backgrounds, and the
    # accent must read both as text on paper and as the label of an accent fill.
    {
      "color-ready" => "color-ready-bg",
      "color-progress" => "color-progress-bg",
      "color-alert" => "color-alert-bg"
    }.each do |fg, bg|
      it "#{fg} on #{bg} clears AA (4.5:1)" do
        expect(contrast(tokens.fetch(fg), tokens.fetch(bg))).to be >= 4.5
      end
    end

    it "color-accent clears AA on paper (4.5:1)" do
      expect(contrast(tokens.fetch("color-accent"), tokens.fetch("color-paper"))).to be >= 4.5
    end

    it "white reads on the accent fill (4.5:1)" do
      expect(contrast("#ffffff", tokens.fetch("color-accent"))).to be >= 4.5
    end

    it "paper reads on the ink primary fill (4.5:1)" do
      expect(contrast(tokens.fetch("color-paper"), tokens.fetch("color-ink"))).to be >= 4.5
    end
  end

  describe "host wiring — default form builder" do
    it "sets Design::FormBuilder as the host default form builder" do
      expect(host("config/application.rb"))
        .to include('config.action_view.default_form_builder = "Design::FormBuilder"')
    end
  end

  describe "host wiring — icon sprite in the layout" do
    it "renders the sprite near the top of <body>" do
      expect(host("app/views/layouts/application.html.erb"))
        .to include('<%= render "ui/icon_sprite" %>')
    end
  end

  describe "idempotency" do
    it "does not duplicate host injections on a second run" do
      run_generator # second invocation

      expect(host("Gemfile").scan('gem "tailwindcss-rails"').size).to eq(1)
      expect(host("app/assets/tailwind/application.css").scan("seams:design tokens").size).to eq(1)
      expect(host("config/application.rb").scan("default_form_builder").size).to eq(1)
      expect(host("app/views/layouts/application.html.erb").scan('render "ui/icon_sprite"').size).to eq(1)
      expect(host("config/routes.rb").scan('"design/guide#index"').size).to eq(1)
    end
  end

  describe "generator surface" do
    let(:gen_path) do
      File.expand_path("../../../lib/generators/seams/design/design_generator.rb", __dir__)
    end

    it "includes HostInjector + EjectAware" do
      content = File.read(gen_path)
      expect(content).to include("include Seams::Generators::HostInjector")
      expect(content).to include("include Seams::Generators::EjectAware")
    end

    it "injects tailwindcss-rails in wire_into_host" do
      content = File.read(gen_path)
      expect(content).to include('host_inject_gem("tailwindcss-rails", "~> 4.0")')
    end
  end
end
