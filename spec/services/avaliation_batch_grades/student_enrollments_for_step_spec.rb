require 'rails_helper'

RSpec.describe AvaliationBatchGrades::StudentEnrollmentsForStep, type: :service do
  let(:year) { Date.current.year }
  let(:unity) { create(:unity) }
  let(:school_calendar) { create(:school_calendar, unity: unity, year: year) }
  let(:discipline) { create(:discipline) }
  let(:old_classroom) do
    create(
      :classroom,
      :with_classroom_four_bimester_steps,
      unity: unity,
      year: year,
      school_calendar: school_calendar
    )
  end
  let(:new_classroom) { create(:classroom, unity: unity, year: year) }
  let(:old_classrooms_grade) { create(:classrooms_grade, :score_type_numeric, classroom: old_classroom) }
  let(:new_classrooms_grade) { create(:classrooms_grade, :score_type_numeric, classroom: new_classroom) }
  let(:steps) { StepsFetcher.new(old_classroom).steps }

  def student_ids_for(step)
    probe = Class.new do
      include AvaliationBatchGrades::StudentEnrollmentsForStep

      def initialize(classroom, discipline, step)
        @classroom = classroom
        @discipline = discipline
        @step = step
      end

      def ids
        batch_student_enrollments.map(&:student_id)
      end

      private

      attr_reader :classroom, :discipline, :step
    end

    probe.new(old_classroom, discipline, step).ids
  end

  def step_probe(step)
    probe = Class.new do
      include AvaliationBatchGrades::StudentEnrollmentsForStep

      def initialize(classroom, discipline, step)
        @classroom = classroom
        @discipline = discipline
        @step = step
      end

      def active_for(enrollment)
        student_active_in_step?(enrollment)
      end

      def message_for(enrollment)
        batch_student_status_message(enrollment, student_active_in_step?(enrollment))
      end

      private

      attr_reader :classroom, :discipline, :step
    end

    probe.new(old_classroom, discipline, step)
  end

  def create_enrollment_in(classrooms_grade, student_enrollment, joined_at:, left_at:)
    create(
      :student_enrollment_classroom,
      classrooms_grade: classrooms_grade,
      student_enrollment: student_enrollment,
      joined_at: joined_at,
      left_at: left_at,
      classroom_code: classrooms_grade.classroom.api_code
    )
  end

  describe 'aluno remanejado na turma de origem' do
    let(:student) { create(:student) }
    let(:student_enrollment) { create(:student_enrollment, student: student) }
    let(:staying_student) { create(:student) }
    let(:staying_enrollment) { create(:student_enrollment, student: staying_student) }
    let(:left_at) { steps.first.start_at.to_date + 20.days }

    before do
      create_enrollment_in(
        old_classrooms_grade,
        staying_enrollment,
        joined_at: "#{year}-01-01",
        left_at: ''
      )
    end

    context 'quando saiu no meio da primeira etapa' do
      before do
        create_enrollment_in(
          old_classrooms_grade,
          student_enrollment,
          joined_at: "#{year}-01-01",
          left_at: left_at.to_s
        )
        create_enrollment_in(
          new_classrooms_grade,
          student_enrollment,
          joined_at: left_at.to_s,
          left_at: ''
        )
      end

      it 'mantém o aluno na etapa em que estudou e nas etapas seguintes' do
        expect(student_ids_for(steps.first)).to include(student.id, staying_student.id)

        steps.to_a.drop(1).each do |step|
          expect(student_ids_for(step)).to include(student.id, staying_student.id)
        end
      end

      it 'não marca transferência quando a saída está dentro da etapa' do
        probe = step_probe(steps.first)

        expect(probe.active_for(student_enrollment)).to eq(true)
        expect(probe.message_for(student_enrollment)).to be_nil
      end
    end

    context 'quando a matrícula da turma antiga ficou inativa' do
      before do
        student_enrollment.update!(active: 0)
        create_enrollment_in(
          old_classrooms_grade,
          student_enrollment,
          joined_at: "#{year}-01-01",
          left_at: left_at.to_s
        )
        create_enrollment_in(
          new_classrooms_grade,
          student_enrollment,
          joined_at: left_at.to_s,
          left_at: ''
        )
      end

      it 'mantém o aluno nas etapas seguintes mesmo com a matrícula antiga inativa' do
        expect(student_ids_for(steps.first)).to include(student.id)
        expect(student_ids_for(steps.to_a[1])).to include(student.id)
      end
    end

    context 'quando a matrícula duplicada foi desativada' do
      let(:duplicate_enrollment) { create(:student_enrollment, student: student, active: 0) }

      before do
        create_enrollment_in(
          old_classrooms_grade,
          duplicate_enrollment,
          joined_at: "#{year}-01-01",
          left_at: left_at.to_s
        )
        create_enrollment_in(
          old_classrooms_grade,
          student_enrollment,
          joined_at: "#{year}-01-01",
          left_at: ''
        )
      end

      it 'considera só a enturmação ativa e não mostra a saída da duplicata' do
        create_enrollment_in(
          new_classrooms_grade,
          duplicate_enrollment,
          joined_at: left_at.to_s,
          left_at: ''
        )

        steps.each do |step|
          probe = step_probe(step)

          expect(student_ids_for(step)).to include(student.id)
          expect(probe.active_for(student_enrollment)).to eq(true)
          expect(probe.message_for(student_enrollment)).to be_nil
        end
      end
    end

    context 'quando a turma antiga ficou sem data de saída' do
      before do
        create_enrollment_in(
          old_classrooms_grade,
          student_enrollment,
          joined_at: "#{year}-01-01",
          left_at: ''
        )
        create_enrollment_in(
          new_classrooms_grade,
          student_enrollment,
          joined_at: left_at.to_s,
          left_at: ''
        )
      end

      it 'usa a entrada na turma nova como saída e mantém o aluno nas etapas seguintes' do
        expect(student_ids_for(steps.first)).to include(student.id)

        steps.to_a.drop(1).each do |step|
          expect(student_ids_for(step)).to include(student.id)
        end
      end
    end
  end
end
