# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Node API of a bucket: delegated token given to the transfer server (no network).

require 'aspera/oauth/client/factory'
require 'aspera/persistency_folder'
require 'aspera/plugins/cos/api'
require 'json'
require 'tmpdir'

RSpec.describe(Aspera::Plugins::Cos::Api) do
  let(:token_calls) { [] }

  around do |example|
    factory = Aspera::OAuth::Factory.instance
    previous = factory.persist_mgr
    Dir.mktmpdir do |folder|
      @cache_folder = folder
      factory.persist_mgr = Aspera::PersistencyFolder.new(folder)
      example.run
    ensure
      factory.persist_mgr = previous
    end
  end

  before do
    ats_info = {'ATSEndpoint' => 'https://ats.example.com:443', 'AccessKey' => {'Id' => 'key_id', 'Secret' => SecureRandom.hex}}
    allow_any_instance_of(Aspera::Plugins::Cos::S3).to(receive(:fasp_connection_info).and_return(ats_info))
    # as the IAM service: no expiration in the answer
    allow_any_instance_of(Aspera::OAuth::Generic).to(receive(:create_token)) do
      token_calls.push("delegated-#{token_calls.length + 1}")
      instance_double(Net::HTTPResponse, body: JSON.generate('delegated_refresh_token' => token_calls.last))
    end
  end

  def delegated_token
    api = described_class.new(instance_id: 'crn:v1:example', api_key: 'example', endpoint: 'https://s3.example.com', bucket: 'bkt')
    JSON.parse(api.params[:headers]['X-Aspera-Storage-Credentials']).dig('token', 'delegated_refresh_token')
  end

  it 'requests a new delegated token each time, and does not cache it' do
    expect(delegated_token).to(eq('delegated-1'))
    expect(delegated_token).to(eq('delegated-2'))
    expect(Dir.glob(File.join(@cache_folder, '**', '*delegated*'))).to(be_empty)
  end
end
