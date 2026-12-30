# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require 'open3'
require 'rbconfig'

# An application loads only the file that it uses
RSpec.describe('Files of the OAuth and REST clients') do
  lib = File.expand_path('../lib', __dir__)
  Dir[File.join(lib, 'aspera/{oauth/client,rest}/*.rb')].map { |path| path.delete_prefix("#{lib}/").delete_suffix('.rb') }.each_slice(4) do |names|
    it "load alone: #{names.join(', ')}" do
      results = names.map { |name| Thread.new { [name, Open3.capture2e(RbConfig.ruby, '-I', lib, '-r', 'bundler/setup', '-e', "require '#{name}'")] } }.map(&:value)
      failed = results.reject { |_, (_, status)| status.success? }.map { |name, (output, _)| "#{name}: #{output.lines.first}" }
      expect(failed).to(eq([]))
    end
  end
end
