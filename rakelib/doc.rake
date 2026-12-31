# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/info'
require_relative '../build/lib/build_tools'
require_relative '../build/lib/doc_helper'
require_relative '../build/lib/doc_command_checker'
require_relative '../build/lib/test_env'
require_relative '../build/lib/asperaconf'
require 'digest'
include BuildTools

PATH_TMP_DOT = Paths::TMP / 'uml.dot'

# Header of the agent skill: `description` tells an AI client when to load the skill
SKILL_HEADER = {
  'name'        => Aspera::Cli::Info::CMD_NAME,
  'description' => 'Operate IBM Aspera products with the ascli command line: Aspera on Cloud, Faspex 5, High-Speed Transfer Server, Node API, Shares, ' \
    'Console, Orchestrator, Cloud Object Storage. Use when the user wants to transfer files with FASP (ascp), send or receive packages, ' \
    'browse or manage remote files, administer users, workspaces, nodes or access keys, analyze ascp logs, or develop Orchestrator or Aspera on Cloud Automation workflows.',
  'license'       => 'Apache-2.0',
  'compatibility' => 'Requires the ascli command (Ruby gem aspera-cli) in the shell, or the ascli MCP server.'
}.freeze

# gfm2pdf-toolchain: PDF manual, check of internal links, export of draw.io diagrams, see CONTRIBUTING.md
# Folder in env var GFM2PDF_HOME: required by the doc tasks that use it, not by the other tasks (tests, packages)
GFM2PDF_HOME = ENV.fetch('GFM2PDF_HOME', nil)
# Toolchain with themes and options of documents in a comment `<!-- gfm2pdf`
# 1.1: `lib/gfm2pdf` (`lib/pandoc` and `lib/drawio` of 1.0 deprecated), a theme is a folder (released: the pre-release 1.1.0.pre is refused)
GFM2PDF_VERSION_REQUIRED = '~> 1.1'
# Also loads Gfm2Pdf::Drawio
require File.join(GFM2PDF_HOME, 'lib', 'gfm2pdf') if GFM2PDF_HOME

# @return [Module] Gfm2Pdf, once checked: env var GFM2PDF_HOME set, version of the toolchain
def gfm2pdf
  raise 'The environment variable GFM2PDF_HOME is not set: folder of gfm2pdf-toolchain, see CONTRIBUTING.md' if GFM2PDF_HOME.nil?
  Gfm2Pdf.check_version(GFM2PDF_VERSION_REQUIRED)
  Gfm2Pdf
end

# Images of the tabs of the draw.io diagrams of the manual: SVG for the online manual, PDF for the PDF manual
# (draw.io SVG has HTML labels, dropped by Inkscape). They are committed: building the manual does not need draw.io.
DIAGRAM_IMAGES = (GFM2PDF_HOME ? Paths::DOC.glob('*.drawio') : []).to_h do |drawio|
  [drawio, Gfm2Pdf::Drawio.images(drawio, %w[svg pdf])]
end.freeze

# Update signature file if configuration has changed
if Paths::CONF_SIGNATURE.exist? && TestEnv.configuration.any?
  stored = Paths::CONF_SIGNATURE.read
  current = Digest::SHA1.hexdigest(JSON.generate(TestEnv.configuration))
  if current != stored
    puts current
    puts stored
    Aspera::Log.log.warn("Test configuration has changed, updating signature file: #{Paths::CONF_SIGNATURE}")
    Paths::CONF_SIGNATURE.write(current)
  end
end

def capture_stdout_to_file(pathname)
  raise 'Missing block' unless block_given?
  real_stdout = $stdout
  $stdout = StringIO.new
  yield
  pathname.write($stdout.string)
ensure
  $stdout = real_stdout
end

# Declare a PDF build rule, with the theme of aspera-cli
# Also depends on the files of the toolchain and of the theme, and on the options file of the Markdown file:
# `<md name>.gfm2pdf.yaml`, if any
# @param extra [Array] Additional dependencies, e.g. images
def pdf_rule(pdf, md = nil, extra: [])
  md = Pathname(md || pdf.sub(/\.pdf$/, '.md'))
  toolchain = GFM2PDF_HOME ? Gfm2Pdf.dependencies(Paths::PDF_THEME) + [Gfm2Pdf.options_file(md)].select(&:exist?) : []
  file(pdf => [md] + toolchain + extra) do
    gfm2pdf.markdown_to_pdf(md: md, pdf: pdf, theme: Paths::PDF_THEME)
  end
end

# Generated Paths::MD_MANUAL uses these files
# The first ones are also the arguments of `DocHelper.new`, in its order: the test definitions of the bundles (a list that grows) come last
DOC_FILES = [
  Paths::MD_ERB,
  Paths::COMMAND,
  Paths::ASESSION,
  Paths::TEST_DEFS,
  Paths::GEMSPEC,
  Paths::GEMFILE,
  *Paths::TOP.glob(Paths::BUNDLE_TEST_DEFS_GLOB)
].freeze

# Source file that contain constants used to generate doc (version, urls)
CONST_SOURCES = %w[info version].map { |i| Paths::LIB / "aspera/cli/#{i}.rb" }

# Schemas of options, transfer spec... of the gem and of the bundles: their tables are in the manual
SCHEMA_SOURCES = %w[aspera/**/*.schema.yaml aspera/plugins/*/schemas/*.yaml].flat_map { |glob| Paths::LIB.glob(glob) }.freeze

namespace :doc do
  rule '.pdf' => '.md' do |t|
    pdf_rule(t.name, t.source)
  end

  # Images of the diagrams: exported by task `diagrams`, not built from a Markdown file by the rule above
  # (`docs/architecture.pdf` would be built from `docs/ARCHITECTURE.md` on a file system that ignores case)
  DIAGRAM_IMAGES.values.flatten.each { |image| file(image) }

  pdf_rule(Paths::PDF_MANUAL, Paths::MD_MANUAL, extra: [Paths::PDF_PREFACE, Paths::MASCOT_PDF] + DIAGRAM_IMAGES.values.flatten.select { |i| i.extname.eql?('.pdf') })

  file Paths::TMPL_CONF_FILE => [Paths::BUILD_TOOLS, Paths::DOC_HELPER, Paths::DOC_MARKUP, Paths::CONF_SIGNATURE] do
    config = TestEnv.configuration
    Aspera.assert(!config.empty?) { 'Need configuration to generate template' }
    DocHelper.config_to_template(config, Paths::TMPL_CONF_FILE)
  end

  file Paths::PLUGIN_API_MD => [Paths::PLUGIN_API_ERB, Paths::LIB / 'aspera/plugin_api.yaml', Paths::TOP / 'build/lib/plugin_api_doc.rb'] do
    require_relative '../build/lib/plugin_api_doc'
    Aspera::Log.log.info { "Generating: #{Paths::PLUGIN_API_MD}" }
    PluginApiDoc.generate(template: Paths::PLUGIN_API_ERB, api: Paths::LIB / 'aspera/plugin_api.yaml', output: Paths::PLUGIN_API_MD)
  end

  desc 'Generate the developer documentation of the plugin API (docs/PLUGIN_API.md)'
  task plugin_api: [Paths::PLUGIN_API_MD]

  file Paths::TSPEC_JSON_SCHEMA => [Paths::TSPEC_YAML_SCHEMA] do
    Aspera::Log.log.info { "Generating: #{Paths::TSPEC_JSON_SCHEMA}" }
    run(Paths::BIN / Aspera::Cli::Info::CMD_NAME, 'config', 'ascp', 'schema', '--format=jsonpp', "--out.file=#{Paths::TSPEC_JSON_SCHEMA}")
  end

  desc 'Generate XSD for aspera.conf'
  task :aspera_conf_xsd do
    ASPERA_CONF_XSD.write(Aspera::Conf::Generator.new(%x{asuserdata -+}).generate)
  end

  file Paths::MD_MANUAL => DOC_FILES + Paths::TOP.glob(Paths::BUNDLE_MANUAL_GLOB) + [Paths::BUILD_TOOLS, Paths::DOC_HELPER, Paths::DOC_MARKUP, Paths::MARKDOWN_FORMATTER, Paths::ASYNC_TABLES_YAML_SCHEMA, Paths::GEMSPEC] + SCHEMA_SOURCES + CONST_SOURCES do
    Aspera::Environment.force_terminal_c
    DocHelper.new([Paths::MD_MANUAL] + DOC_FILES).generate
  end

  # Agent skill: same content as `llms.txt`, with the header that tells an AI client when to load it
  file Paths::SKILL_MD => [Paths::LLMS_TXT] do
    Aspera::Log.log.info { "Generating: #{Paths::SKILL_MD}" }
    Paths::SKILL_MD.dirname.mkpath
    Paths::SKILL_MD.write("#{SKILL_HEADER.to_yaml(line_width: -1)}---\n\n#{Paths::LLMS_TXT.read}")
  end

  desc 'Generate the agent skill (skills/ascli/SKILL.md) from llms.txt'
  task skill: [Paths::SKILL_MD]

  desc 'Check links in manual'
  task :check_links do
    Aspera::Log.log.info { 'Checking links in manual' }
    DocHelper.new([Paths::MD_MANUAL] + DOC_FILES).check_links_manual
  end

  desc 'Check commands and options of examples in manual and README'
  task :check_commands do
    DocCommandChecker.new(files: [Paths::MD_ERB, *Paths::TOP.glob(Paths::BUNDLE_MANUAL_GLOB), Paths::TOP / 'README.md'], ascli: Paths::COMMAND).check
  end

  desc 'Check internal links (#anchor) in manual, for GitHub and PDF (requires gfm2pdf-toolchain)'
  task check_anchors: Paths::MD_MANUAL do
    gfm2pdf.check_markdown_anchors(Paths::MD_MANUAL)
  end

  desc 'Generate PDF Manual'
  task pdf: [:check_anchors, Paths::PDF_MANUAL]

  desc 'Generate Markdown Manual'
  task md: [:check_commands, Paths::MD_MANUAL]

  desc 'Generate docs except PDF'
  task prep: [Paths::TMPL_CONF_FILE, Paths::TSPEC_JSON_SCHEMA, Paths::MD_MANUAL, Paths::SKILL_MD, Paths::PLUGIN_API_MD]

  desc 'Generate All Docs'
  task build: [:prep, :check_anchors, Paths::PDF_MANUAL]

  # UML Diagram : requires tools: graphviz and gem xumlidot
  # on mac: `gem install xumlidot pry` and `brew install graphviz`
  file Paths::UML_PNG => PATH_TMP_DOT do
    Aspera::Log.log.info { "Generating: #{Paths::UML_PNG}" }
    run('dot', '-Tpng', PATH_TMP_DOT, out: Paths::UML_PNG.to_s)
  end

  file PATH_TMP_DOT => [] do
    Aspera::Log.log.info { "Generating: #{PATH_TMP_DOT}" }
    require 'xumlidot'
    capture_stdout_to_file(PATH_TMP_DOT) do
      Xumlidot::Loader.new([Paths::LIB.to_s], Xumlidot::Options.parse(%w[--dot --no-composition --usage])).load
    end
  end

  # Committed, like the images of the diagrams, and not a dependency of the manual: only needed when the SVG changes
  desc 'Convert the mascot to PDF, for the PDF manual (requires rsvg-convert)'
  task :mascot do
    # Fixed creation date in the PDF: same file if the SVG did not change (with the same version of cairo)
    run('rsvg-convert', '--format=pdf', "--output=#{Paths::MASCOT_PDF}", Paths::MASCOT_SVG, env: {'SOURCE_DATE_EPOCH' => '0'})
    Aspera::Log.log.info { "Generated: #{Paths::MASCOT_PDF}" }
  end

  desc 'Generate uml'
  task uml: Paths::UML_PNG

  # Not a dependency of the manual, so that building it does not need draw.io desktop
  desc 'Export draw.io diagrams of the manual (requires gfm2pdf-toolchain and draw.io desktop)'
  task :diagrams do
    gfm2pdf
    DIAGRAM_IMAGES.each do |drawio, images|
      images.each do |image|
        # No option: same size as before (default of the toolchain: --scale 2); false if the image is newer than the diagram
        Aspera::Log.log.info { "Generated: #{image}" } if Gfm2Pdf::Drawio.export(drawio, image, [])
      end
    end
  end

  # Then `rake doc:diagrams` exports its images. A spec fails when the diagram does not match the manifests.
  desc 'Write the diagram of the dependencies between plugin bundles from their manifests (requires Graphviz dot)'
  task :plugin_dependencies do
    require_relative '../build/lib/plugin_dependencies'
    out_file = Paths::DOC / "#{PluginDependencies::TAB}.drawio"
    PluginDependencies.write((Paths::LIB / 'aspera' / 'plugins').to_s, out_file.to_s)
    Aspera::Log.log.info { "Generated: #{out_file}" }
  end
end
