# frozen_string_literal: true

module ConceptualExams
  # Conceito da etapa no i-Educar para quem chegou na turma depois do fim da etapa.
  # O lançamento do professor continua em ConceptualExamValue.
  class IeducarConcepts
    def initialize(classroom:, step:, reference_date: nil, note: nil, classroom_secs: nil)
      @classroom = classroom
      @step = step
      @reference_date = (reference_date.presence || step.end_at).to_date
      @note = note
      @classroom_secs = classroom_secs
    end

    def self.load_classroom_secs(classroom)
      new(classroom: classroom, step: NullStep.new).send(:classroom_secs)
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

    # Consulta o i-Educar somente quando o aluno chegou depois do fim da etapa
    # e o i-Diário ainda não tem nota/conceito nessa etapa e disciplina.
    def ensure_for_report!(students:, discipline_ids:, local_value_for:)
      preload_local_values(students, discipline_ids)
      preload_stored_values(students, discipline_ids)
      Array(students).each do |student|
        next unless joined_after_step?(student)

        Array(discipline_ids).each do |discipline_id|
          next if local_concept_present?(student, discipline_id, local_value_for)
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
      return stored unless joined_after_step?(student)
      return stored if local_concept_present?(student, discipline_id)

      discipline = discipline_for(discipline_id)
      return stored if discipline.blank? || discipline.api_code.blank?

      lookup = note.concept_lookup_for_student(
        student: student,
        classroom_enrollment_ids: enrollment_ids_for(student),
        year: classroom.year,
        discipline_api_code: discipline.api_code,
        step_number: step.step_number,
        classroom_code: classroom.api_code,
        step: step
      )
      if lookup.found?
        value = StudentStepConcept.keep_ieducar!(
          student: student,
          classroom: classroom,
          discipline: discipline,
          step: step,
          value: lookup.score
        )
        remember_stored_value(student, discipline_id, value)
        value
      elsif lookup.absent?
        StudentStepConcept.remove_ieducar!(
          student: student,
          classroom: classroom,
          discipline: discipline,
          step: step
        )
        remember_stored_value(student, discipline_id, nil)
        nil
      else
        stored_value(student, discipline_id)
      end
    rescue StandardError => error
      log_error(error)
      stored_value(student, discipline_id)
    end

    def stored_value(student, discipline_id)
      key = [student.id, discipline_id.to_i]
      return @stored_values[key] if @stored_values&.key?(key)

      value = StudentStepConcept.raw_for(
        student: student,
        classroom: classroom,
        discipline_id: discipline_id,
        step: step
      )
      remember_stored_value(student, discipline_id, value)
      value
    rescue StandardError
      nil
    end

    def local_concept_present?(student, discipline_id, local_value_for = nil)
      return true if local_value_for && local_value_for.call(student, discipline_id).present?

      if @local_values
        return @local_values[[student.id, discipline_id.to_i]].present?
      end

      values = local_values(student)
      values[discipline_id.to_i].present? || values[discipline_id.to_s].present?
    end

    def preload_local_values(students, discipline_ids)
      @local_values = {}
      student_ids = Array(students).map(&:id)
      ids = Array(discipline_ids).map(&:to_i)
      return if student_ids.blank? || ids.blank?

      scope = ConceptualExam.by_classroom(classroom.id).where(student_id: student_ids)
      scope = scope.where(step_number: step.step_number) unless annual?
      ConceptualExamValue.joins(:conceptual_exam)
                         .where(conceptual_exam_id: scope.select(:id), discipline_id: ids)
                         .pluck('conceptual_exams.student_id', :discipline_id, :value)
                         .each do |student_id, discipline_id, value|
        @local_values[[student_id, discipline_id]] = value
      end
    rescue StandardError
      @local_values = {}
    end

    def preload_stored_values(students, discipline_ids)
      @stored_values ||= {}
      student_ids = Array(students).map(&:id)
      ids = Array(discipline_ids).map(&:to_i)
      return if student_ids.blank? || ids.blank?

      StudentStepConcept.where(
        classroom_id: classroom.id,
        student_id: student_ids,
        discipline_id: ids,
        step_number: step.step_number.to_i,
        year: classroom.year,
        source: StudentStepConcept::SOURCE_IEDUCAR
      ).each do |record|
        @stored_values[[record.student_id, record.discipline_id]] = record.value
      end

      student_ids.each do |student_id|
        ids.each do |discipline_id|
          @stored_values[[student_id, discipline_id]] ||= nil
        end
      end
    rescue StandardError
      @stored_values ||= {}
    end

    def remember_stored_value(student, discipline_id, value)
      @stored_values ||= {}
      @stored_values[[student.id, discipline_id.to_i]] = value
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

    class NullStep
      def end_at
        Date.current
      end

      def step_number
        0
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
