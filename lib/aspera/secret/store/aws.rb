# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../rest/parameters'
require_relative '../reference'
require_relative 'base'
require_relative 'read_only'
require_relative 'text_secrets'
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
      # Fields: see `TextSecrets`. Binary values are not supported.
      class Aws < Base
        include ReadOnly
        include TextSecrets

        PARAMETERS = %i[region profile endpoint].freeze
        REFERENCE_OPTIONS = %w[version_id version_stage].freeze
        READ_ONLY = 'type aws is read only: change secrets with the tools of AWS, e.g. aws secretsmanager put-secret-value'
        # Maximum of one page of ListSecrets
        PAGE_SIZE = 100
        private_constant :PAGE_SIZE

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
          params.each { |name, value| text_parameter("aws #{name}", value) }
          params[:endpoint] = server_url('aws endpoint', endpoint) unless endpoint.nil?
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

        def ids
          list_secrets.map { |item| {id: item.arn, label: item.name} }
        end

        # @param id [String, nil] ARN of the secret, instead of its name
        def get(label:, id: nil, exception: true)
          super(label: id || label, exception: exception)&.merge(label: label)
        end

        # Names of secrets may contain `/`: the parts before are listed as folders
        def list_folder(path, options = {})
          check_options(options, LIST_OPTIONS)
          folder_entries(list_secrets(folder_prefix(path)).map(&:name), path)
        end

        private

        # @param prefix [String] Beginning of names, empty for all
        # @return [Array] All secrets, of all pages, without their values
        def list_secrets(prefix = '')
          params = {max_results: PAGE_SIZE}
          params[:filters] = [{key: 'name', values: [prefix]}] unless prefix.empty?
          call(:list_secrets, params).each_page.flat_map(&:secret_list)
        end

        # See `TextSecrets`
        # @param path    [String]              Name or ARN
        # @param options [Hash<String,String>] `version_id`, `version_stage`
        def read_secret(path, options = {})
          secret = call(:get_secret_value, {secret_id: path, **options.transform_keys(&:to_sym)})
          {value: secret.secret_string, version: secret.version_id, updated_time: secret.created_date, id: secret.arn}
        rescue ::Aws::SecretsManager::Errors::ResourceNotFoundException
          raise NotFound, "no secret#{' or version' unless options.empty?}: #{path}"
        rescue ::Aws::SecretsManager::Errors::AccessDeniedException, ::Aws::SecretsManager::Errors::DecryptionFailure => e
          raise Unreadable, self.class.error_reason(e)
        end

        # @param operation [Symbol] Operation of the service
        # @param params    [Hash]   Its parameters
        # @return [Seahorse::Client::Response]
        def call(operation, params)
          # As for any request of the library: the application checks where secrets go
          Rest::Parameters.instance.egress_cb&.call(url: @client.config.endpoint.to_s, body: params)
          @client.public_send(operation, params)
        end
      end
    end
  end
end
