require 'rails_helper'

RSpec.describe StudentsInFinalRecoveryFetcher, type: :service do
  let(:configuration) { double(:configuration, to_api: {}) }
  let(:classroom) { double(:classroom, id: 1, api_code: '10') }
  let(:discipline) { double(:discipline, id: 2, api_code: '20') }
  let(:student) { double(:student, api_code: '50') }
  let(:decorated) { double(:decorated) }
  let(:api) { instance_double(IeducarApi::StudentsInFinalRecovery) }
  let(:year_average) { instance_double(FinalRecoveryYearAverage) }

  before do
    allow(Classroom).to receive(:find).with(1).and_return(classroom)
    allow(Discipline).to receive(:find).with(2).and_return(discipline)
    allow(Student).to receive(:where).with(api_code: ['50']).and_return(double(ordered: [student]))
    allow(StudentInFinalRecoveryDecorator).to receive(:new).with(student).and_return(decorated)
    allow(decorated).to receive(:needed_score=)
    allow(IeducarApi::StudentsInFinalRecovery).to receive(:new).and_return(api)
    allow(api).to receive(:fetch).and_return('alunos' => [{ 'id' => '50', 'nota_exame' => '5.0' }])
    allow(FinalRecoveryYearAverage).to receive(:new).with(classroom, discipline).and_return(year_average)
  end

  it 'retira quem já atingiu a média de promoção com nota do i-Educar' do
    allow(year_average).to receive(:without_promoted).with([decorated]).and_return([])

    expect(described_class.new(configuration).fetch(1, 2)).to eq([])
  end

  it 'mantém quem a média anual ainda deixa em exame' do
    allow(year_average).to receive(:without_promoted).with([decorated]).and_return([decorated])

    expect(described_class.new(configuration).fetch(1, 2)).to eq([decorated])
    expect(decorated).to have_received(:needed_score=).with(5.0)
  end
end
