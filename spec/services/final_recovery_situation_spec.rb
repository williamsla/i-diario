require 'rails_helper'

RSpec.describe FinalRecoverySituation, type: :service do
  let(:classroom) { create(:classroom, :score_type_numeric) }
  let(:student) { create(:student) }
  let(:enrollment) { create(:student_enrollment, student: student, status: StudentEnrollmentStatus::STUDYING) }

  before do
    classroom.first_exam_rule.update!(average_for_promotion: 6.0)
    allow(ExamRuleFetcher).to receive(:fetch).and_return(classroom.first_exam_rule)
  end

  def situation(average:, recovery:, label: 'Cursando', status: StudentEnrollmentStatus::STUDYING)
    enrollment.status = status
    described_class.after_recovery(
      current_label: label,
      student_enrollment: enrollment,
      classroom: classroom,
      final_average: average,
      final_recovery: recovery
    )
  end

  it 'aprova quando a média da fórmula alcança a média de promoção' do
    expect(situation(average: 6.5, recovery: 6.5)).to eq('Aprovado')
  end

  it 'reprova quando a média da fórmula fica abaixo da promoção' do
    expect(situation(average: 5.2, recovery: 4.0)).to eq('Reprovado')
  end

  it 'mantém a situação atual enquanto a recuperação final não foi lançada' do
    expect(situation(average: 6.5, recovery: nil, label: 'Em exame')).to eq('Em exame')
  end

  it 'mantém transferência mesmo com recuperação final lançada' do
    expect(
      situation(
        average: 6.5,
        recovery: 6.5,
        label: 'Transferido',
        status: StudentEnrollmentStatus::TRANSFERRED
      )
    ).to eq('Transferido')
  end

  it 'aprova quando a média da fórmula é igual à média de promoção' do
    expect(situation(average: 6.0, recovery: 5.0)).to eq('Aprovado')
  end

  it 'mantém cursando enquanto a recuperação final não foi lançada mesmo com média alta' do
    expect(situation(average: 8.0, recovery: nil, label: 'Cursando')).to eq('Cursando')
  end

  it 'mantém dependência mesmo com recuperação final lançada' do
    expect(situation(average: 6.5, recovery: 6.5, label: 'Dependência')).to eq('Dependência')
  end

  it 'mantém a situação em avaliação conceitual' do
    enrollment.status = StudentEnrollmentStatus::STUDYING

    expect(
      described_class.after_recovery(
        current_label: 'Cursando',
        student_enrollment: enrollment,
        classroom: classroom,
        final_average: 8.0,
        final_recovery: 7.0,
        uses_conceptual: true
      )
    ).to eq('Cursando')
  end

  it 'mantém a situação quando a média de promoção não está cadastrada' do
    classroom.first_exam_rule.update!(average_for_promotion: nil)
    allow(ExamRuleFetcher).to receive(:fetch).and_return(classroom.first_exam_rule)

    expect(situation(average: 8.0, recovery: 7.0, label: 'Cursando')).to eq('Cursando')
  end
end
