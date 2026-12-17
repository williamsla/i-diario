require 'rails_helper'

RSpec.describe StudentStepConcept, type: :model do
  let(:student) { create(:student) }
  let(:classroom) { create(:classroom, year: 2026) }
  let(:discipline) { create(:discipline) }
  let(:step) { double(:step, step_number: 2) }

  it 'grava o conceito da etapa sem criar avaliação conceitual' do
    saved = described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      value: ' B '
    )

    expect(saved).to eq('B')
    record = described_class.find_by!(student: student, classroom: classroom, discipline: discipline)
    expect(record.step_number).to eq(2)
    expect(record.year).to eq(2026)
    expect(record.source).to eq('ieducar')
    expect(record.value).to eq('B')
    expect(ConceptualExam.where(student: student)).to be_empty
  end

  it 'atualiza o conceito quando o i-Educar muda o valor' do
    described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      value: 'B'
    )

    described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      value: 'A'
    )

    expect(described_class.where(student: student, classroom: classroom, discipline: discipline).count).to eq(1)
    expect(described_class.raw_for(
      student: student,
      classroom: classroom,
      discipline_id: discipline.id,
      step: step
    )).to eq('A')
  end

  it 'remove o conceito quando o i-Educar não tem mais a etapa' do
    described_class.keep_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step,
      value: 'B'
    )

    described_class.remove_ieducar!(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step
    )

    expect(described_class.where(student: student)).to be_empty
  end
end
