# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Parts of the unit tests run at the same time by CI (build/lib/spec_shard.rb): no spec file is forgotten

require_relative '../build/lib/spec_shard'

RSpec.describe(SpecShard) do
  it 'gives each spec file to exactly one part' do
    [1, 3, 4].each { |count| expect(described_class.parts(count).flatten.sort).to(eq(described_class.files)) }
    expect(described_class.files).to(include('spec/spec_shard_spec.rb', 'lib/aspera/plugins/node/spec/node_api_spec.rb'))
  end
end
