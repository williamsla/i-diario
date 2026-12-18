require 'rails_helper'

RSpec.describe StudentDisciplineSituationFromIeducarFetcher, type: :service do
  let(:configuration) do
    double(
      :configuration,
      url: 'https://ieducar.test',
      to_api: { url: 'https://ieducar.test', access_key: 'a', secret_key: 'b', unity_id: 1 }
    )
  end
  let(:classroom) { double(:classroom, api_code: '10') }
  let(:discipline) { double(:discipline, api_code: '3') }
  let(:api) { instance_double(IeducarApi::StudentDisciplineSituations) }

  before do
    allow(IeducarApiConfiguration).to receive(:current).and_return(configuration)
    allow(IeducarApi::StudentDisciplineSituations).to receive(:new).and_return(api)
  end

  it 'indexa a situação pelo código da matrícula no i-educar' do
    allow(api).to receive(:fetch).with(school_class_id: '10', discipline_id: '3').and_return(
      'data' => [
        { 'registration_id' => 99, 'situation' => 'Aprovado' },
        { 'registration_id' => 100, 'situation' => 'Em exame' }
      ]
    )

    expect(described_class.by_enrollment(classroom, discipline, [])).to eq(
      '99' => 'Aprovado',
      '100' => 'Em exame'
    )
  end

  it 'devolve vazio quando a API falha' do
    allow(api).to receive(:fetch).and_raise(IeducarApi::Base::ApiError, 'falha')

    expect(described_class.by_enrollment(classroom, discipline, [])).to eq({})
  end

  it 'não consulta a API sem o código da turma' do
    expect(IeducarApi::StudentDisciplineSituations).not_to receive(:new)

    expect(described_class.by_enrollment(double(api_code: nil), discipline, [])).to eq({})
  end

  it 'mantém a transferência da matrícula desta escola quando o componente ainda está cursando' do
    allow(api).to receive(:fetch).and_return(
      'data' => [
        { 'registration_id' => 99, 'situation' => 'Cursando' }
      ]
    )
    enrollment = double(:enrollment, api_code: '99', status: StudentEnrollmentStatus::TRANSFERRED)

    expect(described_class.by_enrollment(classroom, discipline, [enrollment])).to eq(
      '99' => 'Transferido'
    )
  end
end
