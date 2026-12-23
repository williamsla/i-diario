# Situação da disciplina depois que a recuperação final já foi lançada.
# A média final sai da fórmula da regra. Transferência e as demais saídas
# continuam as da matrícula.
class FinalRecoverySituation
  STANDING_STATUSES = [
    StudentEnrollmentStatus::TRANSFERRED,
    StudentEnrollmentStatus::RECLASSIFIED,
    StudentEnrollmentStatus::ABANDONMENT,
    StudentEnrollmentStatus::DECEASED,
    StudentEnrollmentStatus::APPROVE_BY_COUNCIL,
    StudentEnrollmentStatus::DISAPPROVED_BY_FAULTS
  ].freeze

  STANDING_LABELS = [
    'Transferido',
    'Reclassificado',
    'Deixou de Frequentar',
    'Abandono',
    'Falecido',
    'Óbito',
    'Apr. conselho',
    'Aprovado pelo conselho',
    'Rep. faltas',
    'Reprovado por faltas',
    'Dependência'
  ].freeze

  def self.after_recovery(current_label:, student_enrollment:, classroom:, final_average:, final_recovery:, uses_conceptual: false)
    new(
      current_label: current_label,
      student_enrollment: student_enrollment,
      classroom: classroom,
      final_average: final_average,
      final_recovery: final_recovery,
      uses_conceptual: uses_conceptual
    ).after_recovery
  end

  def initialize(current_label:, student_enrollment:, classroom:, final_average:, final_recovery:, uses_conceptual: false)
    @current_label = current_label.to_s
    @student_enrollment = student_enrollment
    @classroom = classroom
    @final_average = final_average
    @final_recovery = final_recovery
    @uses_conceptual = uses_conceptual
  end

  def after_recovery
    return @current_label if @uses_conceptual
    return @current_label if standing?
    return @current_label if @final_recovery.blank?
    return @current_label unless @final_average.is_a?(Numeric)

    threshold = promotion_average
    return @current_label if threshold.blank?

    @final_average.to_f < threshold.to_f ? 'Reprovado' : 'Aprovado'
  end

  private

  def standing?
    return true if STANDING_STATUSES.include?(@student_enrollment.status.to_i)

    STANDING_LABELS.any? { |label| @current_label.casecmp(label).zero? }
  end

  def promotion_average
    rule = ExamRuleFetcher.fetch(@classroom, @student_enrollment.student) || @classroom.try(:first_exam_rule)
    average = rule.try(:average_for_promotion)
    return average.to_f if average.present? && average.to_f.positive?

    nil
  end
end
