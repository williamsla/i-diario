require 'rails_helper'

RSpec.describe ClassCouncilStudentSituation, type: :service do
  let(:classroom) { create(:classroom, :with_classroom_semester_steps, :score_type_numeric, year: Date.current.year) }
  let(:student) { create(:student) }
  let(:enrollment) { create(:student_enrollment, student: student, status: StudentEnrollmentStatus::STUDYING) }
  let(:discipline) { create(:discipline) }
  let(:other_discipline) { create(:discipline) }
  let(:steps) { classroom.calendar.classroom_steps.to_a }
  let(:scores) { { discipline.id => [3.0, 0.0], other_discipline.id => [8.0, 8.0] } }

  before do
    classroom.first_exam_rule.update!(
      recovery_type: RecoveryTypes::PARALLEL,
      average_for_promotion: 6.0,
      average_formula: 'Se / Et',
      recovery_formula: '((Se / Et * 2) + (Rc * 1)) / 3',
      final_recovery_maximum_score: 10
    )
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
    allow(ExamRuleFetcher).to receive(:fetch).and_return(classroom.first_exam_rule)
    allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
    allow_any_instance_of(ScoreRounder).to receive(:round) { |_rounder, score| score }
  end

  def situation(disciplines: [discipline], status: StudentEnrollmentStatus::STUDYING, conceptual: false, recoveries: {}, final_recoveries: {}, report_steps: steps, frequency_percentage: 90.0)
    enrollment.status = status

    described_class.new(
      student_enrollment: enrollment,
      classroom: classroom,
      steps: report_steps,
      disciplines: disciplines,
      step_score: lambda { |item, step|
        Array(scores[item.id])[steps.index(step)]
      },
      conceptual: ->(_item) { conceptual },
      exam_rule: classroom.first_exam_rule,
      recovery_score: lambda { |item, step|
        recoveries[[item.id, step.step_number]]
      },
      final_recovery: lambda { |item|
        final_recoveries[item.id]
      },
      dependence: ->(_item) { false },
      frequency_percentage: frequency_percentage
    )
  end

  it 'mostra Rep quando a matrícula já está reprovada, mesmo com média alta na disciplina' do
    scores[discipline.id] = [8.0, 8.0]

    expect(situation(status: StudentEnrollmentStatus::REPPROVED).label).to eq('Reprovado')
    expect(situation(status: StudentEnrollmentStatus::REPPROVED).abbreviation).to eq('Rep')
  end

  it 'mantém Aprovado na matrícula mesmo se uma disciplina estiver abaixo da média' do
    expect(situation(status: StudentEnrollmentStatus::APPROVED).abbreviation).to eq('Apr')
  end

  it 'reprova a matrícula cursando quando o conjunto das notas não alcança a promoção' do
    expect(situation.label).to eq('Reprovado')
    expect(situation.abbreviation).to eq('Rep')
  end

  it 'reprova a matrícula cursando por frequência abaixo do mínimo' do
    scores[discipline.id] = [8.0, 8.0]

    expect(situation(frequency_percentage: 68.6).label).to eq('Rep. faltas')
    expect(situation(frequency_percentage: 68.6).abbreviation).to eq('Rf')
  end

  it 'aprova pela média da fórmula depois do início da última etapa' do
    scores[discipline.id] = [8.0, 8.0]

    expect(situation.label).to eq('Aprovado')
    expect(situation.abbreviation).to eq('Apr')
  end

  it 'coloca em exame quando a recuperação ainda pode alcançar a promoção' do
    scores[discipline.id] = [5.0, 5.0]

    expect(situation.label).to eq('Em exame')
    expect(situation.abbreviation).to eq('Ex')
  end

  it 'mantém cursando antes do início da última etapa' do
    steps.max_by(&:step_number).start_at = Date.current + 1
    scores[discipline.id] = [8.0, 8.0]

    expect(situation(report_steps: steps).label).to eq('Cursando')
  end

  it 'mantém transferência mesmo com média da fórmula' do
    scores[discipline.id] = [8.0, 8.0]

    expect(situation(status: StudentEnrollmentStatus::TRANSFERRED).abbreviation).to eq('Trf')
  end

  it 'mantém a situação da matrícula quando a avaliação é conceitual' do
    expect(situation(conceptual: true).abbreviation).to eq('Cur')
  end
end
