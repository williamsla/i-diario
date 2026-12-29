# frozen_string_literal: true

# Alunos que a folha de médias já marca como Em exame.
# A recuperação final usa a mesma média e a mesma situação da impressão,
# mesmo quando o i-Educar ainda não gravou a situação de exame.
class StudentsInFinalRecoveryFromDiary
  def initialize(classroom, discipline)
    @classroom = classroom
    @discipline = discipline
  end

  def fetch
    return [] if classroom.blank? || discipline.blank? || steps.blank?

    enrollments.map { |enrollment| decorated_if_in_exam(enrollment) }.compact
  rescue StandardError => error
    Rails.logger.error(
      "Erro ao listar recuperação final pelo diário da turma #{classroom.try(:id)}: #{error.message}"
    )
    []
  end

  def unreachable_recovery?(student_id)
    return false if classroom.blank? || discipline.blank? || steps.blank? || student_id.blank?

    enrollment = enrollments.detect { |item| item.student_id == student_id.to_i }
    return false if enrollment.blank?

    situation_for(enrollment) == 'Reprovado'
  rescue StandardError => error
    Rails.logger.error(
      "Erro ao conferir recuperação inalcançável do aluno #{student_id}: #{error.message}"
    )
    false
  end

  private

  attr_reader :classroom, :discipline

  def decorated_if_in_exam(enrollment)
    student = enrollment.student
    return if student.blank?
    return if conceptual?(student)

    situation = situation_for(enrollment)
    return unless situation == 'Em exame'

    step_scores = step_scores_for(student)
    recoveries = recoveries_for(student)
    exam_rule = ExamRuleFetcher.fetch(classroom, student) || classroom.first_exam_rule

    decorated = StudentInFinalRecoveryDecorator.new(student)
    decorated.needed_score = needed_score_for(student, exam_rule, step_scores, recoveries)
    decorated
  end

  def situation_for(enrollment)
    student = enrollment.student
    return if student.blank?
    return if conceptual?(student)

    step_scores = step_scores_for(student)
    recoveries = recoveries_for(student)
    exam_rule = ExamRuleFetcher.fetch(classroom, student) || classroom.first_exam_rule
    final_average = FinalAverageCalculator.new(
      classroom: classroom,
      exam_rule: exam_rule,
      step_scores: step_scores,
      step_recoveries: recoveries,
      student_id: student.id,
      discipline_id: discipline.id,
      steps: steps
    ).final_average

    DiaryDisciplineSituation.label(
      student_enrollment: enrollment,
      classroom: classroom,
      steps: steps,
      final_average: final_average,
      final_recovery: final_recovery_score_for(student),
      step_scores: step_scores,
      step_recoveries: recoveries,
      discipline_id: discipline.id
    )
  end

  def needed_score_for(student, exam_rule, step_scores, recoveries)
    threshold = exam_rule.try(:average_for_promotion).to_f
    maximum = exam_rule.try(:final_recovery_maximum_score).to_f
    maximum = 10.0 if maximum <= 0
    increment = score_increment
    score = increment

    while score <= maximum + 0.0001
      result = FinalAverageCalculator.new(
        classroom: classroom,
        exam_rule: exam_rule,
        step_scores: step_scores,
        step_recoveries: recoveries,
        final_recovery: score,
        student_id: student.id,
        discipline_id: discipline.id,
        steps: steps
      ).final_average
      return score if result.to_f >= threshold && threshold.positive?

      score = (score + increment).round(decimal_places)
    end

    maximum
  end

  def step_scores_for(student)
    steps.map do |step|
      ClassCouncilAverageCalculator.new(
        student: student,
        classroom: classroom,
        discipline: discipline,
        step: step
      ).calculate
    end
  end

  def recoveries_for(student)
    steps.each_with_object({}) do |step, recoveries|
      recoveries[step.step_number] = recovery_scores.score_for(student.id, step)
    end
  end

  def recovery_scores
    @recovery_scores ||= SchoolTermRecoveryScoresFetcher.new(classroom, discipline, steps)
  end

  def final_recovery_score_for(student)
    final_recovery_scores[student.id]
  end

  def final_recovery_scores
    @final_recovery_scores ||= begin
      calendar_id = StepsFetcher.new(classroom).school_calendar.try(:id)
      if calendar_id.blank?
        {}
      else
        scores = {}
        FinalRecoveryDiaryRecord
          .joins(recovery_diary_record: :students)
          .where(recovery_diary_records: { classroom_id: classroom.id, discipline_id: discipline.id })
          .where(school_calendar_id: calendar_id)
          .includes(recovery_diary_record: :students)
          .each do |record|
            record.recovery_diary_record.students.each do |recovery_student|
              next if recovery_student.score.nil?
              next if scores.key?(recovery_student.student_id)

              scores[recovery_student.student_id] = recovery_student.score
            end
          end
        scores
      end
    end
  end

  def enrollments
    @enrollments ||= StudentEnrollmentsList.new(
      classroom: classroom.id,
      discipline: discipline.id,
      start_at: steps.first.start_at,
      end_at: steps.last.end_at,
      score_type: StudentEnrollmentScoreTypeFilters::NUMERIC,
      search_type: :by_date_range,
      show_inactive: false
    ).student_enrollments
  end

  def conceptual?(student)
    exam_rule = ExamRuleFetcher.fetch(classroom, student) || classroom.first_exam_rule
    exam_rule.present? && exam_rule.score_type == ScoreTypes::CONCEPT
  end

  def steps
    @steps ||= StepsFetcher.new(classroom).steps.to_a
  end

  def score_increment
    decimal_places <= 0 ? 1 : 0.1
  end

  def decimal_places
    @decimal_places ||= begin
      setting = TestSettingFetcher.current(classroom, steps.last)
      places = setting.try(:number_of_decimal_places)
      places.nil? ? 1 : places.to_i
    rescue StandardError
      1
    end
  end
end
