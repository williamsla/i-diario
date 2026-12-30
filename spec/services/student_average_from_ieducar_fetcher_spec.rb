require 'rails_helper'

RSpec.describe StudentAverageFromIeducarFetcher, type: :service do
  let(:configuration) { double(:configuration, present?: true, to_api: {}) }
  let(:fetcher) { described_class.new(configuration) }
  let(:api) { instance_double(IeducarApi::StudentAverages) }
  let(:enrollment) { double(:enrollment, api_code: '99') }

  before do
    allow(Student).to receive(:find).with(1).and_return(double(:student, id: 1, api_code: '10'))
    allow(Classroom).to receive(:find).with(2).and_return(double(:classroom, id: 2, api_code: '20'))
    allow(Discipline).to receive(:find).with(3).and_return(double(:discipline, api_code: '30'))
    allow(StudentClassroomEnrollments).to receive(:for_student).with(1, 2).and_return([enrollment])
    allow(IeducarApi::StudentAverages).to receive(:new).and_return(api)
    allow(api).to receive(:fetch_by_discipline).and_return(nil)
    allow(fetcher).to receive(:logger).and_return(Logger.new('/dev/null'))
    ReportQueryCache.clear!
  end

  it 'uses the score when the single object belongs to the requested stage' do
    allow(api).to receive(:fetch).and_return('data' => { 'stage' => 1, 'score' => '9.5' })

    expect(fetcher.fetch(1, 2, 3, 1)).to eq(9.5)
  end

  it 'returns nil when the single object belongs to another stage' do
    allow(api).to receive(:fetch).with(
      registration_id: '99',
      discipline_id: '30',
      stage: 1,
      school_class_id: '20'
    ).and_return('data' => { 'stage' => 2, 'score' => '10.0' })

    expect(fetcher.fetch(1, 2, 3, 1)).to be_nil
  end

  it 'matches a textual stage to the numeric step' do
    allow(api).to receive(:fetch).and_return('data' => { 'stage' => '2', 'score' => '8.0' })

    expect(fetcher.fetch(1, 2, 3, 2)).to eq(8.0)
  end

  it 'returns nil when the single object has no stage' do
    allow(api).to receive(:fetch).and_return('data' => { 'score' => '7.0' })

    expect(fetcher.fetch(1, 2, 3, 1)).to be_nil
  end

  it 'selects the requested stage from a list' do
    allow(api).to receive(:fetch).and_return(
      'data' => [
        { 'stage' => 1, 'score' => '9.5' },
        { 'stage' => '2', 'score' => '10.0' }
      ]
    )

    expect(fetcher.fetch(1, 2, 3, 2)).to eq(10.0)
  end

  it 'reuses one discipline response for every stage' do
    allow(api).to receive(:fetch_by_discipline).with(
      registration_id: '99',
      discipline_id: '30',
      school_class_id: '20'
    ).and_return([
      { 'stage' => 1, 'score' => '9.5' },
      { 'stage' => 2, 'score' => '8.0' }
    ])
    expect(api).not_to receive(:fetch)

    expect(fetcher.fetch(1, 2, 3, 1)).to eq(9.5)
    expect(fetcher.fetch(1, 2, 3, 2)).to eq(8.0)
  end

  it 'stops at the first enrollment that has a score for the stage' do
    first = double(:enrollment, api_code: '1')
    second = double(:enrollment, api_code: '2')
    allow(api).to receive(:fetch_by_discipline) do |params|
      raise 'não deveria consultar a matrícula seguinte' unless params[:registration_id] == '1'

      [{ 'stage' => 1, 'score' => '6.0' }]
    end

    expect(fetcher.fetch_from_enrollments([first, second], '30', 1)).to eq(6.0)
  end

  it 'confirma que a etapa ficou sem nota quando a consulta traz as outras etapas' do
    enrollment = double(:enrollment, api_code: '99')
    allow(api).to receive(:fetch_by_discipline).and_return([{ 'stage' => 2, 'score' => '8.0' }])

    lookup = fetcher.lookup_from_enrollments([enrollment], '30', 1)

    expect(lookup).to be_absent
    expect(lookup.score).to be_nil
  end

  it 'não confirma a ausência quando a consulta falha' do
    enrollment = double(:enrollment, api_code: '99')
    allow(api).to receive(:fetch_by_discipline).and_return(nil)
    allow(api).to receive(:fetch).and_raise(IeducarApi::Base::ApiError, 'falha na API')

    lookup = fetcher.lookup_from_enrollments([enrollment], '30', 1)

    expect(lookup).not_to be_absent
    expect(lookup).not_to be_found
  end

  it 'usa a matrícula anterior quando a consulta da matrícula atual falha' do
    current = double(:enrollment, api_code: '99')
    previous = double(:enrollment, api_code: '88')
    allow(api).to receive(:fetch_by_discipline) do |params|
      raise IeducarApi::Base::ApiError, 'falha na API' if params[:registration_id] == '99'

      [{ 'stage' => 1, 'score' => 'B' }]
    end
    allow(api).to receive(:fetch).and_raise(IeducarApi::Base::ApiError, 'falha na API')

    lookup = fetcher.concept_lookup_from_enrollments([current, previous], '30', 1)

    expect(lookup).to be_found
    expect(lookup.score).to eq('B')
  end

  it 'mantém o texto do conceito vindo do i-Educar' do
    allow(api).to receive(:fetch_by_discipline).and_return([{ 'stage' => 1, 'score' => 'B' }])

    lookup = fetcher.concept_lookup_from_enrollments([enrollment], '30', 1)

    expect(lookup).to be_found
    expect(lookup.score).to eq('B')
  end

  it 'confirma que o conceito da etapa foi apagado' do
    allow(api).to receive(:fetch_by_discipline).and_return([
      { 'stage' => 1, 'score' => '' },
      { 'stage' => 2, 'score' => 'A' }
    ])

    lookup = fetcher.concept_lookup_from_enrollments([enrollment], '30', 1)

    expect(lookup).to be_absent
  end

  it 'preenche a etapa vazia com a matrícula anterior do mesmo ano' do
    current = double(:enrollment, api_code: '99', id: 1)
    previous = double(:enrollment, api_code: '88', id: 2)
    classroom = double(:classroom, api_code: '20', id: 2, year: 2026)
    allow(Student).to receive(:find).with(1).and_return(double(:student, id: 1, api_code: '10'))
    scope = double(:scope)
    allow(Classroom).to receive(:find).with(2).and_return(classroom)
    allow(StudentClassroomEnrollments).to receive(:for_student).with(1, 2).and_return([current])
    allow(StudentEnrollment).to receive(:by_student).with(1).and_return(scope)
    allow(scope).to receive(:by_year).with(2026).and_return(scope)
    allow(scope).to receive(:where).and_return(scope)
    allow(scope).to receive(:not).and_return(scope)
    allow(scope).to receive(:distinct).and_return(scope)
    allow(scope).to receive(:to_a).and_return([previous])
    allow(api).to receive(:fetch_by_discipline) do |params|
      if params[:registration_id] == '99'
        [{ 'stage' => 2, 'score' => '8.0' }]
      else
        [{ 'stage' => 1, 'score' => '9.0' }]
      end
    end

    expect(fetcher.fetch(1, 2, 3, 1, include_previous_enrollments: true)).to eq(9.0)
  end

  it 'não consulta a matrícula anterior quando o aluno cursou a etapa nesta turma' do
    expect(StudentEnrollment).not_to receive(:by_student)
    allow(api).to receive(:fetch).and_return('data' => { 'stage' => 1, 'score' => '7.0' })

    expect(fetcher.fetch(1, 2, 3, 1)).to eq(7.0)
  end

  it 'consulta a turma para a matrícula sem enturmação ativa devolver a nota' do
    expect(api).to receive(:fetch_by_discipline).with(
      registration_id: '99',
      discipline_id: '30',
      school_class_id: '20'
    ).and_return([{ 'stage' => 1, 'score' => '7.5' }])

    expect(fetcher.fetch(1, 2, 3, 1)).to eq(7.5)
  end

  it 'não repete a consulta da disciplina quando a API falha' do
    expect(api).to receive(:fetch_by_discipline).once.and_raise(IeducarApi::Base::ApiError, 'HTTP 500')

    expect(fetcher.fetch(1, 2, 3, 1)).to be_nil
    expect(fetcher.fetch(1, 2, 3, 2)).to be_nil
  end

  it 'returns nil when the list has no record for the requested stage' do
    allow(api).to receive(:fetch).and_return(
      'data' => [{ 'stage' => 3, 'score' => '6.0' }]
    )

    expect(fetcher.fetch(1, 2, 3, 1)).to be_nil
  end
end
