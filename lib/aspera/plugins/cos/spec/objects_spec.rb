# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands of the plugin `cos` on the objects of a bucket, with the test kit (no network: the S3 API and the IAM service are answered by the spec).

require 'aspera/cli/test_kit'
require 'base64'
require 'digest'
require 'securerandom'
require 'xmlsimple'

RSpec.describe('Plugin cos, objects') do
  include Aspera::Cli::TestKit

  # Plugin of the gem: not in a plugin folder (the folder of the bundle would register the plugins of the gem as plugins of a folder, of level low)
  def plugin_folders = []

  let(:endpoint) { 'https://s3.example.com' }
  let(:api_key) { SecureRandom.alphanumeric(40) }
  let(:iam_token) { SecureRandom.alphanumeric(60) }
  let(:crn) { 'crn:v1:bluemix:public:cloud-object-storage:global:a/0000:0000::' }

  # Commands of the plugin on bucket `bkt`
  def cos(*args) = ascli('cos', *args, "--endpoint=#{endpoint}", "--apikey=#{api_key}", "--crn=#{crn}", '--bucket=bkt')

  # @return [Boolean] Request of the token of the IAM service
  def iam?(request) = request.url.start_with?('https://iam.cloud.ibm.com/identity/token')

  # @return [Hash] Answer of the IAM service
  def iam_answer = {'access_token' => iam_token, 'token_type' => 'Bearer', 'expires_in' => 3600}

  # @return [Boolean] Request on the S3 endpoint
  def s3?(request, operation, path) = request.operation.eql?(operation) && (request.path.empty? ? '/' : request.path).eql?(path)

  def listing(contents: [], prefixes: [], token: nil)
    xml = +'<?xml version="1.0" encoding="UTF-8"?><ListBucketResult><Name>bkt</Name>'
    xml << "<IsTruncated>#{token.nil? ? 'false' : 'true'}</IsTruncated>"
    xml << "<NextContinuationToken>#{token}</NextContinuationToken>" unless token.nil?
    contents.each do |key, size|
      xml << "<Contents><Key>#{key}</Key><LastModified>2026-01-02T03:04:05.000Z</LastModified><ETag>\"e\"</ETag><Size>#{size}</Size></Contents>"
    end
    prefixes.each { |p| xml << "<CommonPrefixes><Prefix>#{p}</Prefix></CommonPrefixes>" }
    xml << '</ListBucketResult>'
  end

  def s3_error(code, message) = http_response("<?xml version=\"1.0\"?><Error><Code>#{code}</Code><Message>#{message}</Message><RequestId>r1</RequestId></Error>", status: 404)

  def object_requests = http_requests.reject { |r| iam?(r) }

  it 'gets a token of the API key, sent as bearer with the instance id' do
    http_answers do |request|
      if iam?(request) then iam_answer
      elsif s3?(request, 'GET', '/')
        '<?xml version="1.0"?><ListAllMyBucketsResult><Buckets><Bucket><Name>b1</Name><CreationDate>2026-01-01T00:00:00.000Z</CreationDate></Bucket>' \
          '<Bucket><Name>b2</Name><CreationDate>2026-01-02T00:00:00.000Z</CreationDate></Bucket></Buckets></ListAllMyBucketsResult>'
      end
    end
    expect(cos('bucket', 'list').data.map { |b| b['Name'] }).to(eq(%w[b1 b2]))
    token_call, list_call = http_requests
    expect(URI.decode_www_form(token_call.body).to_h).to(include('apikey' => api_key, 'grant_type' => 'urn:ibm:params:oauth:grant-type:apikey'))
    expect(list_call.headers).to(include('authorization' => "Bearer #{iam_token}", 'ibm-service-instance-id' => crn))
  end

  describe 'ls' do
    it 'lists the pages of a prefix, folders and files' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt')
          if request.query['continuation-token'].nil?
            listing(contents: [['dir/', 0], ['dir/a b.txt', 5]], prefixes: ['dir/sub/'], token: 'tok1')
          else
            listing(contents: [['dir/z.txt', 7]])
          end
        end
      end
      rows = cos('ls', '/dir/').data
      expect(rows.map { |r| r.slice('name', 'type', 'size') }).to(eq([
        {'name' => 'dir/sub/', 'type' => 'folder', 'size' => nil},
        {'name' => 'dir/a b.txt', 'type' => 'file', 'size' => 5},
        {'name' => 'dir/z.txt', 'type' => 'file', 'size' => 7}
      ]))
      first, second = object_requests
      expect(first.query).to(include('list-type' => '2', 'prefix' => 'dir/', 'delimiter' => '/'))
      expect(second.query).to(include('continuation-token' => 'tok1'))
    end

    it 'lists all the objects under a prefix with query recursive, up to max' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt') then listing(contents: [['a', 1], ['b', 2], ['c', 3]])
        end
      end
      rows = cos('ls', '--query=@json:{"recursive":true,"max":2}').data
      expect(rows.map { |r| r['name'] }).to(eq(%w[a b]))
      expect(object_requests.first.query).not_to(include('delimiter'))
    end

    it 'gives an empty list for an empty folder, also without the final /' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt') then listing(contents: [['empty/', 0]])
        end
      end
      expect(cos('ls', 'empty').data).to(eq([]))
      expect(cos('ls', 'empty/').data).to(eq([]))
    end

    it 'shows the object when no key is under the path' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt') then listing
        elsif s3?(request, 'HEAD', '/bkt/a.txt') then http_response(nil, headers: {'ETag' => '"abc"'})
        end
      end
      expect(cos('ls', 'a.txt').data).to(include('name' => 'a.txt', 'etag' => '"abc"'))
    end
  end

  describe 'objects' do
    it 'shows an object from its headers' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'HEAD', '/bkt/dir/a%20b.txt')
          http_response(nil, headers: {'Content-Length' => '5', 'Content-Type' => 'text/plain', 'ETag' => '"abc"', 'x-amz-meta-owner' => 'me'})
        end
      end
      expect(cos('show', 'dir/a b.txt').data).to(include('name' => 'dir/a b.txt', 'type' => 'file', 'etag' => '"abc"', 'x-amz-meta-owner' => 'me'))
    end

    it 'shows the contents of an object' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt/hello.txt') then http_response('hello', headers: {'Content-Type' => 'text/plain'})
        end
      end
      expect(cos('cat', '/hello.txt').data).to(eq('hello'))
    end

    it 'creates a file and a folder' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif request.operation.eql?('PUT') then http_response('')
        end
      end
      cos('mkfile', '/dir/f.txt', 'some text')
      cos('mkdir', 'dir/new')
      file, folder = object_requests.select { |r| r.operation.eql?('PUT') }
      expect([file.path, file.body]).to(eq(['/bkt/dir/f.txt', 'some text']))
      expect([folder.path, folder.body.to_s]).to(eq(['/bkt/dir/new/', '']))
    end

    it 'renames an object: copy, then delete' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif request.operation.eql?('PUT') || request.operation.eql?('DELETE') then http_response('')
        end
      end
      cos('rename', 'a b.txt', 'c.txt')
      copy, delete = object_requests
      expect([copy.operation, copy.path, copy.headers['x-amz-copy-source']]).to(eq(['PUT', '/bkt/c.txt', '/bkt/a%20b.txt']))
      expect([delete.operation, delete.path]).to(eq(['DELETE', '/bkt/a%20b.txt']))
    end

    it 'refuses to rename an object to itself: it would be deleted after the copy' do
      http_answers { |request| iam?(request) ? iam_answer : http_response('') }
      expect { cos('rename', 'a.txt', '/a.txt') }.to(raise_error(Aspera::Cli::BadArgument, /are the same/))
      expect(object_requests).to(be_empty)
    end

    it 'deletes keys' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif request.operation.eql?('HEAD') then http_response(nil, headers: {'Content-Length' => '1'})
        elsif request.operation.eql?('DELETE') then http_response('', status: 204)
        end
      end
      expect(cos('delete', 'k1', '/k2').data.map { |r| r['result'] }).to(eq(%w[deleted deleted]))
      expect(object_requests.map(&:operation)).to(eq(%w[HEAD DELETE HEAD DELETE]))
    end
  end

  describe 'missing objects' do
    before do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt') then listing
        elsif request.operation.eql?('HEAD') then http_response(nil, status: 404)
        end
      end
    end

    it 'fails to delete a key' do
      expect { cos('delete', 'nothing') }.to(raise_error(Aspera::Rest::CallError, /404/))
      expect(object_requests.map(&:operation)).to(eq(['HEAD']))
    end

    it 'fails to delete a prefix' do
      expect { cos('delete', 'nothing/', '--recursive=yes') }.to(raise_error(Aspera::Cli::BadIdentifier, /not found/))
    end

    it 'fails to rename a prefix' do
      expect { cos('rename', 'nothing/', 'other/', '--recursive=yes') }.to(raise_error(Aspera::Cli::BadIdentifier, /not found/))
    end
  end

  describe 'delete of a prefix' do
    it 'is refused if not empty, without option recursive' do
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt') then listing(contents: [['dir/', 0], ['dir/a', 1]])
        end
      end
      expect { cos('delete', 'dir/') }.to(raise_error(Aspera::Cli::BadArgument, /not empty/))
      expect(object_requests.map(&:operation)).to(eq(['GET']))
    end

    it 'deletes by batches of 1000 keys with option recursive, with the digest of each body' do
      keys = (1..1500).map { |i| "dir/k#{i}" }
      http_answers do |request|
        if iam?(request) then iam_answer
        elsif s3?(request, 'GET', '/bkt')
          # a page of 1000 keys, then the rest
          request.query['continuation-token'].nil? ? listing(contents: keys.first(1000).map { |k| [k, 1] }, token: 't') : listing(contents: keys.last(500).map { |k| [k, 1] })
        elsif s3?(request, 'POST', '/bkt') then '<?xml version="1.0"?><DeleteResult></DeleteResult>'
        end
      end
      expect(cos('delete', 'dir/', '--recursive=yes').data.first['result']).to(eq('deleted (1500 objects)'))
      posts = object_requests.select { |r| r.operation.eql?('POST') }
      expect(posts.length).to(eq(2))
      posts.each do |post|
        expect(post.query).to(include('delete'))
        expect(post.headers['content-md5']).to(eq(Base64.strict_encode64(Digest::MD5.digest(post.body))))
      end
      expect(posts.first.body).to(include('<Quiet>true</Quiet>', '<Key>dir/k1</Key>'))
      expect(XmlSimple.xml_in(posts.first.body, 'ForceArray' => ['Object'])['Object'].length).to(eq(1000))
    end
  end

  it 'shows the code and message of an S3 error' do
    http_answers do |request|
      if iam?(request) then iam_answer
      elsif s3?(request, 'GET', '/bkt/missing') then s3_error('NoSuchKey', 'The specified key does not exist.')
      end
    end
    expect { cos('cat', 'missing') }.to(raise_error(Aspera::Rest::CallError, /The specified key does not exist\. \(NoSuchKey\)/))
  end
end
