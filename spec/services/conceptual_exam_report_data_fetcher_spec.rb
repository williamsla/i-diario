require 'rails_helper'

RSpec.describe ConceptualExamReportDataFetcher, type: :service do
  let(:year) { Date.current.year }
  let(:unity) { create(:unity) }
  let(:classroom) do
    create(:classroom, :with_classroom_four_bimester_steps, unity: unity, year: year)
  end
  let(:classrooms_grade) { create(:classrooms_grade, :score_type_concept, classroom: classroom) }
  let(:steps) { StepsFetcher.new(classroom).steps }
  let(:first_step) { steps.first }
  let(:third_step) { steps.third }

  def enroll(student, joined_at:)
    create(
      :student_enrollment_classroom,
      classrooms_grade: classrooms_grade,
      student_enrollment: create(:student_enrollment, student: student, status: StudentEnrollmentStatus::STUDYING),
      joined_at: joined_at.to_date.to_s,
      left_at: ''
    )
  end

  def student_ids_for(step)
    described_class.new(
      classroom: classroom,
      step: step,
      teacher_id: nil
    ).call.students.map(&:id)
  end

  describe '#call' do
    let(:early_student) { create(:student, name: 'ALUNO DA PRIMEIRA ETAPA') }
    let(:late_student) { create(:student, name: 'DAVI LUCAS') }

    before do
      enroll(early_student, joined_at: "#{year}-01-01")
      enroll(late_student, joined_at: third_step.start_at)
    end

    it 'no modo anual lista quem chegou depois da 1ª etapa' do
      GeneralConfiguration.current.update!(annual_conceptual_evaluation: true)
      ReportQueryCache.clear!

      ids = student_ids_for(first_step)

      expect(ids).to include(early_student.id, late_student.id)
    end

    it 'fora do modo anual não lista na 1ª etapa quem só chegou na 3ª' do
      GeneralConfiguration.current.update!(annual_conceptual_evaluation: false)
      ReportQueryCache.clear!

      ids = student_ids_for(first_step)

      expect(ids).to include(early_student.id)
      expect(ids).not_to include(late_student.id)
    end
  end
end
