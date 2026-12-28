# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../reference'
require_relative 'base'
begin
  require 'aws-sdk-secretsmanager'
rescue LoadError
  raise Aspera::Secret::Error, 'type aws requires gem aws-sdk-secretsmanager: gem install aws-sdk-secretsmanager'
end

module Aspera
  module Secret
    module Store
      # Read secrets of AWS Secrets Manager, using the AWS SDK for Ruby. Read only.
      #
      # Authentication is the default credential chain of the SDK: environment, profile, SSO, IAM role.
      # The label of a secret is its name, its ARN is also accepted.
      # Reference: `secret://<store>/<name or ARN>[?<options>][#<field>]`, options `version_id` and `version_stage`.
      # A secret whose value is a JSON object has fields (`password` by default).
      # Another text is the value itself, read without field or with field `password`.
      # Binary values are not supported.
      class Aws < Base
        PARAMETERS = %i[region profile endpoint].freeze
        REFERENCE_OPTIONS = %w[version_id version_stage].freeze
        READ_ONLY = 'type aws is read only'
        # Maximum of one page of ListSecrets
        PAGE_SIZE = 100
        private_constant :READ_ONLY, :PAGE_SIZE

        class << self
          # Errors of the SDK: short reason
          def error_reason(error)
            case error
            when ::Aws::Errors::MissingRegionError then 'AWS: no region: set parameter region, or variable AWS_REGION'
            when ::Aws::Errors::MissingCredentialsError then 'AWS: no credentials found'
            when ::Aws::Errors::NoSuchProfileError then "AWS: #{error.message}"
            when ::Aws::Errors::InvalidSSOToken, ::Aws::Errors::InvalidSSOCredentials then 'AWS: SSO session missing or expired: aws sso login'
            when ::Aws::Errors::ServiceError then service_reason(error)
            when ::Seahorse::Client::NetworkingError then "AWS: cannot connect: #{error.message}"
            end
          end

          private

          # @param error [Aws::Errors::ServiceError] Error returned by a service
          # @return [String] Reason from the error code, with the message for codes without a specific text
          def service_reason(error)
            case error.code
            when 'AccessDeniedException', 'AccessDenied' then 'AWS: access denied'
            when 'ExpiredTokenException', 'ExpiredToken' then 'AWS: credentials expired'
            when 'UnrecognizedClientException', 'InvalidClientTokenId', 'InvalidSignatureException', 'SignatureDoesNotMatch' then 'AWS: credentials refused'
            when 'DecryptionFailure' then 'AWS: cannot decrypt the secret (KMS key)'
            else "AWS: #{error.code}: #{error.message}"
            end
          end
        end

        # @param region   [String, nil] Region, default: the one of the SDK (`AWS_REGION`, profile)
        # @param profile  [String, nil] Profile of the AWS configuration files
        # @param endpoint [String, nil] URL of the service, e.g. a VPC endpoint
        def initialize(region: nil, profile: nil, endpoint: nil)
          super()
          params = {region: region, profile: profile, endpoint: endpoint}.compact
          params.each { |name, value| Aspera.assert(value.is_a?(String) && !value.empty?, type: ParameterError) { "aws #{name}: expecting a String" } }
          assert_secure_url(endpoint, 'aws endpoint') unless endpoint.nil?
          @profile = profile
          begin
            # The SDK ignores an unknown profile, and then uses other credentials: this raises for an unknown profile
            ::Aws.shared_config.credentials(profile: profile) unless profile.nil?
            @client = ::Aws::SecretsManager::Client.new(**params)
          rescue ::Aws::Errors::NoSuchProfileError, ArgumentError => e
            raise ParameterError, self.class.error_reason(e) || "aws: #{e.message}"
          end
        end

        def info
          {
            region:   @client.config.region,
            profile:  @profile,
            endpoint: @client.config.endpoint.to_s
          }.compact
        end

        def all
          list_secrets.map { |item| entry(item.name, item.arn) }
        end

        def ids
          list_secrets.map { |item| {id: item.arn, label: item.name} }
        end

        def read_only? = true

        def set(_options)
          raise Error, READ_ONLY
        end

        def delete(label:, id: nil)
          raise Error, READ_ONLY
        end

        def write_reference(_ref, _fields)
          raise Error, READ_ONLY
        end

        def get(label:, id: nil, exception: true)
          secret = read(id || label)
          if secret.nil?
            raise NotFound, "Secret '#{label}' not found" if exception
            return
          end
          raise Error, "secret #{label} has a binary value: not supported" if secret.secret_string.nil?
          entry(label, secret.arn, secret)
        end

        # The path is the name or ARN of the secret
        def read_reference(ref)
          secret = read!(ref)
          raise Error, 'secret has a binary value: not supported' if secret.secret_string.nil?
          data = json_object(secret.secret_string)
          value =
            if data
              field_value(data, ref, default: DEFAULT_FIELD)
            else
              raise NotFound, "no field: #{ref.field} (the secret is a plain text)" unless ref.field.nil? || ref.field.eql?(DEFAULT_FIELD)
              secret.secret_string
            end
          {value: value, version: secret.version_id, updated_time: secret.created_date}
        end

        # A plain text has the field `password`, a binary value has none
        def read_fields(ref)
          secret = read!(ref)
          text = secret.secret_string
          fields =
            if text.nil?
              []
            else
              data = json_object(text)
              data ? field_names(data) : [DEFAULT_FIELD]
            end
          {fields: fields, version: secret.version_id, updated_time: secret.created_date}
        end

        # Names of secrets may contain `/`: the parts before are listed as folders
        def list_folder(path, options = {})
          check_list_options(options)
          folder = path.delete_suffix('/')
          prefix = folder.empty? ? '' : "#{folder}/"
          list_secrets(prefix).filter_map do |item|
            next unless item.name.start_with?(prefix)
            rest = item.name.delete_prefix(prefix)
            # A `/` at the beginning is part of the name of the first folder
            slash = rest.index('/', 1)
            slash.nil? ? {name: rest, folder: false} : {name: rest[0...slash], folder: true}
          end.uniq.sort_by { |item| [item[:name], item[:folder] ? 1 : 0] }
        end

        private

        # A listing has no version: no option
        def check_list_options(options)
          raise Error, "unsupported options: #{options.keys.join(', ')}" unless options.empty?
        end

        # @param prefix [String] Beginning of names, empty for all
        # @return [Array] All secrets, of all pages, without their values
        def list_secrets(prefix = '')
          params = {max_results: PAGE_SIZE}
          params[:filters] = [{key: 'name', values: [prefix]}] unless prefix.empty?
          @client.list_secrets(params).each_page.flat_map(&:secret_list)
        end

        # @param secret_id [String] Name or ARN
        # @return [Aws::SecretsManager::Types::GetSecretValueResponse, nil] Secret with its value, `nil` if not found
        def read(secret_id, **options)
          @client.get_secret_value(secret_id: secret_id, **options)
        rescue ::Aws::SecretsManager::Errors::ResourceNotFoundException
          nil
        end

        # @return Secret of a reference, with its value
        # @raise [NotFound] No secret, or no such version
        def read!(ref)
          secret = read(ref.path, **ref.options.transform_keys(&:to_sym))
          raise NotFound, "no secret#{' or version' unless ref.options.empty?}: #{ref.path}" if secret.nil?
          secret
        end

        # @param secret [Object, nil] Secret with its value, read if `nil`
        # @return [Hash] Secret as in other stores: all fields of a JSON object, or the text as `password`. No field for a binary value
        def entry(label, arn, secret = nil)
          secret ||= read(arn)
          text = secret&.secret_string
          data = text && (json_object(text) || {DEFAULT_FIELD => text})
          fields = (data ? field_names(data) : []).to_h { |name| [name.to_sym, data[name].to_s] }
          fields.merge(label: label, id: arn)
        end
      end
    end
  end
end
