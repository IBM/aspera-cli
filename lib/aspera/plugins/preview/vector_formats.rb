# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# spellchecker:ignore svgz getch

require 'strscan'

module Aspera
  module Plugins
    module Preview
      # Images that are like programs: they can read other files, and PostScript is a programming language.
      # They are found from the content, as those of `ImageFormats`, and converted only in a sandbox (see `VectorConverter`).
      module VectorFormats
        # Number of first bytes that tell the format: the root element of a SVG follows comments and declarations
        HEAD_SIZE = 64 * 1024
        # EPS with a binary header: position and size of the PostScript part follow
        EPS_BINARY = "\xC5\xD0\xD3\xC6".b.freeze
        GZIP = "\x1F\x8B\x08".b.freeze
        POSTSCRIPT = '%!PS'.b.freeze
        # XML, unlike HTML, has only this end of comment
        COMMENT_END = Regexp.union('-->').freeze

        class << self
          # @param head [String] First bytes of the file (at least `HEAD_SIZE`, if it has them)
          # @param name [String] Name of the file
          # @return [Symbol, nil] `:svg`, `:svgz` (compressed SVG, only from its extension), `:ps` (also EPS),
          #   `:eps_binary` (EPS with a binary header), or `nil`
          def find(head, name)
            head = head.b
            return :ps if head.start_with?(POSTSCRIPT)
            return :eps_binary if head.start_with?(EPS_BINARY)
            return :svgz if head.start_with?(GZIP) && File.extname(name).casecmp?('.svgz')
            return :svg if svg?(head)
            nil
          end

          private

          # @return [Boolean] `true` if the root element is `svg`. Nothing is interpreted: neither entities nor encodings.
          def svg?(head)
            scanner = StringScanner.new(head)
            scanner.skip(/\xEF\xBB\xBF/n)
            loop do
              scanner.skip(/\s+/n)
              found =
                if scanner.skip(/<\?/n) then scanner.skip_until(/\?>/n)
                elsif scanner.skip(/<!--/n) then scanner.skip_until(COMMENT_END)
                elsif scanner.skip(/<!DOCTYPE\s/n) then skip_document_type(scanner)
                else return scanner.match?(%r{<(?:[A-Za-z_][\w.-]*:)?svg[\s/>]}n) ? true : false
                end
              return false unless found
            end
          end

          # Up to `>`, which can also be in a string, a comment, or the declarations between brackets
          # @return [Boolean] `false` if the end is not found
          def skip_document_type(scanner)
            declarations = false
            until scanner.eos?
              scanner.skip(/[^\[\]<>"']+/n)
              if scanner.skip(/<!--/n)
                return false unless scanner.skip_until(COMMENT_END)
                next
              end
              case scanner.getch
              when '"' then return false unless scanner.skip_until(/"/n)
              when "'" then return false unless scanner.skip_until(/'/n)
              when '[' then declarations = true
              when ']' then declarations = false
              when '>' then return true unless declarations
              when '<', nil then next
              end
            end
            false
          end
        end
      end
    end
  end
end
