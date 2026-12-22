class OldStepsConceptualValuesController < ApplicationController
  respond_to :json

  def index
    classroom = Classroom.find(params[:classroom_id])
    student = Student.find(params[:student_id])
    step = StepsFetcher.new(classroom).step_by_id(params[:step_id])
    return render(json: { old_steps_conceptual_values: [] }) if step.blank?

    ConceptualExams::IeducarConcepts.sync_previous_steps!(
      classroom: classroom,
      student: student,
      current_step: step,
      discipline_ids: discipline_ids_for(classroom)
    )

    render(
      json: {
        old_steps_conceptual_values: OldStepsConceptualValuesFetcher.new(classroom, student, step).fetch
      }
    )
  end

  private

  def discipline_ids_for(classroom)
    return [] if classroom.blank? || current_teacher_id.blank?

    TeacherDisciplineClassroom
      .by_classroom(classroom.id)
      .by_teacher_id(current_teacher_id)
      .by_year(classroom.year)
      .pluck(:discipline_id)
      .uniq
  end
end
