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

  it 'gives each spec file of a part to exactly one process, those that check delays after the others' do
    parts = described_class.parts(4, processes: 2)
    expect(parts.flatten.sort).to(eq(described_class.files))
    steps = parts.map { |part| described_class.steps(part, 2) }
    steps.each_with_index { |list, index| expect(list.flatten.sort).to(eq(parts[index])) }
    expect(steps.map { |list| list.first.length }).to(all(eq(2)))
    expect(steps.flat_map { |list| list[1..].flatten }).to(contain_exactly('spec/ascp_managed_process_spec.rb', 'spec/secret/store/command_spec.rb'))
  end
end
