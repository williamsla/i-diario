require 'spec_helper'

RSpec.describe IeducarApi::StudentDisciplineSituations, type: :service do
  let(:url) { 'https://ieducar.test' }
  let(:access_key) { 'access-key' }
  let(:secret_key) { 'secret-key' }

  subject do
    described_class.new(
      url: url,
      access_key: access_key,
      secret_key: secret_key,
      unity_id: 1
    )
  end

  around do |example|
    original_cache = Rails.cache
    begin
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original_cache
    end
  end

  it 'busca as situações da turma e da disciplina' do
    body = '{"data":[{"registration_id":99,"situation":"Aprovado"}]}'
    expect(RestClient::Request).to receive(:execute).once.with(
      hash_including(url: include(
        '/api/student-discipline-situations',
        "access_key=#{access_key}",
        'school_class_id=10',
        'discipline_id=3'
      ))
    ).and_return(body)

    result = subject.fetch(school_class_id: 10, discipline_id: 3)

    expect(result.dig('data', 0, 'situation')).to eq('Aprovado')
  end

  it 'reaproveita a resposta em cache' do
    expect(RestClient::Request).to receive(:execute).once.and_return('{"data":[]}')

    2.times { subject.fetch(school_class_id: 10, discipline_id: 3) }
  end

  it 'exige turma e disciplina' do
    expect { subject.fetch(discipline_id: 3) }.to raise_error(IeducarApi::Base::ApiError, /turma/)
    expect { subject.fetch(school_class_id: 10) }.to raise_error(IeducarApi::Base::ApiError, /disciplina/)
  end
end
