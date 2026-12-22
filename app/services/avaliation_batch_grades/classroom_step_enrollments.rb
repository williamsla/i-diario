# frozen_string_literal: true

module AvaliationBatchGrades
  # Carrega as enturmações da turma uma vez e reaproveita o resultado
  # em todas as disciplinas da etapa. O recorte por disciplina continua
  # o mesmo da listagem: sem dependência, ou com dependência na disciplina.
  class ClassroomStepEnrollments
    def initialize(classroom)
      @classroom = classroom
      @listed_enrollments = {}
      @dependence_discipline_ids = nil
    end

    def student_enrollments(discipline:, start_at:, end_at:, show_inactive: true)
      listed = classroom_enrollments(start_at, end_at, show_inactive)
      filtered = listed.select { |enrollment| enrollment_for_discipline?(enrollment, discipline) }
      return filtered if show_inactive_enrollments?

      filtered.select { |enrollment|
        enrollment_active_in_range?(enrollment, start_at, end_at) ||
          enrollment_displayable_as_inactive?(enrollment, discipline)
      }
    end

    def enrollment_classrooms
      @enrollment_classrooms ||= load_enrollment_classrooms
    end

    def sibling_enrollment_classrooms
      @sibling_enrollment_classrooms ||= load_sibling_enrollment_classrooms
    end

    def classroom_record
      @classroom_record ||= classroom.is_a?(Classroom) ? classroom : Classroom.find(classroom)
    end

    def classroom_id
      @classroom_id ||= classroom_record.id
    end

    def classroom_api_code
      @classroom_api_code ||= classroom_record.api_code.to_s
    end

    def classroom_first_day
      @classroom_first_day ||= begin
        first_step = steps_fetcher.steps.first
        (first_step && first_step.start_at.to_date) || Date.new(classroom_record.year, 1, 1)
      end
    end

    def classroom_calendar_last_day
      @classroom_calendar_last_day ||= begin
        calendar = steps_fetcher.school_calendar
        last_step = calendar.steps.reorder(start_at: :desc).first if calendar
        last_step.try(:end_at).try(:to_date) || Date.new(classroom_record.year, 12, 31)
      end
    end

    def classroom_has_numeric_grade?
      return @classroom_has_numeric_grade if defined?(@classroom_has_numeric_grade)

      @classroom_has_numeric_grade = classroom_record.classrooms_grades.includes(exam_rule: :differentiated_exam_rule).any? { |grade|
        score_type = grade.exam_rule.try(:score_type)
        [ScoreTypes::NUMERIC, ScoreTypes::NUMERIC_AND_CONCEPT].include?(score_type)
      }
    end

    private

    attr_reader :classroom

    def steps_fetcher
      @steps_fetcher ||= StepsFetcher.new(classroom_record)
    end

    def classroom_enrollments(start_at, end_at, show_inactive)
      key = [start_at.to_date, end_at.to_date, show_inactive]
      @listed_enrollments[key] ||= StudentEnrollmentsList.new(
        classroom: classroom,
        discipline: nil,
        start_at: start_at,
        end_at: end_at,
        score_type: StudentEnrollmentScoreTypeFilters::NUMERIC,
        search_type: :by_date_range,
        show_inactive: show_inactive
      ).student_enrollments.to_a
    end

    def enrollment_for_discipline?(enrollment, discipline)
      discipline_id = discipline.respond_to?(:id) ? discipline.id : discipline
      return true if discipline_id.blank?

      discipline_ids = dependence_discipline_ids[enrollment.id]
      discipline_ids.blank? || discipline_ids.include?(discipline_id.to_i)
    end

    def dependence_discipline_ids
      @dependence_discipline_ids ||= begin
        enrollment_ids = enrollment_classrooms.map(&:student_enrollment_id).uniq
        if enrollment_ids.blank?
          {}
        else
          StudentEnrollmentDependence
            .where(student_enrollment_id: enrollment_ids)
            .pluck(:student_enrollment_id, :discipline_id)
            .each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(enrollment_id, discipline_id), acc|
              acc[enrollment_id] << discipline_id.to_i
            end
        end
      end
    end

    def enrollment_active_in_range?(enrollment, start_at, end_at)
      StudentEnrollment.where(id: enrollment.id)
                       .by_classroom(classroom_id)
                       .by_date_range(start_at, end_at)
                       .active
                       .any?
    end

    def enrollment_displayable_as_inactive?(enrollment, discipline)
      StudentEnrollment.where(id: enrollment.id)
                       .by_classroom(classroom_id)
                       .by_discipline(discipline)
                       .active
                       .show_as_inactive
                       .any?
    end

    def show_inactive_enrollments?
      return @show_inactive_enrollments if defined?(@show_inactive_enrollments)

      @show_inactive_enrollments = GeneralConfiguration.first.show_inactive_enrollments
    end

    def load_enrollment_classrooms
      linked = StudentEnrollmentClassroom
        .by_classroom(classroom_id)
        .joins(student_enrollment: :student)
        .merge(StudentEnrollment.kept)
        .includes(:classrooms_grade, student_enrollment: [:student, :dependences])
        .to_a

      unlinked = if classroom_api_code.present?
        StudentEnrollmentClassroom
          .where(classroom_code: classroom_api_code, classrooms_grade_id: nil)
          .joins(student_enrollment: :student)
          .includes(student_enrollment: [:student, :dependences])
          .to_a
      else
        []
      end

      preload_exam_rules(linked)
      (linked + unlinked).uniq(&:id)
    end

    def preload_exam_rules(secs)
      grades = secs.map(&:classrooms_grade).compact.uniq
      return if grades.blank?

      ActiveRecord::Associations::Preloader.new.preload(grades, exam_rule: :differentiated_exam_rule)
    end

    def load_sibling_enrollment_classrooms
      ids = enrollment_classrooms.map(&:student_enrollment_id).uniq
      return [] if ids.blank?

      StudentEnrollmentClassroom
        .where(student_enrollment_id: ids)
        .includes(:classrooms_grade)
        .to_a
    end
  end
end
