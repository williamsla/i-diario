class OldStepsConceptualValuesFetcher
  def initialize(classroom, student, current_step)
    @classroom = classroom
    @student = student
    @current_step = current_step
  end

  def fetch
    old_steps.map do |step|
      {
        description: "#{step}",
        values: values_by_step(step)
      }
    end
  end

  private

  def values_by_step(step)
    conceptual_exam_values = ConceptualExamValue.joins(:conceptual_exam)
      .merge(
        ConceptualExam.where(student_id: @student.id)
                      .by_classroom(@classroom.id)
                      .by_step_id(@classroom, step.id)
      )

    values = {}
    conceptual_exam_values.ordered.each do |value|
      values["#{value.discipline_id}"] = rounding_table_value_of(value.value)
    end
    append_remote_values(values, step)
    values
  end

  def append_remote_values(values, step)
    StudentStepConcept.where(
      student_id: @student.id,
      classroom_id: @classroom.id,
      step_number: step.step_number,
      year: @classroom.year,
      source: StudentStepConcept::SOURCE_IEDUCAR
    ).each do |record|
      key = record.discipline_id.to_s
      values[key] = rounding_table_value_of(record.value) if values[key].blank?
    end
  rescue StandardError
    values
  end

  def old_steps
    @old_steps ||= StepsFetcher.new(@classroom).old_steps(@current_step.step_number)
  end

  def rounding_table_value_of(value)
    found = ConceptValueMatcher.find(rounding_table, value)
    return found.to_s if found

    ConceptValueMatcher.canonical(value) || value.to_s
  end

  def rounding_table
    @rounding_table ||= ExamRuleFetcher.fetch(@classroom, @student).try(:conceptual_rounding_table)
  end
end
