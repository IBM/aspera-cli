# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'logger'
require 'set'
require 'singleton'
require 'json'
require 'uri'
require 'strscan'

module Aspera
  module Secret
    # remove secret from logs and output
    #
    # Secrets are identified:
    # - by key name, in structures (`secret?`, `hidden_copy`) and in strings with known patterns (`hide_secrets_in_string`)
    # - by value, when declared where they come from (`add_secret_values`, `add_secrets_in`): option values, tokens, ...
    # - in a structure encoded in base64 JSON in a URL query (e.g. context of a Faspex 5 public link): declared by `add_secrets_in`,
    #   else hidden in logs only (`hide_serialized_secrets`, e.g. in an API response)
    #
    # @!method self.instance
    #   Returns the singleton instance of Secret::Hider
    #   @return [Secret::Hider] the singleton instance
    class Hider
      include Singleton

      # display string for hidden secrets (see `Environment::UNICODE_TO_ASCII`)
      HIDDEN_PASSWORD = '🔑'
      # env vars for ascp with secrets
      ASCP_ENV_SECRETS = %w[ASPERA_SCP_PASS ASPERA_SCP_KEY ASPERA_SCP_FILEPASS ASPERA_PROXY_PASS ASPERA_SCP_PROXY_AUTH_PASSWORD ASPERA_SCP_TOKEN].freeze
      # keys in hash that contain secrets (`passcode`: e.g. of a Faspex 5 public link, in its context, or in header `Passcode`)
      KEY_SECRETS = %w[password secret passphrase passcode _key apikey crn token].freeze
      HTTP_SECRETS = %w[Authorization].freeze
      ALL_SECRETS = (ASCP_ENV_SECRETS + KEY_SECRETS + HTTP_SECRETS).freeze
      NON_ENV_SECRETS = (KEY_SECRETS + HTTP_SECRETS).freeze
      # not secrets: `*_file` is the path of a file (e.g. `ca_file`)
      KEY_FALSE_POSITIVES = [/^access_key$/, /^fallback_private_key$/, /public_key$/, /^token_type$/, /_file$/].freeze
      # Keys of a form or URL query whose values are credentials, though their names do not denote a secret (not in JSON, e.g. `code` of an error):
      # OAuth authorization code (RFC 6749 §4.1.2), e.g. in the URL of a redirect, PKCE code verifier (RFC 7636 §4.5), JWT assertion (RFC 7523 §2.1)
      FORM_CREDENTIALS = %w[code code_verifier assertion].freeze
      # boolean values as text: not secrets, even for a name that denotes a secret (e.g. `show_secrets`)
      BOOLEAN_TEXTS = %w[yes no true false].freeze
      # min length of the value of a key in logged data (`key: value`, without quotes)
      LOGGED_VALUE_LENGTH = 5
      # min length of a declared secret value to be hidden inside a string: shorter ones are hidden only when they are the whole string,
      # else common words would be hidden (e.g. password `aspera` in URLs), or optionally as a word (`short_in_text`)
      VALUE_IN_STRING_LENGTH = 8
      # regex that define named captures :begin and :end, and :key for the name of a key (not hidden if it is not a secret, see `KEY_FALSE_POSITIVES`).
      # A value without quotes may contain other keys: the regex stops before it, a second one, with :end, reads it if the key is a secret.
      # The text may come from a client (`mcp server`) or a remote server: the time must be linear in its size, whatever it is.
      # So a name is read once (`*+`), and what cannot contain a secret is matched without :begin (or :end), not to be read again (see `hide_pattern`).
      REGEX_LOG_REPLACES = [
        # private key values, e.g. `PRIVATE`, `RSA PRIVATE`, `ENCRYPTED PRIVATE`, `OPENSSH PRIVATE` (place first); a public key is not a secret
        /(?<begin>--+BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY--+)[[:ascii:]]+?(?<end>--+?END (?:[A-Z0-9]+ )*PRIVATE KEY--+)\n*/,
        # CLI manager get/set options
        /(?<begin>[sg]et (?:#{KEY_SECRETS.join('|')})=).*(?<end>)/i,
        # env var ascp exec
        /(?<begin> (?:#{ASCP_ENV_SECRETS.join('|')})=)[^ \n]+(?<end> |$)/,
        # rendered JSON or Ruby (quoted key or legacy symbol key: `"k":"v"`, `"k" => "v"`, `:k=>"v"`)
        /(?<begin>(?:(?<quote>["'])|:)(?=[^"':=]*?(?:#{ALL_SECRETS.join('|')}))(?<key>[^"':=]*+)\k<quote>? *(?:=>|:) *")(?:[^"\\]|\\.)+(?<end>")/i,
        # rendered Ruby 3.4+ symbol key: `k: "v"`
        /(?<begin>\b(?=\w*?(?:#{ALL_SECRETS.join('|')}))(?<key>\w*+): *")(?:[^"\\]|\\.)+(?<end>")/i,
        # rendered Ruby Struct or object: `k="v"`, `@k="v"`
        /(?<begin>@?\b(?=\w*?(?:#{ALL_SECRETS.join('|')}))(?<key>\w*+)=")(?:[^"\\]|\\.)+(?<end>")/i,
        # query parameter of URL: `?token=v` or `&client_secret=v`
        [
          /(?<begin>[?&](?=[^=&\s"]*?(?:#{KEY_SECRETS.join('|')}))(?<key>[^=&\s"]*+)=)(?=[^&\s"#])|[?&][^=&\s"]*+/i,
          /\G[^&\s"#]++(?<end>)/
        ],
        # query parameter of URL, OAuth credential: `?code=v`
        /(?<begin>[?&](?:#{FORM_CREDENTIALS.join('|')})=)[^&\s"#]+(?<end>)/,
        # logged data, up to the end of the line (:key is the end of the name, e.g. `_key` of `access_key: v`)
        [
          /(?<begin>(?<key>#{NON_ENV_SECRETS.join('|')})[ =:]+)(?=[^ "\n]{#{LOGGED_VALUE_LENGTH}})/i,
          # Not the end of the line: no key in this word has a value, but the last one if a space follows it, e.g. `token:token: v`
          /\G(?:[^ "\n]++(?<end>$)|(?:(?!(?:#{NON_ENV_SECRETS.join('|')})[=:]*[ ])[^ "\n])*+)/i
        ],
        # cred in http dump
        /(?<begin>(?:#{HTTP_SECRETS.join('|')}): )[^\\]+(?<end>\\)/i
      ].freeze
      # Key/value pairs of a structure serialized in a string (e.g. raw HTTP body), with named captures :begin, :key, :value and :end
      REGEX_SERIALIZED_PAIRS = {
        # JSON, string value: `"key":"value"`
        json: /(?<begin>"(?<key>(?:[^"\\]|\\.)*)"\s*:\s*")(?<value>(?:[^"\\]|\\.)*)(?<end>")/,
        # form or URL query: `key=value&key=value`, `?key=value`
        form: /(?<begin>(?:\A|[?&])(?<key>[^=&\s"#?]+)=)(?<value>[^&\s"#]*)(?<end>)/,
        # XML, text of an element: `<Key>value</Key>`, also with attributes (e.g. the secret of the access key in `faspConnectionInfo` of COS);
        # attributes and text stop at the next `<` (linear)
        xml:  %r{(?<begin><(?<key>[A-Za-z_][\w.:-]*)(?:\s[^<>]*)?>)(?<value>[^<]*)(?<end></\k<key>>)}
      }.freeze
      # HTTP header with cookies, e.g. in the debug output of `Net::HTTP`: `Cookie: name=value; name=value`, `Set-Cookie: name=value; Path=/`
      REGEX_COOKIE_HEADER = /^(?<begin>(?<name>(?:Set-)?Cookie):[ \t]*)(?<value>[^\r\n]*)/i
      # `name=value` of a cookie in the header, with named capture :begin. `Set-Cookie`: the first one only, others are attributes (e.g. `Max-Age=60`)
      REGEX_COOKIE_PAIR = /(?<begin>(?:\A|;)[ \t]*[^=;\s]+=)[^;\r\n]+/
      # Value of a query parameter of a URL, long enough to be a structure encoded in base64 (see `encoded_secret?`), with named captures :begin and :value.
      # No `?` in the name: else polynomial on many `?`. No `\` in the value: end of a URL in JSON with `&` escaped (e.g. `\u0026` by Go)
      REGEX_QUERY_ENCODED = /(?<begin>[?&][^=&\s"#?]+=)(?<value>[^&\s"#\\]{16,})/
      # Scheme and host of a URL (see `url_tokens`)
      REGEX_URL_AUTHORITY = %r{\A[a-z][a-z0-9+.-]*://[^/?#]*}i
      # Path segment or query value of a URL (see `url_tokens`)
      REGEX_URL_PART = %r{[/=]([^/?&#=\s"\\]+)}
      # Bytes of the scheme of a URL (see `url_ranges`): letters, digits, `+`, `.`, `-`
      URL_SCHEME_BYTES = Set.new([*'a'..'z', *'A'..'Z', *'0'..'9', '+', '.', '-'].map(&:ord)).freeze
      # Bytes of the first character of the scheme of a URL: letters
      URL_SCHEME_FIRST_BYTES = Set.new([*'a'..'z', *'A'..'Z'].map(&:ord)).freeze
      # Max length of the scheme of a URL in a text (see `url_ranges`)
      URL_SCHEME_MAX_LENGTH = 32
      # Rest of an absolute URL in a text, after `://` (see `url_ranges`): up to a space, a quote, `<`, `>`, `\` (e.g. escaped quote `\"` of a dump),
      # a parenthesis or a backtick
      REGEX_URL_REST = /[^\s"'<>\\()`]+/
      # Min length of a part of a URL that may be a token (see `url_tokens`): shorter ones are often identifiers or names
      URL_TOKEN_MIN_LENGTH = 32
      # Min Shannon entropy, in bits per character, of a part of a URL that is a token (see `url_tokens`): random base64 or alphanumeric
      # characters, more than 4.1 with 32 of them (up to 6), names with words 3.5 to 4.5
      URL_TOKEN_MIN_ENTROPY = 4.0
      # Separators of the words of a name in a URL, once decoded (see `url_token?`), e.g. a file name `Product_Server_V4.4.x_for_Linux.pdf`
      REGEX_NAME_SEPARATORS = %r{[\s_.+~/:-]+}
      # Word of a name: letters in upper case then in lower case (`IBM`, `Linux`, `pdf`), then digits (`V4`), or digits then lower case (`64bit`).
      # A random token, cut at its separators, has parts with mixed case and digits in any order
      REGEX_NAME_WORD = /\A(?:[A-Z]*[a-z]*\d*|\d+[a-z]*)\z/
      # A character that is not in the name of a key in a log line (see `false_positive_key?`)
      REGEX_NOT_IN_KEY = /[\s,;{}\[\]()<>@#|"':=&?]/
      private_constant :HIDDEN_PASSWORD, :ASCP_ENV_SECRETS, :KEY_SECRETS, :HTTP_SECRETS, :ALL_SECRETS, :NON_ENV_SECRETS, :KEY_FALSE_POSITIVES, :BOOLEAN_TEXTS, :LOGGED_VALUE_LENGTH, :VALUE_IN_STRING_LENGTH, :REGEX_LOG_REPLACES, :REGEX_SERIALIZED_PAIRS,
        :FORM_CREDENTIALS, :REGEX_COOKIE_HEADER, :REGEX_COOKIE_PAIR, :REGEX_QUERY_ENCODED, :REGEX_NOT_IN_KEY, :REGEX_URL_AUTHORITY, :REGEX_URL_PART,
        :URL_SCHEME_BYTES, :URL_SCHEME_FIRST_BYTES, :URL_SCHEME_MAX_LENGTH, :REGEX_URL_REST, :URL_TOKEN_MIN_LENGTH, :URL_TOKEN_MIN_ENTROPY, :REGEX_NAME_SEPARATORS, :REGEX_NAME_WORD
      # Secret values declared, and their escaped forms, with the regular expressions that find them in a text.
      # Replaced, not modified, for readers in other threads.
      # @!attribute forms [Set<String>] Values, and their escaped forms
      # @!attribute long  [Regexp, nil] Finds the ones long enough to be hidden inside a string
      # @!attribute short [Regexp, nil] Finds the shorter ones, as a word
      DeclaredValues = Data.define(:forms, :long, :short) do
        # @param added [Array<String>] Values, and their escaped forms
        # @return [DeclaredValues] With these values, `self` if it has them all
        def add(added)
          all = forms | added
          return self if all.size.eql?(forms.size)
          long, short = all.partition { |v| v.length >= VALUE_IN_STRING_LENGTH }
          self.class.new(
            forms: all.freeze,
            # Longest first, so that a secret is not partly hidden by another one that it contains
            long:  long.empty? ? nil : Regexp.union(long.sort_by { |v| -v.length }),
            short: short.empty? ? nil : /(?<![[:alnum:]])#{Regexp.union(short.sort_by { |v| -v.length })}(?![[:alnum:]])/
          )
        end
      end
      private_constant :DeclaredValues

      attr_accessor :log_secrets

      # Secret values declared that are hidden in results.
      # Where the commands of several clients run in one process (`mcp server`), the values declared by a command are for its result only:
      # the former ones are set back when it ends (see `Cli::ProcessSettings`), else a value given by a client, e.g. a common word, would be hidden in the results of the others.
      # The logs of the process hide all the values declared since its start (`hide_secrets_in_log`, and parameter `log` of `hidden_copy`).
      # @return [DeclaredValues]
      attr_reader :declared_values

      # @param values [DeclaredValues] Value returned formerly by `declared_values`
      def declared_values=(values)
        @mutex.synchronize { @declared_values = values }
      end

      # @return [Proc] new log formatter that hides secrets
      def log_formatter(original_formatter)
        original_formatter ||= Logger::Formatter.new
        # NOTE: that @log_secrets may be set AFTER this init is done, so it's done at runtime
        # Hiding is applied on the formatted line, so that non-String messages (e.g. Exception) are covered too
        return lambda do |severity, date_time, program_name, msg|
          line = original_formatter.call(severity, date_time, program_name, msg)
          line = hide_secrets_in_log(line) if line.is_a?(String) && !@log_secrets
          line
        end
      end

      # Replace secrets in a string with the hidden password placeholder
      # @param value [String] Input string possibly containing secrets
      # @param all   [Boolean] `false`: only declared values and private keys, `true`: also all known secret patterns
      # @return [String] String with secrets replaced by placeholder
      # @api public
      def hide_secrets_in_string(value, all: false)
        hide_patterns(hide_values_in_string(value, hidden_marker), all ? REGEX_LOG_REPLACES : REGEX_LOG_REPLACES.first(1))
      end

      # Same as `hide_secrets_in_string` with all patterns, for the logs of the process:
      # hides all the values declared since its start, see `declared_values`
      # @param value [String] Input string possibly containing secrets
      # @return [String] String with secrets replaced by placeholder
      def hide_secrets_in_log(value)
        hide_patterns(hide_values_in_string(value, hidden_marker, log: true), REGEX_LOG_REPLACES)
      end

      # @param keyword [String, Symbol] Key name to check
      # @param value   [String]         Associated value (must be a String to be a secret)
      # @return [Boolean] true if the key denotes a secret
      def secret?(keyword, value)
        keyword = keyword.to_s if keyword.is_a?(Symbol)
        # only Strings can be secrets, not booleans, or hash, arrays
        return false unless keyword.is_a?(String) && value.is_a?(String)
        return true if @additional_keys.include?(keyword)
        keyword = keyword.downcase
        # those are not secrets
        return false if false_positive?(keyword)
        # check if keyword (name) contains an element that designate it as a secret
        ALL_SECRETS.any? { |kw| keyword.include?(kw.downcase) }
      end

      # Stricter than `secret?`, for a value to be moved (e.g. to the vault), not only hidden:
      # the name must end with a word that denotes a secret, e.g. `client_secret`, but not `ssh_keys` (paths), `show_secrets` or `cache_tokens`
      # @param name [String, Symbol] Name of an option
      # @return [Boolean] true if the value of the option is itself a secret
      def secret_name?(name)
        name = name.to_s.downcase
        !false_positive?(name) && name.end_with?(*KEY_SECRETS)
      end

      # A secret is a String, but it may have been read as a number (e.g. a password with only digits, in JSON or YAML): hidden under the name of a secret only,
      # not under a name that contains it, e.g. `token_lifetime`
      # @param keyword [String, Symbol] Key name
      # @param value   [Object]         Associated value
      # @return [Boolean] `true` if the value is not to be displayed
      def hidden_value?(keyword, value) = value.is_a?(Numeric) ? secret_name?(keyword) : secret?(keyword, value)
      private :hidden_value?

      # Hides secrets in a structure: by key name, and declared values, also in key names (e.g. a secret given as name of a parameter).
      # Containers are copied, not modified: the structure may be shared (e.g. configuration, transfer spec).
      # @param obj           [Object]  Hash, Array, Struct, String, or other value (returned as is)
      # @param short_in_text [Boolean] `true`: a declared value shorter than 8 characters is also hidden inside a text, as a word
      #   (not next to a letter or digit), e.g. a short password in an error message of `mcp server`
      # @param serialized    [Boolean] `true`: also hide secrets by key name in structures serialized in strings (see `hide_serialized_secrets`)
      # @param log           [Boolean] `true`: for the logs, all the values declared since the start of the process, see `declared_values`
      # @return [Object] Copy of obj with secrets replaced by placeholder
      def hidden_copy(obj, short_in_text: false, serialized: false, log: false)
        copy = ->(item) { hidden_copy(item, short_in_text: short_in_text, serialized: serialized, log: log) }
        case obj
        when Hash then obj.to_h { |k, v| [k.is_a?(String) ? copy.call(k) : k, hidden_value?(k, v) ? hidden_marker : copy.call(v)] }
        when Array then obj.map(&copy)
        when Struct then obj.dup.tap { |s| s.each_pair { |k, v| s[k] = hidden_value?(k, v) ? hidden_marker : copy.call(v) } }
        when String
          text = hide_values_in_string(obj, hidden_marker, short_in_text: short_in_text, log: log)
          serialized ? hide_serialized_secrets(text) : text
        else obj
        end
      end

      # Hides secrets by key name (see `secret?`) in a structure serialized in a string, e.g. the raw body of an HTTP request or response:
      # JSON (`"key":"value"`), form or URL query (`key=value&...`, also OAuth credentials such as `code`, see `FORM_CREDENTIALS`),
      # the values of cookies in HTTP headers (`Cookie`, `Set-Cookie`), the value of a URL query that is a structure encoded in base64 JSON
      # with a secret (e.g. the context of a Faspex 5 public link in an API response, not declared: shown in results, see `add_encoded_secrets`),
      # and the parts of absolute URLs that look like tokens (see `url_tokens`, e.g. a signed download link in an HTML page).
      # Keys, names of cookies and other values are kept.
      # Needed before such a string is dumped in logs: the dump escapes its quotes, so the patterns of the log formatter would not match.
      # @param value [String] Text
      # @return [String] Text with the values of secret keys replaced by placeholder, or `value` itself if it has none
      def hide_serialized_secrets(value)
        marker = hidden_marker
        text = value
        unless text.valid_encoding? && Encoding.compatible?(text, marker)
          # e.g. binary data with non-ASCII bytes (raw HTTP body): UTF-8 text if valid, else bytes
          text = value.dup.force_encoding(Encoding::UTF_8)
          text, marker = value.b, marker.b unless text.valid_encoding?
        end
        ranges = secret_ranges(text)
        return value if ranges.empty?
        result = String.new(encoding: text.encoding)
        position = 0
        ranges.each do |range|
          result << text.byteslice(position...range.begin) << marker
          position = range.end
        end
        result << text.byteslice(position..)
      end

      # Same as `hide_serialized_secrets`, for a text cut in parts (e.g. the parts of an HTTP body in the debug output of `Net::HTTP`):
      # the secrets are found in the whole text, and hidden in each part, also when cut between two parts.
      # @param value [String] Text, the parts joined
      # @return [Array<Range>] Ranges of bytes of `value` to hide, sorted, not overlapping
      def serialized_secret_ranges(value)
        text = value
        unless text.valid_encoding? && text.encoding.ascii_compatible?
          text = value.dup.force_encoding(Encoding::UTF_8)
          text = value.b unless text.valid_encoding?
        end
        secret_ranges(text)
      end

      # Parts of a URL that look like credentials: path segments and query values of at least `URL_TOKEN_MIN_LENGTH` characters,
      # with lower and upper case letters and digits (base64 or alphanumeric, not hexadecimal: e.g. a UUID, a digest),
      # random-looking (Shannon entropy of at least `URL_TOKEN_MIN_ENTROPY` bits per character), not a name made of words once URL-decoded
      # (e.g. `Product_Server_V4.4.x_for_Linux.pdf`, `ibm%2FOther%20software`),
      # e.g. the token in the path of a signed download URL received in the header `Location` of a redirect, before the code that
      # reads it can declare it. The host is not checked. Heuristic: a long name with mixed case and digits may look random,
      # a token in lower case only is not found.
      # @param url [String] URL, absolute or not, as written (e.g. in an HTTP header)
      # @return [Array<String>] Parts of the URL that look like tokens, as written
      def url_tokens(url)
        url_token_ranges(url).map { |range| url.byteslice(range) }
      end

      # @param obj [Object] Hash, Array, Struct, String, or other value
      # @return [Boolean] `true` if obj contains a secret: by key name, or declared value
      def contains_secret?(obj)
        !hidden_copy(obj).eql?(obj)
      end

      # Declare secret values: hidden wherever they appear (logs, results), also when escaped in JSON, Ruby or URL
      # @param values [Array<Object>] Secret values: only non-empty Strings are retained
      # @api public
      def add_secret_values(*values)
        forms = values.select { |v| v.is_a?(String) && !v.empty? }.map { |v| utf8(v) }.flat_map do |v|
          [v, (JSON.generate(v)[1..-2] rescue nil), v.inspect[1..-2], URI.encode_www_form_component(v)]
        end.compact
        return if forms.empty?
        @mutex.synchronize do
          same = @declared_values.equal?(@logged_values)
          @logged_values = @logged_values.add(forms)
          @declared_values = same ? @logged_values : @declared_values.add(forms)
        end
      end

      # Declare the secret values found by key name in a structure, also in a structure encoded in the query of a URL (see `add_encoded_secrets`)
      # @param obj [Object] Hash, Array or String, e.g. a transfer spec, the value of an option
      def add_secrets_in(obj)
        case obj
        when Array then obj.each { |i| add_secrets_in(i) }
        when Hash then obj.each { |k, v| secret?(k, v) ? add_secret_values(v) : add_secrets_in(v) }
        when String then add_encoded_secrets(obj)
        end
      end

      # Declare the secret values of a named value (e.g. an option): the whole value if the name denotes a secret,
      # else the secret values found by key name in it.
      # A boolean value given as text is not a secret, e.g. `no` for option `cache_tokens`, else it would be hidden everywhere.
      # @param name  [String, Symbol] Name, e.g. option name
      # @param value [Object]         Value
      def add_named_secrets(name, value)
        return add_secrets_in(value) unless secret?(name, '')
        add_secret_values(value) unless BOOLEAN_TEXTS.include?(value)
      end

      # Declare additional exact key names whose values are secrets
      # @param keys [Array<String, Symbol>] Key names
      def add_secret_keys(keys)
        @additional_keys.merge(keys.map(&:to_s))
      end

      # @return [String] Placeholder for hidden secrets, in ASCII when Unicode is not supported
      def hidden_marker
        # Required here, as `aspera/environment` requires `aspera/log`, which requires this file
        require_relative '../environment'
        Environment.char(HIDDEN_PASSWORD)
      end

      private

      # Text and secret values are compared in the same encoding: else `Regexp` raises an error, whose message has the secret values.
      # A secret may be in any encoding, e.g. a file in Latin-1, or any file with `LC_ALL=C`.
      # @param text [String]
      # @return [String] `text` itself if it is valid in UTF-8, else converted
      def utf8(text)
        return text if text.valid_encoding? && (text.encoding.eql?(Encoding::UTF_8) || text.ascii_only?)
        # Required here, see `hidden_marker`
        require_relative '../environment'
        Environment.to_utf8(text)
      end

      def initialize
        @log_secrets = false
        @additional_keys = Set.new
        # Values declared since the start of the process, hidden in logs
        @logged_values = DeclaredValues.new(forms: Set.new.freeze, long: nil, short: nil)
        # Those hidden in results: the same ones, unless set back
        @declared_values = @logged_values
        @mutex = Mutex.new
      end

      # Declare the secrets of a structure encoded in base64 JSON in the query of a URL, e.g. the passcode in the `context` of a Faspex 5 public link:
      # the secrets found by key name in the structure, and the encoded value (as in the URL, and URL-decoded), as it reveals them once decoded.
      # The rest of the URL is not hidden.
      # @param text [String] Text, e.g. URL
      def add_encoded_secrets(text)
        return unless text.include?('=') && text.valid_encoding?
        text.scan(REGEX_QUERY_ENCODED) do
          raw = Regexp.last_match(:value)
          encoded, structure = decode_query_structure(raw)
          next unless encoded_secret?(raw, structure)
          add_secrets_in(structure)
          add_secret_values(raw, encoded)
        end
      end

      # @param text [String] Text, valid in its encoding, ASCII compatible
      # @return [Array<Range>] Ranges of bytes of the values of secrets in text (see `hide_serialized_secrets`), sorted and merged
      def secret_ranges(text)
        ranges = []
        REGEX_SERIALIZED_PAIRS.each do |format, reg_ex|
          text.scan(reg_ex) do
            match = Regexp.last_match
            key = match[:key]
            key = (URI.decode_www_form_component(key).scrub rescue key) if format.eql?(:form)
            next unless secret?(key, match[:value]) || (format.eql?(:form) && FORM_CREDENTIALS.include?(key))
            ranges.push(Range.new(*match.byteoffset(:value), true))
          end
        end
        text.scan(REGEX_COOKIE_HEADER) do
          match = Regexp.last_match
          start = match.byteoffset(:value).first
          pairs = []
          match[:value].scan(REGEX_COOKIE_PAIR) { pairs.push(Regexp.last_match) }
          # `Set-Cookie`: the first one only, others are attributes
          pairs = pairs.first(1) unless match[:name].casecmp?('Cookie')
          pairs.each { |pair| ranges.push((start + pair.byteoffset(:begin).last)...(start + pair.byteoffset(0).last)) }
        end
        if text.include?('=')
          text.scan(REGEX_QUERY_ENCODED) do
            match = Regexp.last_match
            ranges.push(Range.new(*match.byteoffset(:value), true)) if encoded_secret?(match[:value])
          end
        end
        url_ranges(text).each do |url|
          url_token_ranges(text.byteslice(url)).each { |range| ranges.push((url.begin + range.begin)...(url.begin + range.end)) }
        end
        merge_ranges(ranges)
      end

      # Absolute URLs in a text: a scheme (letter, then letters, digits, `+`, `.`, `-`, up to `URL_SCHEME_MAX_LENGTH`, at the beginning of a word),
      # `://`, and the rest up to a delimiter (see `REGEX_URL_REST`).
      # Each `://` is found, then the scheme before it is read byte by byte, without a regular expression: linear in the size of the text.
      # @param text [String] Text, valid in its encoding, ASCII compatible
      # @return [Array<Range>] Ranges of bytes of the URLs in text, sorted
      def url_ranges(text)
        ranges = []
        separator = text.byteindex('://')
        return ranges if separator.nil?
        scanner = StringScanner.new(text)
        until separator.nil?
          start = separator
          start -= 1 while start.positive? && separator - start < URL_SCHEME_MAX_LENGTH && URL_SCHEME_BYTES.include?(text.getbyte(start - 1))
          # The scheme: starts a word, with a letter. Checked before the rest is read: a `://` not after a scheme costs at most
          # `URL_SCHEME_MAX_LENGTH` bytes, the rest of a URL is read once (e.g. `1://1://...` would read the rest again at each `://`)
          scheme = URL_SCHEME_FIRST_BYTES.include?(text.getbyte(start)) && !(start.positive? && URL_SCHEME_BYTES.include?(text.getbyte(start - 1)))
          scanner.pos = separator + 3
          # The rest: not empty
          if scheme && scanner.skip(REGEX_URL_REST)
            ranges.push(start...(scanner.pos))
            separator = scanner.pos
          else
            separator += 3
          end
          separator = text.byteindex('://', separator)
        end
        ranges
      end

      # @param url [String] URL (see `url_tokens`)
      # @return [Array<Range>] Ranges of bytes of the parts of url that look like tokens
      def url_token_ranges(url)
        path = url.sub(REGEX_URL_AUTHORITY, '')
        offset = url.bytesize - path.bytesize
        ranges = []
        path.scan(REGEX_URL_PART) do
          match = Regexp.last_match
          next unless url_token?(match[1])
          first, last = match.byteoffset(1)
          ranges.push((offset + first)...(offset + last))
        end
        ranges
      end

      # @param ranges [Array<Range>] Ranges with exclusive end
      # @return [Array<Range>] Sorted, overlapping ones merged
      def merge_ranges(ranges)
        ranges.sort_by { |r| [r.begin, r.end] }.each_with_object([]) do |range, merged|
          if !merged.empty? && range.begin < merged.last.end
            merged[-1] = merged.last.begin...[merged.last.end, range.end].max
          else
            merged.push(range)
          end
        end
      end

      # @param part [String] Path segment or query value of a URL
      # @return [Boolean] `true` if it looks like a token (see `url_tokens`)
      def url_token?(part)
        return false if part.length < URL_TOKEN_MIN_LENGTH || !(part.match?(/[a-z]/) && part.match?(/[A-Z]/) && part.match?(/\d/))
        counts = part.each_char.tally.values
        return false if counts.sum { |count| -count.fdiv(part.length) * Math.log2(count.fdiv(part.length)) } < URL_TOKEN_MIN_ENTROPY
        words = (URI.decode_www_form_component(part) rescue part)
        !words.valid_encoding? || !words.split(REGEX_NAME_SEPARATORS).all? { |word| REGEX_NAME_WORD.match?(word) }
      end

      # @param raw [String] Value of a query parameter of a URL, as in the URL
      # @return [Array(String, Object), nil] The value URL-decoded, and the structure it encodes in base64 JSON (standard or URL-safe), or `nil`
      def decode_query_structure(raw)
        # `+` kept: it is one of base64, also when not URL-encoded
        encoded = URI.decode_uri_component(raw)
        [encoded, JSON.parse(encoded.tr('-_', '+/').unpack1('m'))]
      rescue StandardError
        # Not a structure encoded in base64 JSON (e.g. `?context=packages`)
        nil
      end

      # @param raw       [String] Value of a query parameter of a URL, as in the URL
      # @param structure [Object] Structure it encodes, if already decoded (see `decode_query_structure`)
      # @return [Boolean] `true` if the value is a structure (Hash or Array) encoded in base64 JSON that contains a secret, by key name or declared value
      def encoded_secret?(raw, structure = decode_query_structure(raw)&.last)
        (structure.is_a?(Hash) || structure.is_a?(Array)) && contains_secret?(structure)
      end

      # @param keyword [String] Key name, in lower case
      # @return [Boolean] `true` if the key is not a secret, though its name contains one that denotes a secret (e.g. `token_type`)
      def false_positive?(keyword)
        KEY_FALSE_POSITIVES.any? { |f| f.match?(keyword) }
      end

      # @param text        [String]        Text
      # @param reg_ex_list [Array<Regexp>] Several of `REGEX_LOG_REPLACES`
      # @return [String] Text with the values matched by each regex replaced by placeholder, see `hide_pattern`
      def hide_patterns(text, reg_ex_list)
        marker = hidden_marker
        reg_ex_list.reduce(text) { |current, reg_ex| hide_pattern(current, reg_ex, marker) }
      end

      # @param text   [String] Text
      # @param reg_ex [Regexp, Array<Regexp>] One of `REGEX_LOG_REPLACES`: for a value without quotes, the regex of the key, and the one of the value
      # @param marker [String] Placeholder
      # @return [String] Text with the values matched by reg_ex replaced by placeholder, but the values of keys that are not secrets (as `secret?`)
      def hide_pattern(text, reg_ex, marker)
        reg_ex, value_reg_ex = *reg_ex
        result = String.new(encoding: text.encoding)
        # In bytes of text: end of the part already in the result, and start of the part to search
        copied = position = 0
        while text.byteindex(reg_ex, position)
          match = Regexp.last_match
          position = match.byteoffset(0).last
          next if match[:begin].nil?
          # Not a secret: its value, if without quotes, may contain others, e.g. `&token=` after `access_key=` for "logged data"
          next if match.names.include?('key') && false_positive_key?(match)
          value_start = match.byteoffset(:begin).last
          unless value_reg_ex.nil?
            text.byteindex(value_reg_ex, position)
            match = Regexp.last_match
            position = match.byteoffset(0).last
            next if match[:end].nil?
          end
          result << text.byteslice(copied...value_start) << marker << match[:end]
          copied = position
        end
        result << text.byteslice(copied..)
      end

      # @param match [MatchData] Match of a regex of `REGEX_LOG_REPLACES` with a named capture :key
      # @return [Boolean] `true` if the key is not a secret (see `secret?`). Its name ends with the capture, and starts after the last character that
      #   cannot be in a name, e.g. `access_key` for `_key` in `data: access_key: v`, `token_type` for ` {token_type` in `text: {token_type: "v"}`
      def false_positive_key?(match)
        key = match[:key]
        inside = key.rindex(REGEX_NOT_IN_KEY)
        keyword =
          if inside.nil?
            # Only the text before the key is read, up to the start of the name: there may be many keys in a long text
            first, last = match.byteoffset(:key)
            before = match.string.byterindex(REGEX_NOT_IN_KEY, first)
            match.string.byteslice((before.nil? ? 0 : before + 1)...last)
          else
            key[(inside + 1)..]
          end
        !@additional_keys.include?(keyword) && false_positive?(keyword.downcase)
      end

      # @param value         [String]  Input string
      # @param marker        [String]  Placeholder
      # @param short_in_text [Boolean] `true`: also hide short values as a word
      # @param log           [Boolean] `true`: all the values declared since the start of the process
      # @return [String] value with declared secret values replaced by placeholder
      def hide_values_in_string(value, marker, short_in_text: false, log: false)
        value = utf8(value)
        declared = log ? @logged_values : @declared_values
        return marker if declared.forms.include?(value)
        # Long values first, as they may contain short ones
        value = value.gsub(declared.long, marker) unless declared.long.nil?
        value = value.gsub(declared.short, marker) unless declared.short.nil? || !short_in_text
        value
      end
    end
  end
end
