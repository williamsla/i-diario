require 'rails_helper'

RSpec.describe StudentsInFinalRecoveryFetcher, type: :service do
  let(:configuration) { double(:configuration, to_api: {}) }
  let(:classroom) { double(:classroom, id: 1, api_code: '10') }
  let(:discipline) { double(:discipline, id: 2, api_code: '20') }
  let(:student) { double(:student, id: 5, api_code: '50', to_s: 'JOAO PEDRO') }
  let(:decorated) { double(:decorated, id: 5, to_s: 'JOAO PEDRO') }
  let(:api) { instance_double(IeducarApi::StudentsInFinalRecovery) }
  let(:year_average) { instance_double(FinalRecoveryYearAverage) }
  let(:diary_finder) { instance_double(StudentsInFinalRecoveryFromDiary) }

  before do
    allow(Classroom).to receive(:find).with(1).and_return(classroom)
    allow(Discipline).to receive(:find).with(2).and_return(discipline)
    allow(Student).to receive(:where).with(api_code: ['50']).and_return(double(ordered: [student]))
    allow(StudentInFinalRecoveryDecorator).to receive(:new).with(student).and_return(decorated)
    allow(decorated).to receive(:needed_score=)
    allow(IeducarApi::StudentsInFinalRecovery).to receive(:new).and_return(api)
    allow(api).to receive(:fetch).and_return('alunos' => [{ 'id' => '50', 'nota_exame' => '5.0' }])
    allow(FinalRecoveryYearAverage).to receive(:new).with(classroom, discipline).and_return(year_average)
    allow(StudentsInFinalRecoveryFromDiary).to receive(:new).with(classroom, discipline).and_return(diary_finder)
    allow(diary_finder).to receive(:fetch).and_return([])
    allow(diary_finder).to receive(:unreachable_recovery?).and_return(false)
    allow(year_average).to receive(:without_promoted) { |students| students }
  end

  it 'retira quem já atingiu a média de promoção com nota do i-Educar' do
    allow(year_average).to receive(:without_promoted).with([decorated]).and_return([])

    expect(described_class.new(configuration).fetch(1, 2)).to eq([])
  end

  it 'mantém quem a média anual ainda deixa em exame' do
    expect(described_class.new(configuration).fetch(1, 2)).to eq([decorated])
    expect(decorated).to have_received(:needed_score=).with(5.0)
  end

  it 'inclui o aluno que o diário já marca em exame quando o i-Educar não devolve ninguém' do
    diary_student = double(:diary_student, id: 9, to_s: 'JOAO PEDRO SANTOS DA SILVA')
    allow(api).to receive(:fetch).and_return('alunos' => [])
    allow(Student).to receive(:where).with(api_code: []).and_return(double(ordered: []))
    allow(diary_finder).to receive(:fetch).and_return([diary_student])

    expect(described_class.new(configuration).fetch(1, 2)).to eq([diary_student])
  end

  it 'mantém a lista do diário quando a consulta ao i-Educar falha' do
    diary_student = double(:diary_student, id: 9, to_s: 'JOAO PEDRO SANTOS DA SILVA')
    allow(api).to receive(:fetch).and_raise(IeducarApi::Base::ApiError, 'falha')
    allow(diary_finder).to receive(:fetch).and_return([diary_student])

    expect(described_class.new(configuration).fetch(1, 2)).to eq([diary_student])
  end

  it 'retira o aluno que o i-Educar ainda lista e a recuperação máxima não promove' do
    allow(diary_finder).to receive(:unreachable_recovery?).with(5).and_return(true)

    expect(described_class.new(configuration).fetch(1, 2)).to eq([])
  end
end
