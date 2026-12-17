require 'rails_helper'

RSpec.describe StudentStepAverage, type: :model do
  let(:student) { create(:student) }
  let(:classroom) { create(:classroom, year: 2026) }
  let(:discipline) { create(:discipline) }
  let(:step) { double(:step, step_number: 2) }

  before do
    rounder = instance_double(ScoreRounder, round: 7.5)
    allow(ScoreRounder).to receive(:new).and_return(rounder)
  end

  it 'grava a média da etapa sem criar nota de avaliação' do
    saved = described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      average: 7.48
    )

    expect(saved).to eq(7.5)
    record = described_class.find_by!(student: student, classroom: classroom, discipline: discipline)
    expect(record.step_number).to eq(2)
    expect(record.year).to eq(2026)
    expect(record.source).to eq('ieducar')
    expect(record.average.to_f).to eq(7.5)
    expect(DailyNoteStudent.where(student: student)).to be_empty
  end

  it 'remove a média quando o i-Educar não tem mais a nota da etapa' do
    described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      average: 7.5
    )

    described_class.remove_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step
    )

    expect(
      described_class.ieducar_average(
        student: student,
        classroom: classroom,
        discipline: discipline,
        step: step
      )
    ).to be_nil
  end

  it 'atualiza a média já gravada da mesma etapa' do
    described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      average: 7.5
    )
    allow(ScoreRounder).to receive(:new).and_return(instance_double(ScoreRounder, round: 8.0))

    described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      average: 8.0
    )

    expect(described_class.where(student: student, classroom: classroom, discipline: discipline).count).to eq(1)
    expect(
      described_class.ieducar_average(
        student: student,
        classroom: classroom,
        discipline: discipline,
        step: step
      )
    ).to eq(8.0)
  end
end
