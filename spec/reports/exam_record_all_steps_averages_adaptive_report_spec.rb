require 'rails_helper'
require 'pdf/reader'

RSpec.describe ExamRecordAllStepsAveragesAdaptiveReport, type: :report do
  it 'exibe a situação calculada pela média da fórmula' do
    entity_configuration = create(:entity_configuration)
    discipline = create(:discipline, api_code: '30')
    classroom = create(
      :classroom,
      :with_classroom_semester_steps,
      :with_student_enrollment_classroom,
      year: Date.current.year
    )
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
    enrollment = classroom.student_enrollment_classrooms.first.student_enrollment
    enrollment.update!(api_code: '99')

    allow_any_instance_of(ClassCouncilAverageCalculator).to receive(:calculate).and_return(8.0)
    allow_any_instance_of(SchoolTermAverageCalculator).to receive(:calculate) { |_calculator, average, _recovery| average }
    allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Aprovado')

    report = described_class.build(
      entity_configuration,
      create(:teacher),
      classroom.year,
      classroom,
      discipline,
      classroom.calendar.classroom_steps.to_a,
      [enrollment]
    )
    text = PDF::Reader.new(StringIO.new(report.render)).pages.map(&:text).join("\n")

    expect(text).to include('Situação')
    expect(text).to include('Aprovado')
    expect(text).to include(enrollment.student.name)
  end

  it 'mostra aprovado pela fórmula depois do início da última etapa' do
    entity_configuration = create(:entity_configuration)
    discipline = create(:discipline, api_code: '30')
    classroom = create(
      :classroom,
      :with_classroom_semester_steps,
      :with_student_enrollment_classroom,
      year: Date.current.year
    )
    classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
    enrollment = classroom.student_enrollment_classrooms.first.student_enrollment
    enrollment.update!(api_code: '99')

    allow_any_instance_of(ClassCouncilAverageCalculator).to receive(:calculate).and_return(8.0)
    allow_any_instance_of(SchoolTermAverageCalculator).to receive(:calculate) { |_calculator, average, _recovery| average }
    allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')

    report = described_class.build(
      entity_configuration,
      create(:teacher),
      classroom.year,
      classroom,
      discipline,
      classroom.calendar.classroom_steps.to_a,
      [enrollment]
    )
    text = PDF::Reader.new(StringIO.new(report.render)).pages.map(&:text).join("\n")

    expect(text).to include('Aprovado')
    expect(text).not_to include('Cursando')
    expect(text).not_to include('envio das notas ao i-Educar ainda não terminou')
  end

  describe 'média final com a fórmula do i-Educar' do
    let(:entity_configuration) { create(:entity_configuration) }
    let(:discipline) { create(:discipline, api_code: '30') }
    let(:classroom) do
      create(
        :classroom,
        :with_classroom_four_bimester_steps,
        :score_type_numeric,
        :with_student_enrollment_classroom,
        year: Date.current.year
      )
    end
    let(:enrollment) { classroom.student_enrollment_classrooms.first.student_enrollment }

    def render_report
      report = described_class.build(
        entity_configuration,
        create(:teacher),
        classroom.year,
        classroom,
        discipline,
        classroom.calendar.classroom_steps.to_a,
        [enrollment]
      )
      PDF::Reader.new(StringIO.new(report.render)).pages.map(&:text).join("\n")
    end

    def stub_student_scores(final_recovery)
      scores = { 1 => 4.0, 2 => 3.0, 3 => 5.0, 4 => 6.0 }
      recoveries = { 1 => 3.5, 2 => 4.0, 3 => 7.0 }

      allow_any_instance_of(ClassCouncilAverageCalculator).to receive(:calculate) do |calculator|
        scores[calculator.instance_variable_get(:@step).step_number]
      end
      fetcher = instance_double(SchoolTermRecoveryScoresFetcher)
      allow(SchoolTermRecoveryScoresFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:score_for) do |_student_id, step|
        recoveries[step.step_number]
      end
      allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }

      recovery_student = double(score: final_recovery)
      recovery_record = double(
        recovery_diary_record: double(students: double(find_by: recovery_student))
      )
      allow(FinalRecoveryDiaryRecord).to receive_message_chain(:joins, :where, :where, :where, :first)
        .and_return(recovery_record)
    end

    def update_classroom_rules(attributes)
      exam_rule_ids = ClassroomsGrade.where(classroom_id: classroom.id).pluck(:exam_rule_id)
      ExamRule.where(id: exam_rule_ids).find_each do |exam_rule|
        exam_rule.update!(attributes)
      end
    end

    it 'aplica a fórmula de Igaci e mostra a média das etapas' do
      enrollment.student.update!(name: 'Ana Souza')
      update_classroom_rules(
        recovery_type: RecoveryTypes::PARALLEL,
        parallel_exams_calculation_type: ParallelExamsCalculationTypes::SUBSTITUTION,
        recovery_formula: 'Rc > (Se/Et) ? Rc : (Se/Et)',
        average_formula: 'Se / Et'
      )
      enrollment.update!(api_code: '99', status: StudentEnrollmentStatus::STUDYING)
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')
      stub_student_scores(6.5)

      text = render_report

      expect(text).to include('Média')
      expect(text).to include('5,2')
      expect(text).to include('6,5')
      expect(text).to include('Rc > (Se/Et) ? Rc : (Se/Et)')
      expect(text).to include('Aprovado')
      expect(text).not_to include('Cursando')
    end

    it 'coloca em exame enquanto a recuperação final não foi lançada' do
      enrollment.student.update!(name: 'Ana Souza')
      update_classroom_rules(
        recovery_type: RecoveryTypes::PARALLEL,
        parallel_exams_calculation_type: ParallelExamsCalculationTypes::SUBSTITUTION,
        recovery_formula: 'Rc > (Se/Et) ? Rc : (Se/Et)',
        average_formula: 'Se / Et',
        average_for_promotion: 6.0
      )
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
      enrollment.update!(api_code: '99', status: StudentEnrollmentStatus::STUDYING)
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')
      stub_student_scores(nil)
      allow(FinalRecoveryDiaryRecord).to receive_message_chain(:joins, :where, :where, :where, :first)
        .and_return(nil)

      text = render_report

      expect(text).to include('Em exame')
      expect(text).not_to include('Aprovado')
      expect(text).not_to include('Reprovado')
    end

    it 'reprova quando a média zero não alcança a promoção nem com a recuperação máxima' do
      enrollment.student.update!(name: 'Ana Souza')
      update_classroom_rules(
        recovery_type: RecoveryTypes::PARALLEL,
        parallel_exams_calculation_type: ParallelExamsCalculationTypes::SUBSTITUTION,
        recovery_formula: '((Se / Et * 2) + (Rc * 1)) / 3',
        average_formula: 'Se / Et',
        average_for_promotion: 6.0,
        final_recovery_maximum_score: 10
      )
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
      enrollment.update!(api_code: '99', status: StudentEnrollmentStatus::STUDYING)
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')
      allow_any_instance_of(ClassCouncilAverageCalculator).to receive(:calculate).and_return(0.0)
      fetcher = instance_double(SchoolTermRecoveryScoresFetcher)
      allow(SchoolTermRecoveryScoresFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:score_for).and_return(nil)
      allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
      allow(FinalRecoveryDiaryRecord).to receive_message_chain(:joins, :where, :where, :where, :first)
        .and_return(nil)

      text = render_report

      expect(text).to include('Reprovado')
      expect(text).not_to include('Em exame')
    end

    it 'não troca a média final pela recuperação quando a regra ainda não tem fórmula' do
      enrollment.student.update!(name: 'Ana Souza')
      update_classroom_rules(
        recovery_type: RecoveryTypes::PARALLEL,
        parallel_exams_calculation_type: ParallelExamsCalculationTypes::SUBSTITUTION,
        recovery_formula: nil,
        average_formula: nil
      )
      enrollment.update!(api_code: '99', status: StudentEnrollmentStatus::STUDYING)
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')
      stub_student_scores(6.5)

      text = render_report

      expect(text).to include('5,2')
      expect(text).to include('6,5')
      expect(text).not_to include('Rc > (Se/Et)')
      expect(text).to include('Reprovado')
    end
  end
end

