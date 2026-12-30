require 'spec_helper'

RSpec.describe IeducarApi::StudentAverages, type: :service do
  let(:url) { 'https://ieducar.test' }
  let(:access_key) { 'access-key' }
  let(:secret_key) { 'secret-key' }
  let(:unity_id) { 1 }
  let(:score_body) { '{"data":{"stage":2,"score":"7.5"}}' }

  subject do
    described_class.new(
      url: url,
      access_key: access_key,
      secret_key: secret_key,
      unity_id: unity_id
    )
  end

  around do |example|
    original_cache = Rails.cache
    begin
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      described_class.reset_throttle!
      example.run
    ensure
      Rails.cache = original_cache
      described_class.reset_throttle!
    end
  end

  let(:info_logs) { [] }
  let(:warn_logs) { [] }
  let(:error_logs) { [] }

  before do
    allow(subject).to receive(:sleep)
    allow(Rails.logger).to receive(:info) { |message| info_logs << message }
    allow(Rails.logger).to receive(:warn) { |message| warn_logs << message }
    allow(Rails.logger).to receive(:error) { |message| error_logs << message }
    allow(Sidekiq.logger).to receive(:info)
  end

  describe '#fetch' do
    it 'returns the parsed score' do
      expect(RestClient::Request).to receive(:execute).once.and_return(score_body)

      result = subject.fetch(registration_id: 19_664, discipline_id: 3, stage: 2)

      expect(result.dig('data', 'score')).to eq('7.5')
    end

    it 'sends the keys to the API and keeps them out of the log' do
      expect(RestClient::Request).to receive(:execute).with(
        hash_including(url: include("access_key=#{access_key}", "secret_key=#{secret_key}"))
      ).and_return(score_body)

      subject.fetch(registration_id: 1, discipline_id: 2, stage: 1)

      expect(info_logs.join).to include('registration_id=1')
      expect(info_logs.join).not_to include(access_key)
      expect(info_logs.join).not_to include(secret_key)
    end

    it 'reuses the cached response for the same registration, discipline and stage' do
      expect(RestClient::Request).to receive(:execute).once.and_return(score_body)

      2.times { subject.fetch(registration_id: 1, discipline_id: 2, stage: 1) }
    end

    it 'retries when the API returns 429 and then succeeds' do
      limited = RestClient::TooManyRequests.new(rate_limit_response(retry_after: '1'))

      expect(RestClient::Request).to receive(:execute).ordered.and_raise(limited)
      expect(RestClient::Request).to receive(:execute).ordered.and_return(score_body)

      result = subject.fetch(registration_id: 1, discipline_id: 2, stage: 2)

      expect(result.dig('data', 'score')).to eq('7.5')
      expect(warn_logs.join).to include('HTTP 429')
    end

    it 'raises a clear error after repeated 429 responses' do
      limited = RestClient::TooManyRequests.new(rate_limit_response)
      allow(RestClient::Request).to receive(:execute).and_raise(limited)

      expect {
        subject.fetch(registration_id: 1, discipline_id: 2, stage: 2)
      }.to raise_error(
        IeducarApi::Base::ApiError,
        'A API do i-Educar limitou o número de consultas de nota (HTTP 429). Aguarde alguns instantes e tente novamente.'
      )

      logged_error = error_logs.join
      expect(logged_error).to include('HTTP: 429')
      expect(logged_error).not_to include(access_key)
      expect(logged_error).not_to include(secret_key)
    end

    it 'loads every stage of a discipline in one request' do
      body = '{"data":[{"discipline_id":3,"stages":[{"stage":1,"score":"9.5"},{"stage":2,"score":"8.0"}]}]}'
      expect(RestClient::Request).to receive(:execute).once.with(
        hash_including(url: include('/api/student-scores', 'registration_id=19'))
      ).and_return(body)

      result = subject.fetch_by_discipline(registration_id: 19, discipline_id: 3)

      expect(result).to eq([
        { 'stage' => 1, 'score' => '9.5' },
        { 'stage' => 2, 'score' => '8.0' }
      ])
    end

    it 'reuses the registration response for the next discipline' do
      body = '{"data":[{"discipline_id":3,"stages":[{"stage":1,"score":"9.5"}]},{"discipline_id":4,"stages":[{"stage":1,"score":"8.0"}]}]}'
      expect(RestClient::Request).to receive(:execute).once.and_return(body)

      expect(subject.fetch_by_discipline(registration_id: 19, discipline_id: 3)).to eq([
        { 'stage' => 1, 'score' => '9.5' }
      ])
      expect(subject.fetch_by_discipline(registration_id: 19, discipline_id: 4)).to eq([
        { 'stage' => 1, 'score' => '8.0' }
      ])
    end

    it 'falls back to one discipline when the API still requires discipline_id' do
      rejected = RestClient::UnprocessableEntity.new(unprocessable_response)
      body = '{"data":[{"stage":1,"score":"9.5"},{"stage":2,"score":"8.0"}]}'
      expect(RestClient::Request).to receive(:execute).ordered.and_raise(rejected)
      expect(RestClient::Request).to receive(:execute).ordered.with(
        hash_including(url: include('discipline_id=3'))
      ).and_return(body)

      result = subject.fetch_by_discipline(registration_id: 19, discipline_id: 3)

      expect(result).to eq([
        { 'stage' => 1, 'score' => '9.5' },
        { 'stage' => 2, 'score' => '8.0' }
      ])
    end

    it 'sends the classroom so a registration without active enrollment still returns the score' do
      body = '{"data":[{"discipline_id":3,"stages":[{"stage":1,"score":"9.5"}]}]}'
      expect(RestClient::Request).to receive(:execute).once.with(
        hash_including(url: include('/api/student-scores', 'school_class_id=44'))
      ).and_return(body)

      subject.fetch_by_discipline(registration_id: 19, discipline_id: 3, school_class_id: 44)
    end

    it 'keeps the shared next slot at least one second ahead' do
      expect(RestClient::Request).to receive(:execute).once.and_return(score_body)

      subject.fetch(registration_id: 1, discipline_id: 2, stage: 1)

      next_at = Rails.cache.read(['ieducar-student-scores-throttle', url, 'next_request_at'])
      expect(next_at).to be > Time.current.to_f
      expect(described_class::BASE_INTERVAL).to be >= 1.0
    end

    it 'does not repeat a 500 for the same registration and discipline' do
      failed = RestClient::InternalServerError.new(server_error_response)
      expect(RestClient::Request).to receive(:execute).once.and_raise(failed)

      expect {
        subject.fetch_by_discipline(registration_id: 19, discipline_id: 3)
      }.to raise_error(IeducarApi::Base::ApiError, /HTTP 500/)

      expect {
        subject.fetch_by_discipline(registration_id: 19, discipline_id: 3)
      }.to raise_error(IeducarApi::Base::ApiError, /HTTP 500/)
    end

    it 'requires registration, discipline and stage' do
      expect { subject.fetch(discipline_id: 2, stage: 1) }.to raise_error(IeducarApi::Base::ApiError, /registration_id/)
      expect { subject.fetch(registration_id: 1, stage: 1) }.to raise_error(IeducarApi::Base::ApiError, /discipline_id/)
      expect { subject.fetch(registration_id: 1, discipline_id: 2) }.to raise_error(IeducarApi::Base::ApiError, /stage/)
    end
  end

  def rate_limit_response(retry_after: nil)
    headers = {}
    headers[:retry_after] = retry_after if retry_after

    Struct.new(:code, :headers, :body).new(429, headers, '429 Too Many Requests')
  end

  def server_error_response
    Struct.new(:code, :headers, :body).new(500, {}, '500 Internal Server Error')
  end

  def unprocessable_response
    Struct.new(:code, :headers, :body).new(422, {}, '422 Unprocessable Entity')
  end
end
