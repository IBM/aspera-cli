# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/uri_reader'
require_relative '../lib/aspera/cli/test_kit'
require 'bundler/setup'

RSpec.describe(Aspera::UriReader) do
  it 'fails on bad uri' do
    Aspera::UriReader.read('unknown:///foo.bar')
    raise 'Shall not reach here'
  rescue Aspera::InternalError => e
    expect(e.message).to(include('unexpected value: "unknown"'))
  end

  it 'reads file with short form (no authority)' do
    content = Aspera::UriReader.read("file:#{__FILE__}")
    expect(content).to(include('frozen_string_literal'))
  end

  it 'reads file with short absolute form' do
    content = Aspera::UriReader.read("file:#{File.expand_path(__FILE__)}")
    expect(content).to(include('frozen_string_literal'))
  end

  it 'resolves path from short file uri via read_as_file' do
    path = Aspera::UriReader.read_as_file("file:#{__FILE__}")
    expect(path).to(eq(__FILE__))
  end

  describe '.local_path' do
    it 'gives the local file of a file: URL or a bare path' do
      expect(described_class.local_path('file:////tmp/a.yml')).to(eq('/tmp/a.yml'))
      expect(described_class.local_path('file:///rel/a.yml')).to(eq('rel/a.yml'))
      expect(described_class.local_path('/tmp/a.yml')).to(eq('/tmp/a.yml'))
    end

    it 'replaces ~/ at the start of the path by the home folder' do
      allow(Dir).to(receive(:home).and_return('/home/me'))
      expect(described_class.local_path('file:///~/dir/a.yml')).to(eq('/home/me/dir/a.yml'))
      expect(described_class.local_path('file:~/a.yml')).to(eq('/home/me/a.yml'))
      expect(described_class.read_as_file('file:///~/a.yml')).to(eq('/home/me/a.yml'))
      # Not at the start, or not the folder of the current user: as it is
      expect(described_class.local_path('file:////tmp/~/a.yml')).to(eq('/tmp/~/a.yml'))
      expect(described_class.local_path('file:///~other/a.yml')).to(eq('~other/a.yml'))
    end

    it 'keeps an absolute path whose first folder has a short name' do
      %w[/a/x.yml /ab/x.yml /~a/x.yml].each { |path| expect(described_class.local_path(path)).to(eq(path)) }
      expect(described_class.local_path('/./x.yml')).to(eq(File.expand_path('x.yml')))
      expect(described_class.local_path('/../x.yml')).to(eq(File.expand_path('../x.yml')))
    end

    it 'gives a Windows path with a drive letter as is, not as a URI with scheme d' do
      expect(described_class.local_path('D:/a/_temp/plugins.yml')).to(eq('D:/a/_temp/plugins.yml'))
      expect(described_class.local_path('c:\\Users\\me\\plugins.yml')).to(eq('c:\\Users\\me\\plugins.yml'))
      expect(described_class.local_path('file:///D:/a/plugins.yml')).to(eq('D:/a/plugins.yml'))
    end

    it 'reads a Windows path with a drive letter as a local file' do
      path = 'D:/a/plugins.yml'
      allow(File).to(receive(:read).with(path).and_return('content'))
      expect(described_class.read(path)).to(eq('content'))
    end

    it 'gives nil for a URL that is not a local file' do
      expect(described_class.local_path('https://example.com/a.yml')).to(be_nil)
      expect(described_class.local_path('data:text/plain,abc')).to(be_nil)
    end
  end

  describe 'read_as_file of a https URL' do
    include Aspera::Cli::TestKit

    it 'downloads to the file returned, whatever the name of header Content-Disposition' do
      http_answers { |request| http_response('content', headers: {'Content-Type' => 'application/octet-stream', 'Content-Disposition' => 'attachment; filename=other.bin'}) if request.path.eql?('/file.bin') }
      path = Aspera::UriReader.read_as_file('https://files.example.com/file.bin')
      expect(File.read(path)).to(eq('content'))
    ensure
      FileUtils.rm_f(path) unless path.nil?
    end
  end

  it 'decodes data scheme' do
    expect(Aspera::UriReader.read('data:text/plain;base64,SGVsbG8gd29ybGQh')).to(eq('Hello world!'))
  end

  describe '.read_first' do
    let(:urls) { %w[https://first.example/doc https://second.example/doc] }

    before do
      allow(Aspera::UriReader).to(receive(:read_fail_fast).with(urls.first).and_raise(StandardError, 'unreachable'))
      allow(Aspera::UriReader).to(receive(:read).with(urls.last).and_return('last content'))
    end

    it 'uses the next URL on read error' do
      expect(Aspera::UriReader.read_first(urls)).to(eq('last content'))
      expect(Aspera::UriReader).to(have_received(:read_fail_fast).with(urls.first))
    end

    it 'uses the next URL when validation fails' do
      allow(Aspera::UriReader).to(receive(:read_fail_fast).with(urls.first).and_return('<html>'))
      result = Aspera::UriReader.read_first(urls) do |content|
        raise 'invalid' if content.start_with?('<')
        content.upcase
      end
      expect(result).to(eq('LAST CONTENT'))
    end

    it 'does not read further URLs when the first is valid' do
      allow(Aspera::UriReader).to(receive(:read_fail_fast).with(urls.first).and_return('first content'))
      expect(Aspera::UriReader.read_first(urls)).to(eq('first content'))
      expect(Aspera::UriReader).not_to(have_received(:read).with(urls.last))
    end

    it 'raises the failure of the last URL' do
      allow(Aspera::UriReader).to(receive(:read).with(urls.last).and_raise(StandardError, 'down'))
      expect { Aspera::UriReader.read_first(urls) }.to(raise_error(StandardError, 'down'))
    end

    it 'gives read options to each read' do
      headers = {'Referer' => 'https://app.example/1.0'}
      allow(Aspera::UriReader).to(receive(:read_fail_fast).with(urls.first, headers: headers).and_raise(StandardError, 'unreachable'))
      allow(Aspera::UriReader).to(receive(:read).with(urls.last, headers: headers).and_return('last content'))
      expect(Aspera::UriReader.read_first(urls, headers: headers)).to(eq('last content'))
      expect(Aspera::UriReader).to(have_received(:read_fail_fast).with(urls.first, headers: headers))
    end
  end
end
