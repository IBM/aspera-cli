# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../reference'

module Aspera
  module Secret
    module Store
      # A store that reads secrets, and cannot create nor delete them.
      # The class has a constant `READ_ONLY`: the error, which tells what to use instead.
      module ReadOnly
        def read_only? = true

        def set(_options)
          raise Error, self.class::READ_ONLY
        end

        def delete(**)
          raise Error, self.class::READ_ONLY
        end

        def write_reference(_ref, _fields)
          raise Error, self.class::READ_ONLY
        end
      end
    end
  end
end
