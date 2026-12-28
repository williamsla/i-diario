# frozen_string_literal: true

require 'spec_helper'
require 'rack'
require 'rack/method_override'
require 'stringio'

load File.expand_path('../../../config/initializers/rack_query_parser.rb', __FILE__)

RSpec.describe 'Rack query parser limits' do
  it 'aceita formulários com mais de 4096 parâmetros' do
    qs = (1..5000).map { |i| "field#{i}=1" }.join('&')

    expect {
      Rack::Utils.default_query_parser.parse_nested_query(qs)
    }.not_to raise_error
  end

  it 'converte POST com _method=put mesmo acima do limite padrão do Rack' do
    qs = "_method=put&#{(1..5000).map { |i| "field#{i}=1" }.join('&')}"
    env = {
      'REQUEST_METHOD' => 'POST',
      'CONTENT_TYPE' => 'application/x-www-form-urlencoded',
      'CONTENT_LENGTH' => qs.bytesize.to_s,
      'rack.input' => StringIO.new(qs),
      'rack.errors' => StringIO.new
    }
    app = ->(e) { [200, {}, [e['REQUEST_METHOD']]] }

    _status, _headers, body = Rack::MethodOverride.new(app).call(env)

    expect(body.first).to eq('PUT')
  end
end
