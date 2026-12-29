require 'rails_helper'

RSpec.describe StudentAverageCalculator, type: :service do
  let(:student) { double(:student, id: 10) }
  let(:classroom) { double(:classroom, id: 20) }
  let(:discipline) { double(:discipline, id: 30) }
  let(:step) { double(:step, start_at: Date.new(2026, 2, 1), end_at: Date.new(2026, 4, 30), step_number: 1) }
  let(:notes_query) do
    instance_double(
      StudentNotesQuery,
      daily_note_students: [],
      transfer_notes: [],
      previous_enrollments_daily_note_students: [],
      recovery_diary_records: [],
      recovery_lowest_note_in_step: nil
    )
  end

  before do
    allow(StudentNotesQuery).to receive(:new).and_return(notes_query)
    allow(TestSettingFetcher).to receive(:current).and_return(double(:test_setting))
  end

  it 'usa a média da etapa já gravada e não consulta o i-Educar de novo' do
    allow(StudentStepAverage).to receive(:ieducar_average).and_return(8.0)
    expect(StudentAverageFromIeducarFetcher).not_to receive(:new)

    average = described_class.new(student).calculate(classroom, discipline, step)

    expect(average).to eq(8.0)
  end

  it 'não consulta o i-Educar quando o aluno já estava na turma durante a etapa' do
    allow(StudentStepAverage).to receive(:ieducar_average).and_return(nil)
    allow(StudentEnrollmentClassroom).to receive(:joined_classroom_after_step?).and_return(false)
    expect(StudentAverageFromIeducarFetcher).not_to receive(:new)

    average = described_class.new(student).calculate(classroom, discipline, step)

    expect(average).to be_nil
  end

  it 'consulta o i-Educar quando o aluno entrou depois do fim da etapa e a média ainda não foi gravada' do
    fetcher = instance_double(StudentAverageFromIeducarFetcher)
    allow(StudentStepAverage).to receive(:ieducar_average).and_return(nil)
    allow(StudentEnrollmentClassroom).to receive(:joined_classroom_after_step?).and_return(true)
    allow(StudentEnrollmentClassroom).to receive(:overlaps_classroom_period?).and_return(false)
    allow(ReportQueryCache).to receive(:fetch).and_yield
    allow(IeducarApiConfiguration).to receive(:current).and_return(double(:configuration))
    allow(StudentAverageFromIeducarFetcher).to receive(:new).and_return(fetcher)
    allow(fetcher).to receive(:fetch).and_return(7.5)
    allow(StudentStepAverage).to receive(:keep_ieducar!).and_return(7.5)

    average = described_class.new(student).calculate(classroom, discipline, step)

    expect(average).to eq(7.5)
  end
end
