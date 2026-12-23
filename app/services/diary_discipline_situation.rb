# Situação da disciplina na impressão, calculada no diário.
# A média já sai da fórmula da regra. Transferência e as demais saídas
# continuam as da matrícula.
class DiaryDisciplineSituation
  LABELS = {
    StudentEnrollmentStatus::APPROVED => 'Aprovado',
    StudentEnrollmentStatus::REPPROVED => 'Reprovado',
    StudentEnrollmentStatus::STUDYING => 'Cursando',
    StudentEnrollmentStatus::TRANSFERRED => 'Transferido',
    StudentEnrollmentStatus::RECLASSIFIED => 'Reclassificado',
    StudentEnrollmentStatus::ABANDONMENT => 'Abandono',
    StudentEnrollmentStatus::APPROVED_WITH_DEPENDENCY => 'Aprovado c/ dep.',
    StudentEnrollmentStatus::APPROVE_BY_COUNCIL => 'Apr. conselho',
    StudentEnrollmentStatus::DISAPPROVED_BY_FAULTS => 'Rep. faltas',
    StudentEnrollmentStatus::DECEASED => 'Óbito'
  }.freeze

  STANDING_STATUSES = [
    StudentEnrollmentStatus::TRANSFERRED,
    StudentEnrollmentStatus::RECLASSIFIED,
    StudentEnrollmentStatus::ABANDONMENT,
    StudentEnrollmentStatus::DECEASED,
    StudentEnrollmentStatus::APPROVE_BY_COUNCIL,
    StudentEnrollmentStatus::DISAPPROVED_BY_FAULTS
  ].freeze

  def self.label(student_enrollment:, classroom:, steps:, final_average:, final_recovery:, uses_conceptual: false, dependence: false)
    new(
      student_enrollment: student_enrollment,
      classroom: classroom,
      steps: steps,
      final_average: final_average,
      final_recovery: final_recovery,
      uses_conceptual: uses_conceptual,
      dependence: dependence
    ).label
  end

  def initialize(student_enrollment:, classroom:, steps:, final_average:, final_recovery:, uses_conceptual:, dependence:)
    @student_enrollment = student_enrollment
    @classroom = classroom
    @steps = Array(steps)
    @final_average = final_average
    @final_recovery = final_recovery
    @uses_conceptual = uses_conceptual
    @dependence = dependence
  end

  def label
    return 'Dependência' if @dependence
    return enrollment_label if standing? || @uses_conceptual
    return enrollment_label unless @final_average.is_a?(Numeric)
    return 'Cursando' if studying? && !result_ready?

    threshold = promotion_average
    return enrollment_label if threshold.blank?
    return 'Aprovado' unless @final_average.to_f < threshold.to_f
    return 'Em exame' if @final_recovery.blank? && recovery_open?

    'Reprovado'
  end

  private

  def standing?
    STANDING_STATUSES.include?(@student_enrollment.status.to_i)
  end

  def studying?
    @student_enrollment.status.to_i == StudentEnrollmentStatus::STUDYING
  end

  def result_ready?
    @final_recovery.present? || last_step_started?
  end

  def last_step_started?
    last_step = @steps.compact.max_by { |step| step.try(:step_number).to_i }
    return false if last_step.blank? || last_step.try(:start_at).blank?

    last_step.start_at.to_date <= Date.current
  end

  def recovery_open?
    rule = exam_rule
    rule.present? && rule.recovery_type.to_i != RecoveryTypes::DONT_USE
  end

  def promotion_average
    average = exam_rule.try(:average_for_promotion)
    return average.to_f if average.present? && average.to_f.positive?

    nil
  end

  def exam_rule
    ExamRuleFetcher.fetch(@classroom, @student_enrollment.student) || @classroom.try(:first_exam_rule)
  end

  def enrollment_label
    LABELS[@student_enrollment.status.to_i] || 'Cursando'
  end
end
