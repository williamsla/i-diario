require 'rails_helper'

RSpec.describe StudentsInFinalRecoveryFromDiary, type: :service do
  let(:exam_rule) do
    create(
      :exam_rule,
      score_type: ScoreTypes::NUMERIC,
      recovery_type: RecoveryTypes::PARALLEL,
      average_for_promotion: 6.0,
      final_recovery_maximum_score: 10,
      recovery_formula: 'Rc > (Se/Et) ? Rc : (Se/Et)',
      average_formula: 'Se / Et'
    )
  end
  let(:classroom) do
    create(:classroom, :score_type_numeric, :with_classroom_four_bimester_steps, exam_rule: exam_rule)
  end
  let(:discipline) { create(:discipline) }
  let(:student) { create(:student, name: 'JOÃO PEDRO SANTOS DA SILVA') }
  let(:student_enrollment) { create(:student_enrollment, student: student, status: StudentEnrollmentStatus::STUDYING) }
  let(:steps) { StepsFetcher.new(classroom).steps.to_a }

  before do
    classroom.first_exam_rule.update!(
      recovery_type: RecoveryTypes::PARALLEL,
      average_for_promotion: 6.0,
      recovery_formula: 'Rc > (Se/Et) ? Rc : (Se/Et)',
      average_formula: 'Se / Et'
    )
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
    allow(StudentEnrollmentsList).to receive(:new).and_return(
      double(student_enrollments: [student_enrollment])
    )
    allow(ExamRuleFetcher).to receive(:fetch).and_return(classroom.first_exam_rule)
    allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
    allow_any_instance_of(ScoreRounder).to receive(:round) { |_rounder, score| score }
    allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(false)
  end

  def stub_step_averages(scores)
    allow(ClassCouncilAverageCalculator).to receive(:new) do |args|
      calculator = instance_double(ClassCouncilAverageCalculator)
      index = steps.index { |step| step.id == args[:step].id }
      allow(calculator).to receive(:calculate).and_return(scores[index])
      calculator
    end
  end

  it 'lista o aluno com média abaixo da promoção e recuperação final ainda em branco' do
    stub_step_averages([5.0, 1.0, 0.0, 0.0])

    students = described_class.new(classroom, discipline).fetch

    expect(students.map(&:id)).to eq([student.id])
    expect(students.first.needed_score).to eq('6,0')
  end

  it 'não lista o aluno que já alcançou a média de promoção' do
    stub_step_averages([6.0, 6.0, 6.0, 8.0])

    expect(described_class.new(classroom, discipline).fetch).to eq([])
  end

  it 'não lista o aluno cuja média não alcança a promoção nem com a recuperação máxima' do
    classroom.first_exam_rule.update!(
      recovery_formula: '((Se / Et * 2) + (Rc * 1)) / 3',
      average_formula: 'Se / Et'
    )
    stub_step_averages([0.0, 0.0, 0.0, 0.0])

    expect(described_class.new(classroom, discipline).fetch).to eq([])
    expect(described_class.new(classroom, discipline).unreachable_recovery?(student.id)).to eq(true)
  end

  it 'não lista o aluno que já tem nota de recuperação final lançada' do
    stub_step_averages([5.0, 1.0, 0.0, 0.0])
    calendar = StepsFetcher.new(classroom).school_calendar
    recovery = build(
      :recovery_diary_record,
      :with_teacher_discipline_classroom,
      classroom: classroom,
      discipline: discipline,
      unity: classroom.unity,
      recorded_at: Date.current
    )
    recovery.students.build(student: student, score: 6.0)
    recovery.save!
    FinalRecoveryDiaryRecord.create!(
      recovery_diary_record: recovery,
      school_calendar: calendar
    )

    expect(described_class.new(classroom, discipline).fetch).to eq([])
  end
end
