# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Code shared by plugins (as the bundle `browser_login`), in another plugin folder than the bundle that uses it (`api_contract`)

module Aspera
  module Plugins
    module ApiContractLib
      # Module loaded by `Aspera::BundleRegistry.require_bundle`
      module Shared
        class << self
          # @return [String] Value checked by the contract
          def value = 'shared code'
        end
      end
    end
  end
end
