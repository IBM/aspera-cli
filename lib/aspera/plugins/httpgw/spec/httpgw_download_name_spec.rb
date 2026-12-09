# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# The name of the zip file of a download comes from the application (e.g. name of a package): a name, not a path.

require 'spec_helper'
require_relative '../api'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Plugins
    module Httpgw
      RSpec.describe(Api) do
        let(:api) { described_class.allocate }
        let(:destination) { File.join(Dir.tmpdir, "ascli_#{SecureRandom.hex(4)}") }
        let(:saved) { [] }

        before do
          allow(api).to(receive(:create).and_return({'url' => 'https://gw.example.com/download/uuid1'}))
          allow(api).to(receive(:call)) { |**args| saved.push(args[:save_to]) }
        end

        # @return [String] path where the download is saved
        def download_to(download_name)
          api.download({'paths' => [{'source' => 'a.txt'}, {'source' => 'b.txt'}], 'destination_root' => destination, 'download_name' => download_name})
          saved.first
        end

        it 'saves the zip file under the destination folder, with the name of the application' do
          expect(download_to('my package')).to(eq(File.join(destination, 'my package.zip')))
        end

        ['../../evil', '/etc/evil', 'a/../b', '..'].each do |name|
          it "does not use the separators of the name #{name.inspect}" do
            path = download_to(name)
            expect(File.dirname(path)).to(eq(destination))
            expect(File.basename(path)).not_to(include('/'))
            expect(Environment.inside_folder?(path, destination)).to(be(true))
          end
        end
      end
    end
  end
end
