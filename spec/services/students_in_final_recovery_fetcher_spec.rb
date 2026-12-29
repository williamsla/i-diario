require 'rails_helper'

RSpec.describe StudentsInFinalRecoveryFetcher, type: :service do
  let(:configuration) { double(:configuration, to_api: {}) }
  let(:classroom) { double(:classroom, id: 1, api_code: '10') }
  let(:discipline) { double(:discipline, id: 2, api_code: '20') }
  let(:student) { create(:student, name: 'JOAO PEDRO') }
  let(:decorated) { StudentInFinalRecoveryDecorator.new(student) }
  let(:year_average) { instance_double(FinalRecoveryYearAverage) }
  let(:diary_finder) { instance_double(StudentsInFinalRecoveryFromDiary) }

  before do
    decorated.needed_score = 5.0
    allow(Classroom).to receive(:find).with(1).and_return(classroom)
    allow(Discipline).to receive(:find).with(2).and_return(discipline)
    allow(FinalRecoveryYearAverage).to receive(:new).with(classroom, discipline).and_return(year_average)
    allow(StudentsInFinalRecoveryFromDiary).to receive(:new).with(classroom, discipline).and_return(diary_finder)
    allow(diary_finder).to receive(:fetch).and_return([decorated])
    allow(diary_finder).to receive(:unreachable_recovery?).and_return(false)
    allow(year_average).to receive(:without_promoted) { |students| students }
    allow(IeducarApi::StudentsInFinalRecovery).to receive(:new)
  end

  it 'retira quem já atingiu a média de promoção com nota gravada do i-Educar' do
    allow(year_average).to receive(:without_promoted).with([decorated]).and_return([])

    expect(described_class.new(configuration).fetch(1, 2)).to eq([])
  end

  it 'lista o aluno que o diário marca em exame' do
    students = described_class.new(configuration).fetch(1, 2)

    expect(students.map(&:id)).to eq([student.id])
    expect(students.first.needed_score).to eq('5,0')
    expect(IeducarApi::StudentsInFinalRecovery).not_to have_received(:new)
  end

  it 'retira o aluno que a recuperação máxima não promove' do
    allow(diary_finder).to receive(:unreachable_recovery?).with(student.id).and_return(true)

    expect(described_class.new(configuration).fetch(1, 2)).to eq([])
  end

  it 'reusa a mesma lista no cache para o dashboard e o formulário' do
    memory_store = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(memory_store)

    first = described_class.new(configuration).fetch(1, 2)
    second = described_class.new(configuration).fetch(1, 2)

    expect(first.map(&:id)).to eq([student.id])
    expect(second.map(&:id)).to eq([student.id])
    expect(second.first.needed_score).to eq('5,0')
    expect(diary_finder).to have_received(:fetch).once
  end
end
