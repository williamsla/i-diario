require 'rails_helper'

RSpec.describe DiaryDisciplineSituation, type: :service do
  let(:classroom) { create(:classroom, :with_classroom_semester_steps, :score_type_numeric, year: Date.current.year) }
  let(:student) { create(:student) }
  let(:enrollment) { create(:student_enrollment, student: student, status: StudentEnrollmentStatus::STUDYING) }
  let(:steps) { classroom.calendar.classroom_steps.to_a }

  before do
    classroom.first_exam_rule.update!(
      recovery_type: RecoveryTypes::PARALLEL,
      average_for_promotion: 6.0
    )
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
    allow(ExamRuleFetcher).to receive(:fetch).and_return(classroom.first_exam_rule)
  end

  def situation(average:, recovery: nil, status: StudentEnrollmentStatus::STUDYING, report_steps: steps, step_scores: nil)
    enrollment.status = status
    described_class.label(
      student_enrollment: enrollment,
      classroom: classroom,
      steps: report_steps,
      final_average: average,
      final_recovery: recovery,
      step_scores: step_scores
    )
  end

  it 'aprova pela média da fórmula quando alcança a promoção' do
    expect(situation(average: 6.5)).to eq('Aprovado')
  end

  it 'coloca em exame quando a média da fórmula fica abaixo e a recuperação ainda não foi lançada' do
    expect(situation(average: 4.5)).to eq('Em exame')
  end

  it 'reprova quando a fórmula da recuperação não alcança a promoção nem com a nota máxima' do
    classroom.first_exam_rule.update!(
      recovery_formula: '((Se / Et * 2) + (Rc * 1)) / 3',
      average_formula: 'Se / Et',
      final_recovery_maximum_score: 10
    )
    allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
    allow_any_instance_of(ScoreRounder).to receive(:round) { |_rounder, score| score }

    expect(situation(average: 0.0, step_scores: [0.0, 0.0, 0.0, 0.0])).to eq('Reprovado')
    expect(situation(average: 3.7, step_scores: [6.0, 6.0, 2.0, 1.0])).to eq('Reprovado')
  end

  it 'mantém em exame quando a recuperação máxima ainda alcança a promoção' do
    classroom.first_exam_rule.update!(
      recovery_formula: '((Se / Et * 2) + (Rc * 1)) / 3',
      average_formula: 'Se / Et',
      final_recovery_maximum_score: 10
    )
    allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
    allow_any_instance_of(ScoreRounder).to receive(:round) { |_rounder, score| score }

    expect(situation(average: 4.0, step_scores: [4.0, 4.0, 4.0, 4.0])).to eq('Em exame')
    expect(situation(average: 5.0, step_scores: [5.0, 5.0, 5.0, 5.0])).to eq('Em exame')
  end

  it 'reprova pela fórmula depois da recuperação final' do
    expect(situation(average: 4.5, recovery: 5.0)).to eq('Reprovado')
  end

  it 'aprova pela fórmula depois da recuperação final' do
    expect(situation(average: 6.5, recovery: 6.5)).to eq('Aprovado')
  end

  it 'mantém cursando antes do início da última etapa' do
    steps.max_by(&:step_number).start_at = Date.current + 1

    expect(situation(average: 8.0)).to eq('Cursando')
  end

  it 'mantém transferência mesmo com média da fórmula' do
    expect(situation(average: 8.0, status: StudentEnrollmentStatus::TRANSFERRED)).to eq('Transferido')
  end

  it 'mostra remanejado na turma de origem mesmo com a matrícula aprovada' do
    origin_grade = create(:classrooms_grade, classroom: classroom)
    destination = create(:classroom, year: classroom.year, unity: classroom.unity)
    destination_grade = create(:classrooms_grade, classroom: destination)
    left_at = classroom.calendar.classroom_steps.first.start_at.to_date + 20.days
    create(
      :student_enrollment_classroom,
      classrooms_grade: origin_grade,
      student_enrollment: enrollment,
      joined_at: "#{classroom.year}-01-01",
      left_at: left_at.to_s
    )
    create(
      :student_enrollment_classroom,
      classrooms_grade: destination_grade,
      student_enrollment: enrollment,
      joined_at: left_at.to_s,
      left_at: ''
    )

    enrollment.status = StudentEnrollmentStatus::APPROVED

    expect(
      described_class.label(
        student_enrollment: enrollment,
        classroom: classroom,
        steps: steps,
        final_average: 8.0,
        final_recovery: nil
      )
    ).to eq('Remanejado')

    expect(
      described_class.label(
        student_enrollment: enrollment,
        classroom: destination,
        steps: steps,
        final_average: 8.0,
        final_recovery: nil
      )
    ).to eq('Aprovado')
  end

  it 'não marca remanejado quando a saída da turma não tem outra enturmação' do
    origin_grade = create(:classrooms_grade, classroom: classroom)
    create(
      :student_enrollment_classroom,
      classrooms_grade: origin_grade,
      student_enrollment: enrollment,
      joined_at: "#{classroom.year}-01-01",
      left_at: classroom.calendar.classroom_steps.last.end_at.to_s
    )

    expect(situation(average: 8.0, status: StudentEnrollmentStatus::APPROVED)).to eq('Aprovado')
  end
end