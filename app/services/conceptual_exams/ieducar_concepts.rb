# frozen_string_literal: true

module ConceptualExams
  # Conceito da etapa no i-Educar para quem chegou na turma depois do fim da etapa.
  # O lançamento do professor continua em ConceptualExamValue.
  class IeducarConcepts
    def initialize(classroom:, step:, reference_date: nil, note: nil)
      @classroom = classroom
      @step = step
      @reference_date = (reference_date.presence || step.end_at).to_date
      @note = note
    end

    def joined_after_step?(student)
      secs = classroom_secs_for(student)
      return false if secs.blank?
      return false if secs.any? { |sec| joined_on_or_before_cutoff?(sec) }

      secs.any? { |sec| joined_after_cutoff?(sec) }
    end

    def joined_after_ids(students)
      Array(students).select { |student| joined_after_step?(student) }.map(&:id)
    rescue StandardError => error
      log_error(error)
      []
    end

    def local_values(student)
      return {} if student.blank?

      scope = ConceptualExam.by_classroom(classroom.id).where(student_id: student.id)
      scope = scope.where(step_number: step.step_number) unless annual?
      ConceptualExamValue.where(conceptual_exam_id: scope.select(:id)).each_with_object({}) do |record, values|
        values[record.discipline_id] = record.value
      end
    end

    def sync_student(student:, discipline_ids:, local_values: {}, exempted_ids: [])
      return {} if student.blank? || !joined_after_step?(student)

      exempted = Array(exempted_ids).map(&:to_i)
      labels = {}
      Array(discipline_ids).each do |discipline_id|
        discipline_id = discipline_id.to_i
        next if exempted.include?(discipline_id)
        next if value_present?(local_values, discipline_id)

        raw = persist_lookup(student, discipline_id)
        label = label_for(student, raw)
        labels[discipline_id] = label if label.present?
      end
      labels
    rescue StandardError => error
      log_error(error)
      {}
    end

    def self.sync_previous_steps!(classroom:, student:, current_step:, discipline_ids:)
      return if classroom.blank? || student.blank? || current_step.blank?

      StepsFetcher.new(classroom).old_steps(current_step.step_number).each do |old_step|
        concepts = new(classroom: classroom, step: old_step)
        concepts.sync_student(
          student: student,
          discipline_ids: discipline_ids,
          local_values: concepts.local_values(student)
        )
      end
      nil
    rescue StandardError => error
      Rails.logger.error("Erro ao buscar conceito do i-Educar: #{error.message}")
      nil
    end

    def sync_launch!(students:)
      result = {}
      Array(students).each do |student|
        next unless joined_after_step?(student)

        context = yield(student)
        labels = sync_student(
          student: student,
          discipline_ids: context[:discipline_ids],
          local_values: context[:local_values] || {},
          exempted_ids: context[:exempted_ids] || []
        )
        labels.each do |discipline_id, label|
          result[[student.id, discipline_id]] = label
        end
      end
      result
    rescue StandardError => error
      log_error(error)
      {}
    end

    # Consulta o i-Educar só para quem chegou depois do fim da etapa e ainda
    # não tem conceito nesta turma. Conceito já gravado não gera nova consulta.
    def ensure_for_report!(students:, discipline_ids:, local_value_for:)
      diary_ids = diary_student_ids(students)
      Array(students).each do |student|
        next unless joined_after_step?(student)
        next if diary_ids.include?(student.id)

        Array(discipline_ids).each do |discipline_id|
          next if local_value_for.call(student, discipline_id).present?
          next if stored_value(student, discipline_id).present?

          persist_lookup(student, discipline_id)
        end
      end
      nil
    rescue StandardError => error
      log_error(error)
      nil
    end

    private

    attr_reader :classroom, :step, :reference_date

    def note
      @note ||= AvaliationBatchGrades::IeducarNote.new
    end

    def joined_on_or_before_cutoff?(sec)
      joined = parse_date(sec.joined_at)
      joined.present? && joined <= reference_date
    end

    def joined_after_cutoff?(sec)
      joined = parse_date(sec.joined_at)
      joined.present? && joined > reference_date
    end

    def persist_lookup(student, discipline_id)
      stored = stored_value(student, discipline_id)
      return stored if stored.present?

      discipline = discipline_for(discipline_id)
      return stored if discipline.blank? || discipline.api_code.blank?

      lookup = note.concept_lookup_for_student(
        student: student,
        classroom_enrollment_ids: enrollment_ids_for(student),
        year: classroom.year,
        discipline_api_code: discipline.api_code,
        step_number: step.step_number,
        classroom_code: classroom.api_code,
        step: step,
        classroom: classroom
      )
      if lookup.found?
        StudentStepConcept.keep_ieducar!(
          student: student,
          classroom: classroom,
          discipline: discipline,
          step: step,
          value: lookup.score
        )
      elsif lookup.absent?
        StudentStepConcept.remove_ieducar!(
          student: student,
          classroom: classroom,
          discipline: discipline,
          step: step
        )
      else
        stored_value(student, discipline_id)
      end
    rescue StandardError => error
      log_error(error)
      stored_value(student, discipline_id)
    end

    def stored_value(student, discipline_id)
      StudentStepConcept.raw_for(
        student: student,
        classroom: classroom,
        discipline_id: discipline_id,
        step: step
      )
    rescue StandardError
      nil
    end

    def diary_student_ids(students)
      ids = Array(students).map(&:id)
      return Set.new if ids.empty?

      ConceptualExam.by_classroom(classroom.id)
                    .where(student_id: ids)
                    .joins(:conceptual_exam_values)
                    .where("conceptual_exam_values.value IS NOT NULL AND conceptual_exam_values.value <> ''")
                    .distinct
                    .pluck(:student_id)
                    .to_set
    end

    def label_for(student, raw)
      return if raw.blank?

      table = ExamRuleFetcher.fetch(classroom, student).try(:conceptual_rounding_table)
      ConceptValueMatcher.display(table, raw).presence || raw.to_s
    rescue StandardError
      raw.to_s
    end

    def value_present?(local_values, discipline_id)
      local_values[discipline_id].present? || local_values[discipline_id.to_s].present?
    end

    def discipline_for(id)
      id = id.to_i
      @disciplines_by_id ||= {}
      return @disciplines_by_id[id] if @disciplines_by_id.key?(id)

      @disciplines_by_id[id] = Discipline.find_by(id: id)
    end

    def enrollment_ids_for(student)
      classroom_secs_for(student).map(&:student_enrollment_id).uniq
    end

    def classroom_secs_for(student)
      classroom_secs.select { |sec| sec.student_enrollment.try(:student_id) == student.id }
    end

    def classroom_secs
      @classroom_secs ||= begin
        linked = StudentEnrollmentClassroom
                 .by_classroom(classroom.id)
                 .includes(:classrooms_grade, student_enrollment: :student)
                 .to_a
        unlinked = if classroom.api_code.present?
                     StudentEnrollmentClassroom
                       .where(classroom_code: classroom.api_code, classrooms_grade_id: nil)
                       .includes(:classrooms_grade, student_enrollment: :student)
                       .to_a
                   else
                     []
                   end
        (linked + unlinked).uniq(&:id)
      end
    end

    def annual?
      GeneralConfiguration.annual_conceptual_evaluation?
    end

    def parse_date(value)
      return if value.blank?

      value.to_date
    rescue ArgumentError, TypeError
      nil
    end

    def log_error(error)
      Rails.logger.error("Erro ao buscar conceito do i-Educar: #{error.message}")
    end
  end
end
