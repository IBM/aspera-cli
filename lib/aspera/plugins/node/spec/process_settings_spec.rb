# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'rbconfig'

module Aspera
  module Plugins
    RSpec.describe('Node::Api process settings') do
      let(:lib) { File.expand_path('../../../..', __dir__) }

      # The `preview` command plugin loads `Node::Api` without the `node` command plugin: the settings are there too
      it 'are registered when only the preview command plugin is loaded' do
        code = "require 'aspera/plugins/preview/commands'; puts Aspera::Cli::ProcessSettings.settings.map(&:name).grep(/Node::Api/).sort"
        out = IO.popen([RbConfig.ruby, '-I', lib, '-e', code], err: File::NULL, &:read)
        expect(out.split("\n")).to eq(%w[Node::Api.api_options Node::Api.dynamic_key])
      end
    end
  end
end
