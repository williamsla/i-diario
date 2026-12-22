# frozen_string_literal: true

module AvaliationBatchGrades
  # Alunos da turma/disciplina na etapa.
  # Entra quem já estava na turma antes da etapa, mesmo que tenha saído,
  # e quem chegou depois que a etapa acabou.
  # "Ativo" = cursou algum dia da etapa.
  module StudentEnrollmentsForStep
    extend ActiveSupport::Concern

    private

    def batch_student_enrollments
      (enrollments_joined_by_step_end + enrollments_joined_after_step).uniq(&:student_id)
    end

    # Quem entrou na turma até o fim da etapa continua nas etapas seguintes,
    # mesmo que a saída tenha sido antes desta etapa.
    def enrollments_joined_by_step_end
      student_enrollments_by_date_range(classroom_first_day, step.end_at)
    end

    def enrollments_joined_after_step
      after = step.end_at.to_date + 1.day
      year_end = classroom_calendar_last_day
      return [] if after > year_end

      student_enrollments_by_date_range(after, year_end)
    end

    def student_enrollments_by_date_range(start_at, end_at)
      listed = Array(listed_student_enrollments(start_at, end_at))
      # Saída em branco com enturmação seguinte não deve manter o aluno nas etapas
      # posteriores. A listagem padrão trata left_at vazio como "ainda na turma".
      listed = listed.reject { |enrollment| relocated_without_exit_date?(enrollment, start_at) }

      # A listagem padrão exige matrícula ativa e data de saída gravada.
      # No remanejamento a matrícula antiga pode ficar inativa, ou a saída só
      # existe na enturmação seguinte. Quem estudou na turma neste intervalo continua.
      present = enrollments_present_in_period(start_at, end_at)
      sort_enrollments((listed + present).uniq(&:id))
    end

    def classroom_calendar_last_day
      return enrollment_cache.classroom_calendar_last_day if enrollment_cache

      @classroom_calendar_last_day ||= begin
        calendar = StepsFetcher.new(classroom_record).school_calendar
        last_step = calendar.steps.reorder(start_at: :desc).first if calendar
        last_step.try(:end_at).try(:to_date) || Date.new(classroom_record.year, 12, 31)
      end
    end

    def classroom_first_day
      return enrollment_cache.classroom_first_day if enrollment_cache

      @classroom_first_day ||= begin
        first_step = StepsFetcher.new(classroom_record).steps.first
        (first_step && first_step.start_at.to_date) || Date.new(classroom_record.year, 1, 1)
      end
    end

    def classroom_record
      return enrollment_cache.classroom_record if enrollment_cache

      @classroom_record ||= classroom.is_a?(Classroom) ? classroom : Classroom.find(classroom)
    end

    def student_active_in_step?(student_enrollment)
      student_active_in_step_by_student_id?(student_enrollment.student_id)
    end

    def student_active_in_step_by_student_id?(student_id)
      student_attended_step_by_student_id?(student_id)
    end

    def student_attended_step?(student_enrollment)
      student_attended_step_by_student_id?(student_enrollment.student_id)
    end

    def student_attended_step_by_student_id?(student_id)
      classroom_secs_for_student(student_id).any? { |sec|
        overlaps_period?(sec, step.start_at, step.end_at)
      }
    end

    def student_can_unlock_notes?(student_enrollment)
      student_can_unlock_notes_by_student_id?(student_enrollment.student_id)
    end

    def student_can_unlock_notes_by_student_id?(student_id)
      return false if student_active_in_step_by_student_id?(student_id)

      classroom_secs_for_student(student_id).any?
    end

    def student_joined_after_step_by_student_id?(student_id)
      after = step.end_at.to_date + 1.day
      year_end = classroom_calendar_last_day
      return false if after > year_end

      classroom_secs_for_student(student_id).any? { |sec| overlaps_period?(sec, after, year_end) }
    end

    def enrollments_present_in_period(start_at, end_at)
      classroom_enrollment_classrooms.select { |sec|
        numeric_enrollment_classroom?(sec) && overlaps_period?(sec, start_at, end_at)
      }.map(&:student_enrollment).compact.uniq(&:id)
    end

    def classroom_enrollment_classrooms
      @classroom_enrollment_classrooms ||= begin
        secs = if enrollment_cache
          enrollment_cache.enrollment_classrooms.select { |sec| enrollment_classroom_for_discipline?(sec) }
        else
          linked = StudentEnrollmentClassroom
            .by_classroom(classroom_id)
            .joins(student_enrollment: :student)
            .merge(StudentEnrollment.kept)
            .by_discipline(discipline_id)
            .includes(:classrooms_grade, student_enrollment: [:student, :dependences])
            .to_a

          unlinked = if classroom_api_code.present?
            StudentEnrollmentClassroom
              .where(classroom_code: classroom_api_code, classrooms_grade_id: nil)
              .joins(student_enrollment: :student)
              .by_discipline(discipline_id)
              .includes(student_enrollment: [:student, :dependences])
              .to_a
          else
            []
          end

          preload_exam_rules(linked)
          (linked + unlinked).uniq(&:id)
        end

        prefer_current_classroom_links(secs)
      end
    end

    # Duplicata do início do ano: a matrícula desativada guarda saída em 26/02.
    # Se o aluno tem enturmação ativa nesta turma, ela é a única considerada.
    def prefer_current_classroom_links(secs)
      secs.group_by { |sec| sec.student_enrollment.try(:student_id) }.flat_map do |_student_id, student_secs|
        active_links = student_secs.select { |sec| enrollment_active?(sec) && enrollment_kept?(sec) }
        open_links = active_links.select { |sec| parse_date(sec.left_at).blank? }
        open_links.presence || active_links.presence || student_secs
      end
    end

    def enrollment_active?(sec)
      sec.student_enrollment.try(:active).to_s == IeducarBooleanState::ACTIVE.to_s
    end

    def enrollment_kept?(sec)
      enrollment = sec.student_enrollment
      enrollment.present? && enrollment.discarded_at.blank?
    end

    def sibling_enrollment_classrooms
      @sibling_enrollment_classrooms ||= begin
        ids = classroom_enrollment_classrooms.map(&:student_enrollment_id).uniq
        if ids.blank?
          []
        elsif enrollment_cache
          enrollment_cache.sibling_enrollment_classrooms.select { |sec| ids.include?(sec.student_enrollment_id) }
        else
          StudentEnrollmentClassroom
            .where(student_enrollment_id: ids)
            .includes(:classrooms_grade)
            .to_a
        end
      end
    end

    def relocated_without_exit_date?(enrollment, start_at)
      secs = classroom_secs_by_enrollment_id[enrollment.id] || []
      return false if secs.blank?

      secs.all? { |sec|
        parse_date(sec.left_at).blank? &&
          (left = effective_left_at(sec)).present? &&
          left < start_at.to_date
      }
    end

    def classroom_secs_for_student(student_id)
      classroom_secs_by_student_id[student_id] || []
    end

    def overlaps_period?(sec, start_at, end_at)
      start_date = start_at.to_date
      end_date = end_at.to_date
      joined = parse_date(sec.joined_at)
      return false if joined.blank? || joined > end_date

      left = effective_left_at(sec)
      return false if left.present? && left == joined
      return true if left.blank?

      left >= start_date
    end

    # Matrícula ativa sem data de saída permanece na turma.
    # A enturmação duplicada de 26/02 não pode encerrar esse vínculo.
    def effective_left_at(sec)
      recorded = parse_date(sec.left_at)
      return recorded if recorded.present?
      return if enrollment_active?(sec) && enrollment_kept?(sec)

      inferred_left_at(sec)
    end

    def inferred_left_at(sec)
      joined = parse_date(sec.joined_at)
      return if joined.blank?

      sibling_enrollment_classrooms.map { |other|
        next if other.id == sec.id
        next if same_classroom?(other)
        next unless other.student_enrollment_id == sec.student_enrollment_id
        next unless enrollment_kept?(other)

        other_joined = parse_date(other.joined_at)
        other_joined if other_joined && other_joined > joined
      }.compact.min
    end

    def same_classroom?(sec)
      grade_classroom_id = sec.classrooms_grade.try(:classroom_id)
      return true if grade_classroom_id.present? && grade_classroom_id.to_i == classroom_id.to_i

      code = sec.classroom_code.to_s
      code.present? && code == classroom_api_code
    end

    def numeric_enrollment_classroom?(sec)
      exam_rule = exam_rule_for(sec)
      if exam_rule.blank?
        return sec.classrooms_grade_id.blank? && classroom_has_numeric_grade?
      end

      [ScoreTypes::NUMERIC, ScoreTypes::NUMERIC_AND_CONCEPT].include?(exam_rule.score_type)
    end

    def exam_rule_for(sec)
      exam_rule = sec.classrooms_grade.try(:exam_rule)
      student = sec.student_enrollment.try(:student)
      if student.try(:uses_differentiated_exam_rule)
        exam_rule = exam_rule.try(:differentiated_exam_rule) || exam_rule
      end
      exam_rule
    end

    def classroom_has_numeric_grade?
      return enrollment_cache.classroom_has_numeric_grade? if enrollment_cache
      return @classroom_has_numeric_grade if defined?(@classroom_has_numeric_grade)

      @classroom_has_numeric_grade = classroom_record.classrooms_grades.includes(:exam_rule).any? { |grade|
        score_type = grade.exam_rule.try(:score_type)
        [ScoreTypes::NUMERIC, ScoreTypes::NUMERIC_AND_CONCEPT].include?(score_type)
      }
    end

    def sort_enrollments(enrollments)
      enrollments.sort_by { |enrollment|
        sec = representative_sec(enrollment)
        [sec.try(:sequence).to_i, enrollment.student.try(:name).to_s, enrollment.id.to_i]
      }
    end

    def representative_sec(enrollment)
      secs = classroom_secs_by_enrollment_id[enrollment.id] || []
      secs.find { |sec| overlaps_period?(sec, step.start_at, step.end_at) } ||
        secs.max_by { |sec| [parse_date(sec.joined_at) || Date.new(1, 1, 1), sec.id.to_i] }
    end

    def classroom_id
      return enrollment_cache.classroom_id if enrollment_cache

      @classroom_id ||= classroom.is_a?(Classroom) ? classroom.id : classroom
    end

    def classroom_api_code
      return enrollment_cache.classroom_api_code if enrollment_cache

      @classroom_api_code ||= classroom_record.api_code.to_s
    end

    def enrollment_cache
      @enrollment_cache
    end

    def listed_student_enrollments(start_at, end_at)
      if enrollment_cache
        enrollment_cache.student_enrollments(
          discipline: discipline,
          start_at: start_at,
          end_at: end_at
        )
      else
        StudentEnrollmentsList.new(
          classroom: classroom,
          discipline: discipline,
          start_at: start_at,
          end_at: end_at,
          score_type: StudentEnrollmentScoreTypeFilters::NUMERIC,
          search_type: :by_date_range
        ).student_enrollments
      end
    end

    def enrollment_classroom_for_discipline?(sec)
      return true if discipline_id.blank?

      dependences = sec.student_enrollment.try(:dependences) || []
      dependences.blank? || dependences.any? { |dependence| dependence.discipline_id.to_i == discipline_id.to_i }
    end

    def classroom_secs_by_student_id
      @classroom_secs_by_student_id ||= classroom_enrollment_classrooms.group_by { |sec|
        sec.student_enrollment.try(:student_id)
      }
    end

    def classroom_secs_by_enrollment_id
      @classroom_secs_by_enrollment_id ||= classroom_enrollment_classrooms.group_by(&:student_enrollment_id)
    end

    def preload_exam_rules(secs)
      grades = secs.map(&:classrooms_grade).compact.uniq
      return if grades.blank?

      ActiveRecord::Associations::Preloader.new.preload(grades, exam_rule: :differentiated_exam_rule)
    end

    def discipline_id
      discipline.respond_to?(:id) ? discipline.id : discipline
    end

    def parse_date(value)
      return if value.blank?

      value.to_date
    rescue ArgumentError, TypeError
      nil
    end

    def batch_student_display_name(enrollment, _active = nil)
      enrollment.student.name
    end

    def batch_student_left_at(enrollment)
      sec = representative_sec(enrollment)
      return if sec.blank?

      effective_left_at(sec)
    end

    def batch_student_joined_at(enrollment)
      sec = representative_sec(enrollment)
      return if sec.blank?

      parse_date(sec.joined_at)
    end

    def batch_student_status_message(enrollment, active)
      return nil if active

      left_at = batch_student_left_at(enrollment)
      joined_at = batch_student_joined_at(enrollment)
      step_end = step.end_at.to_date
      step_start = step.start_at.to_date

      if left_at.present? && left_at < step_start
        I18n.t(
          'avaliations.batch.transferred_on',
          date: I18n.l(left_at, format: :default)
        )
      elsif joined_at.present? && joined_at > step_end
        I18n.t(
          'avaliations.batch.joined_on',
          date: I18n.l(joined_at, format: :default)
        )
      else
        I18n.t('avaliations.batch.inactive_student_status')
      end
    end
  end
end
