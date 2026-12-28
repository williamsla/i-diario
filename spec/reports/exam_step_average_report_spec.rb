require 'rails_helper'
require 'pdf/reader'

RSpec.describe ExamStepAverageReport, type: :report do
  def pdf_text(report)
    reader = PDF::Reader.new(StringIO.new(report.render))
    reader.pages.map(&:text).join("\n")
  end

  def build_report(classroom, discipline, enrollments)
    described_class.build(
      create(:entity_configuration),
      classroom.unity,
      create(:teacher),
      classroom.year,
      classroom,
      discipline,
      classroom.calendar.classroom_steps.to_a,
      enrollments
    )
  end

  describe 'recuperação semestral' do
    let(:discipline) { create(:discipline) }
    let(:classroom) do
      create(
        :classroom,
        :with_classroom_semester_steps,
        :score_type_numeric,
        :with_student_enrollment_classroom,
        year: Date.current.year
      )
    end
    let(:enrollments) { classroom.student_enrollment_classrooms.map(&:student_enrollment) }

    before do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate) do |_calculator, _classroom, _discipline, step|
        step.step_number == 1 ? 3.0 : 2.0
      end
    end

    it 'mantém uma recuperação por etapa quando a configuração semestral está desligada' do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(false)
      enrollments.each { |enrollment| enrollment.student.update!(name: 'Ana Souza') }

      text = pdf_text(build_report(classroom, discipline, enrollments))

      expect(text).to include('Rec 1')
      expect(text).not_to include('Semestre')
    end

    it 'calcula a média do semestre com as duas etapas e uma única recuperação' do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(true)
      enrollments.each { |enrollment| enrollment.student.update!(name: 'Ana Souza') }
      fetcher = instance_double(SchoolTermRecoveryScoresFetcher)
      allow(SchoolTermRecoveryScoresFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:score_for) do |_student_id, step|
        step&.step_number == 2 ? 6.0 : nil
      end

      text = pdf_text(build_report(classroom, discipline, enrollments))

      expect(text).to include('Semestr')
      expect(text).not_to include('Rec 1')
      expect(text).to include('3,0')
      expect(text).to include('2,0')
      expect(text).to include('2,5')
      expect(text).to include('6,0')
      expect(text).to include('4,2')
    end

    it 'aplica a fórmula de recuperação final cadastrada na regra' do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(true)
      enrollments.first.student.update!(name: 'Ana Souza')
      student_id = enrollments.first.student_id
      classroom.first_exam_rule.update!(
        recovery_formula: '(Rc * 0.4) + (Se / Et * 0.6)',
        average_formula: 'Se / Et'
      )
      allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
      fetcher = instance_double(SchoolTermRecoveryScoresFetcher)
      allow(SchoolTermRecoveryScoresFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:score_for) do |_student_id, step|
        step&.step_number == 2 ? 6.0 : nil
      end
      allow_any_instance_of(described_class).to receive(:load_final_recovery_scores).and_return(student_id => 5.0)

      text = pdf_text(build_report(classroom, discipline, enrollments))

      expect(text).to include('4,2')
      expect(text).to include('5,0')
      expect(text).to include('4,5')
      expect(text).to include('(Rc * 0.4) + (Se / Et * 0.6)')
      expect(text).to include('Reprovado')
    end

    it 'mostra aprovado pela fórmula mesmo com a situação do i-educar ainda em cursando' do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(true)
      enrollments.first.student.update!(name: 'Ana Souza')
      student_id = enrollments.first.student_id
      enrollments.first.update!(api_code: '99', status: StudentEnrollmentStatus::STUDYING)
      classroom.first_exam_rule.update!(
        recovery_formula: 'Rc > (Se/Et) ? Rc : (Se/Et)',
        average_formula: 'Se / Et',
        average_for_promotion: 6.0
      )
      allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')
      fetcher = instance_double(SchoolTermRecoveryScoresFetcher)
      allow(SchoolTermRecoveryScoresFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:score_for) do |_student_id, step|
        step&.step_number == 2 ? 6.0 : nil
      end
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate) do |_calculator, _classroom, _discipline, step|
        step.step_number == 1 ? 7.0 : 6.0
      end
      allow_any_instance_of(described_class).to receive(:load_final_recovery_scores).and_return(student_id => 6.5)

      text = pdf_text(build_report(classroom, discipline, enrollments))

      expect(text).to include('6,5')
      expect(text).to include('Aprovado')
      expect(text).not_to include('Cursando')
    end

    it 'reprova pela fórmula mesmo com a situação do i-educar ainda em cursando' do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(true)
      enrollments.first.student.update!(name: 'Ana Souza')
      student_id = enrollments.first.student_id
      enrollments.first.update!(api_code: '99', status: StudentEnrollmentStatus::STUDYING)
      classroom.first_exam_rule.update!(
        recovery_formula: '(Rc * 0.4) + (Se / Et * 0.6)',
        average_formula: 'Se / Et',
        average_for_promotion: 6.0
      )
      allow(AverageFormulaResolver).to receive(:ensure_for) { |rule| rule }
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Cursando')
      fetcher = instance_double(SchoolTermRecoveryScoresFetcher)
      allow(SchoolTermRecoveryScoresFetcher).to receive(:new).and_return(fetcher)
      allow(fetcher).to receive(:score_for) do |_student_id, step|
        step&.step_number == 2 ? 6.0 : nil
      end
      allow_any_instance_of(described_class).to receive(:load_final_recovery_scores).and_return(student_id => 5.0)

      text = pdf_text(build_report(classroom, discipline, enrollments))

      expect(text).to include('4,5')
      expect(text).to include('Reprovado')
      expect(text).not_to include('Cursando')
    end
  end

  describe 'série na turma multisseriada' do
    let(:discipline) { create(:discipline) }

    def classroom_with_steps
      create(:classroom, :with_classroom_semester_steps, year: Date.current.year)
    end

    def enroll_student(classrooms_grade, name)
      student = create(:student, name: name)
      enrollment = create(:student_enrollment, student: student)
      create(
        :student_enrollment_classroom,
        classrooms_grade: classrooms_grade,
        student_enrollment: enrollment
      )
      enrollment
    end

    before do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(false)
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(7.0)
    end

    it 'mostra a série do aluno no canto do nome' do
      classroom = classroom_with_steps
      sexta = create(:grade, description: '6 Ano Multisseriada')
      setima = create(:grade, description: '7 Ano Multisseriada')
      sexta_grade = create(:classrooms_grade, classroom: classroom, grade: sexta)
      create(:classrooms_grade, classroom: classroom, grade: setima)
      enrollment = enroll_student(sexta_grade, 'Aluno Da Sexta')

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Aluno Da Sexta')
      expect(text).to include('6 Ano')
      expect(text).to include('Multisseriada')
      expect(text).not_to include('7 Ano')
    end

    it 'mostra a série também na folha com recuperação semestral' do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(true)
      classroom = classroom_with_steps
      sexta = create(:grade, description: '6 Ano Multisseriada')
      setima = create(:grade, description: '7 Ano Multisseriada')
      sexta_grade = create(:classrooms_grade, classroom: classroom, grade: sexta)
      create(:classrooms_grade, classroom: classroom, grade: setima)
      enrollment = enroll_student(sexta_grade, 'Aluno Da Sexta')

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Semestr')
      expect(text).to include('6 Ano')
      expect(text).to include('Multisseriada')
    end

    it 'omite a série quando a turma tem uma série só' do
      classroom = classroom_with_steps
      grade = create(:grade, description: 'Serie Unica Oculta')
      classrooms_grade = create(:classrooms_grade, classroom: classroom, grade: grade)
      enrollment = enroll_student(classrooms_grade, 'Aluno Serie Unica')

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Aluno Serie Unica')
      expect(text).not_to include('Serie Unica Oculta')
    end
  end

  describe 'situação da disciplina' do
    let(:discipline) { create(:discipline) }

    def classroom_with_steps
      create(:classroom, :with_classroom_semester_steps, year: Date.current.year)
    end

    def enroll(classroom, status)
      classrooms_grade = create(:classrooms_grade, classroom: classroom)
      student = create(:student, name: 'Aluno Da Disciplina')
      enrollment = create(:student_enrollment, student: student, status: status)
      create(
        :student_enrollment_classroom,
        classrooms_grade: classrooms_grade,
        student_enrollment: enrollment
      )
      enrollment
    end

    before do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(false)
    end

    it 'mostra aprovado pela média da disciplina quando a matrícula está reprovada' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      enrollment = enroll(classroom, StudentEnrollmentStatus::REPPROVED)

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Aprovado')
      expect(text).not_to include('Reprovado')
    end

    it 'mostra reprovado pela média da disciplina quando a matrícula está aprovada' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(3.0)
      classroom = classroom_with_steps
      enrollment = enroll(classroom, StudentEnrollmentStatus::APPROVED)

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Reprovado')
    end

    it 'mantém cursando antes do início da última etapa' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(
        start_at: Date.current + 1,
        end_at: Date.current + 30
      )
      enrollment = enroll(classroom, StudentEnrollmentStatus::STUDYING)

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Cursando')
      expect(text).not_to include('Aprovado')
    end

    it 'define a situação pela fórmula mesmo com o i-educar ainda no status antigo' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(4.0)
      classroom = classroom_with_steps
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
      enrollment = enroll(classroom, StudentEnrollmentStatus::STUDYING)
      classroom.classrooms_grades.first.exam_rule.update!(
        recovery_type: RecoveryTypes::PARALLEL,
        average_for_promotion: 6.0
      )
      enrollment.update!(api_code: '99')
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Aprovado após exame')

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Em exame')
      expect(text).not_to include('Aprovado após exame')
    end

    it 'mostra remanejado na turma de origem quando a matrícula segue aprovada' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      enrollment = enroll(classroom, StudentEnrollmentStatus::APPROVED)
      enrollment.student.update!(name: 'Aluno Remanejado')
      origin_link = enrollment.student_enrollment_classrooms.first
      left_at = classroom.calendar.classroom_steps.first.start_at.to_date + 15.days
      origin_link.update!(left_at: left_at.to_s)
      destination = create(:classroom, year: classroom.year, unity: classroom.unity)
      destination_grade = create(:classrooms_grade, classroom: destination)
      create(
        :student_enrollment_classroom,
        classrooms_grade: destination_grade,
        student_enrollment: enrollment,
        joined_at: left_at.to_s,
        left_at: ''
      )

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Aluno Remanejado')
      expect(text).to include('Remanejado')
      expect(text).not_to include('Aprovado')
    end

    it 'mostra transferido na escola em que a matrícula foi encerrada' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      enrollment = enroll(classroom, StudentEnrollmentStatus::TRANSFERRED)
      enrollment.update!(api_code: '99')
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Transferido')

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Transferido')
      expect(text).not_to include('Cursando')
    end

    it 'mostra aprovado pela fórmula depois do início da última etapa' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
      enrollment = enroll(classroom, StudentEnrollmentStatus::STUDYING)

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Aprovado')
      expect(text).not_to include('Cursando')
      expect(text).not_to include('envio das notas ao i-Educar ainda não terminou')
    end

    it 'omite o aviso de envio antes do início da última etapa' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(
        start_at: Date.current + 1,
        end_at: Date.current + 30
      )
      enrollment = enroll(classroom, StudentEnrollmentStatus::STUDYING)

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Cursando')
      expect(text).not_to include('Cursando*')
      expect(text).not_to include('envio das notas ao i-Educar ainda não terminou')
    end

    it 'omite o aviso de envio quando a situação já foi atualizada' do
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
      enrollment = enroll(classroom, StudentEnrollmentStatus::STUDYING)
      enrollment.update!(api_code: '99')
      allow(StudentDisciplineSituationFromIeducarFetcher).to receive(:by_enrollment).and_return('99' => 'Aprovado')

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Aprovado')
      expect(text).not_to include('envio das notas ao i-Educar ainda não terminou')
    end

    it 'mostra aprovado pela fórmula também na folha com recuperação semestral' do
      allow(GeneralConfiguration).to receive(:semestral_recovery?).and_return(true)
      allow_any_instance_of(StudentAverageCalculator).to receive(:calculate).and_return(8.0)
      classroom = classroom_with_steps
      classroom.calendar.classroom_steps.max_by(&:step_number).update_columns(start_at: Date.current)
      enrollment = enroll(classroom, StudentEnrollmentStatus::STUDYING)

      text = pdf_text(build_report(classroom, discipline, [enrollment]))

      expect(text).to include('Semestr')
      expect(text).to include('Aprovado')
      expect(text).not_to include('Cursando')
    end
  end
end

