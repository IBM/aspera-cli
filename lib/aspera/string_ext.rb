# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

module Aspera
  # Methods added to `String`, only in the files that activate them with: `using Aspera::StringExt` (class `String` is not changed)
  module StringExt
    refine ::String do
      # Transform capitalized to snake case
      def capital_to_snake
        gsub(/([a-z\d])([A-Z])/, '\1_\2')
          .gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
          .downcase
      end

      # Transform snake case to capitalized
      def snake_to_capital
        split('_').map(&:capitalize).join
      end
    end
  end
end
