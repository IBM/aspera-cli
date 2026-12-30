# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../build/lib/sdk_versions'

RSpec.describe(SdkVersions) do
  let(:published) { {versions: %w[1.1.10 1.1.9], urls: {'1.1.10' => %w[https://sdk.example.com/linux https://sdk.example.com/macos]}} }
  let(:locations) do
    [
      {'version' => '1.1.9', 'url' => 'https://sdk.example.com/old'},
      {'version' => '1.1.10', 'url' => 'https://sdk.example.com/linux'},
      {'version' => '1.1.10', 'url' => 'https://sdk.example.com/macos'}
    ]
  end

  it 'finds nothing when all versions are known, and the default one is the latest' do
    expect(described_class.problems(published, locations, '1.1.10')).to(be_empty)
  end

  it 'finds a version or an archive that is missing' do
    expect(described_class.problems(published, locations[1..], '1.1.10')).to(eq(['version 1.1.9 is missing']))
    expect(described_class.problems(published, locations[..1], '1.1.10')).to(eq(['archive is missing: https://sdk.example.com/macos']))
  end

  it 'finds a default version that is not the latest (order of versions, not of strings)' do
    expect(described_class.problems(published, locations, '1.1.9')).to(eq(['default version is 1.1.9, the latest is 1.1.10']))
  end

  it 'fails when the catalog gives nothing' do
    expect { described_class.problems({versions: [], urls: {}}, locations, '1.1.10') }.to(raise_error(/No version/))
  end

  it 'makes the locations of new archives, with the version read in ascp' do
    url = 'https://sdk.example.com/1.1.11/ibm-aspera-transfer-sdk-linux-aarch64-1.1.11.tar.gz'
    client = instance_double(Aspera::Rest::Client, call: nil)
    allow(Aspera::Rest::Client).to(receive(:new).and_return(client))
    allow(Aspera::Ascp::Installation.instance).to(receive(:extract_archive_files)) do |_url, _io, &block|
      block.call('sdk/sbin/transferd', StringIO.new('GLIBC_9.9'), nil, true)
      block.call('sdk/bin/ascp', StringIO.new("\x00GLIBC_2.9\x00GLIBC_2.28A4.4.9.3472 a3140a3\x00"), nil, true)
    end
    expect(described_class.new_locations({versions: [], urls: published[:urls].merge('1.1.11' => [url])}, locations)).to(eq([{
      'version' => '1.1.11', 'os' => 'linux', 'arch' => 'arm64', 'platform' => 'linux-arm64', 'url' => url,
      'ascp' => '4.4.9.3472', 'ascp_glibc' => '2.28', 'comment' => '4.4.9.3472 a3140a3'
    }]))
  end

  it 'reads the catalog' do
    allow(Aspera::UriReader).to(receive(:read)) do |url|
      case url
      when %r{/aspera--aspera-transfer-sdk\z} then '{"contentFetchId":"ID"}'
      when %r{/ID/content/downloads\.json\z} then '{"sections":[{"subsections":[{"title":"1.1.10","downloadEntries":[{"title":"Linux","url":"https://sdk.example.com/linux"}]}]}]}'
      when %r{/ID/content/releaseNotes\.md\z} then '<h2>IBM Aspera Transfer SDK 1.1.10</h2> ascp v4.4.9 <h2>IBM Aspera Transfer SDK 1.1.9</h2>'
      end
    end
    expect(described_class.published).to(eq({versions: %w[1.1.10 1.1.9], urls: {'1.1.10' => ['https://sdk.example.com/linux']}}))
  end
end
