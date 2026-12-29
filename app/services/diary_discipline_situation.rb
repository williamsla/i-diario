# Situação da disciplina na impressão, calculada no diário.
# A média já sai da fórmula da regra. Transferência e as demais saídas
# continuam as da matrícula. Remanejamento vale na turma de origem.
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

  def self.label(student_enrollment:, classroom:, steps:, final_average:, final_recovery:, uses_conceptual: false, dependence: false, step_scores: nil, step_recoveries: {}, discipline_id: nil)
    new(
      student_enrollment: student_enrollment,
      classroom: classroom,
      steps: steps,
      final_average: final_average,
      final_recovery: final_recovery,
      uses_conceptual: uses_conceptual,
      dependence: dependence,
      step_scores: step_scores,
      step_recoveries: step_recoveries,
      discipline_id: discipline_id
    ).label
  end

  def initialize(student_enrollment:, classroom:, steps:, final_average:, final_recovery:, uses_conceptual:, dependence:, step_scores: nil, step_recoveries: {}, discipline_id: nil)
    @student_enrollment = student_enrollment
    @classroom = classroom
    @steps = Array(steps)
    @final_average = final_average
    @final_recovery = final_recovery
    @uses_conceptual = uses_conceptual
    @dependence = dependence
    @step_scores = step_scores
    @step_recoveries = step_recoveries || {}
    @discipline_id = discipline_id
  end

  def label
    return 'Dependência' if @dependence
    return enrollment_label if standing?
    return 'Remanejado' if relocated_from_classroom?
    return enrollment_label if @uses_conceptual
    return enrollment_label unless @final_average.is_a?(Numeric)
    return 'Cursando' if studying? && !result_ready?

    threshold = promotion_average
    return enrollment_label if threshold.blank?
    return 'Aprovado' unless @final_average.to_f < threshold.to_f
    return 'Em exame' if @final_recovery.blank? && recovery_open? && recovery_can_reach_promotion?(threshold)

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

  # Com a fórmula da recuperação, média 0 só vai a exame se ainda der para
  # alcançar a promoção com a nota máxima. Sem fórmula, mantém o exame.
  def recovery_can_reach_promotion?(threshold)
    return true if @step_scores.blank?

    rule = AverageFormulaResolver.ensure_for(exam_rule)
    return true if rule.blank? || rule.recovery_formula_expression.blank?

    best = FinalAverageCalculator.new(
      classroom: @classroom,
      exam_rule: rule,
      step_scores: @step_scores,
      step_recoveries: @step_recoveries,
      final_recovery: maximum_recovery_score(rule),
      student_id: @student_enrollment.student_id,
      discipline_id: @discipline_id,
      steps: @steps
    ).final_average
    return true if best.nil?

    best.to_f >= threshold.to_f
  end

  def maximum_recovery_score(rule)
    maximum = rule.try(:final_recovery_maximum_score).to_f
    maximum.positive? ? maximum : 10.0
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

  # A matrícula da escola pode continuar Aprovado depois do remanejamento.
  # Na turma de origem o aluno saiu e entrou em outra turma.
  def relocated_from_classroom?
    return false if current_classroom_id.blank? || @student_enrollment.blank?

    links = enrollment_classroom_links
    origin_links = links.select { |link| link_classroom_id(link) == current_classroom_id }
    return false if origin_links.blank?

    latest_origin = origin_links.max_by { |link| [date_or_epoch(link.joined_at), link.id.to_i] }
    origin_joined = parse_date(latest_origin.joined_at)
    origin_left = parse_date(latest_origin.left_at)

    later_destinations = links.select { |link|
      other_id = link_classroom_id(link)
      next false if other_id.blank? || other_id == current_classroom_id

      dest_joined = parse_date(link.joined_at)
      origin_joined.blank? || dest_joined.blank? || dest_joined >= origin_joined
    }
    return false if later_destinations.blank?
    return true if origin_left.present?

    later_destinations.any? { |link|
      dest_joined = parse_date(link.joined_at)
      dest_joined.present? && origin_joined.present? && dest_joined > origin_joined
    }
  end

  def enrollment_classroom_links
    @enrollment_classroom_links ||= StudentEnrollmentClassroom
      .where(student_enrollment_id: @student_enrollment.id)
      .includes(:classrooms_grade)
      .to_a
  end

  def link_classroom_id(link)
    classroom_id = link.classrooms_grade.try(:classroom_id)
    return classroom_id if classroom_id.present?
    return if link.classroom_code.blank?

    Classroom.where(api_code: link.classroom_code).limit(1).pluck(:id).first
  end

  def current_classroom_id
    return @classroom.id if @classroom.respond_to?(:id)

    @classroom.to_i if @classroom.present?
  end

  def parse_date(value)
    return if value.blank?

    value.to_date
  rescue ArgumentError, TypeError
    nil
  end

  def date_or_epoch(value)
    parse_date(value) || Date.new(1, 1, 1)
  end
end
