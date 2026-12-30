# Situação da matrícula no conselho de classe.
# Transferência e as demais saídas continuam as da matrícula.
# Matrícula já reprovada permanece Reprovado, mesmo que uma disciplina
# isolada ainda não feche essa conta. Enquanto estiver cursando, a situação
# sai do diário: frequência e resultado do conjunto das disciplinas.
class ClassCouncilStudentSituation
  MINIMUM_FREQUENCY = 75.0

  LABEL_ABBREVIATIONS = {
    'Aprovado' => 'Apr',
    'Reprovado' => 'Rep',
    'Cursando' => 'Cur',
    'Transferido' => 'Trf',
    'Reclassificado' => 'Recl',
    'Abandono' => 'Aba',
    'Aprovado c/ dep.' => 'Dep',
    'Apr. conselho' => 'Ccl',
    'Rep. faltas' => 'Rf',
    'Óbito' => 'Ob',
    'Em exame' => 'Ex',
    'Remanejado' => 'Rem',
    'Dependência' => 'Dep'
  }.freeze

  STANDING_STATUSES = [
    StudentEnrollmentStatus::TRANSFERRED,
    StudentEnrollmentStatus::RECLASSIFIED,
    StudentEnrollmentStatus::ABANDONMENT,
    StudentEnrollmentStatus::DECEASED,
    StudentEnrollmentStatus::APPROVE_BY_COUNCIL,
    StudentEnrollmentStatus::DISAPPROVED_BY_FAULTS
  ].freeze

  CLOSED_STATUSES = [
    StudentEnrollmentStatus::APPROVED,
    StudentEnrollmentStatus::REPPROVED,
    StudentEnrollmentStatus::APPROVED_WITH_DEPENDENCY
  ].freeze

  def self.abbreviation(student_enrollment:, classroom:, steps:, disciplines:, step_score:, conceptual:, exam_rule:, recovery_score:, final_recovery:, dependence:, frequency_percentage: nil)
    new(
      student_enrollment: student_enrollment,
      classroom: classroom,
      steps: steps,
      disciplines: disciplines,
      step_score: step_score,
      conceptual: conceptual,
      exam_rule: exam_rule,
      recovery_score: recovery_score,
      final_recovery: final_recovery,
      dependence: dependence,
      frequency_percentage: frequency_percentage
    ).abbreviation
  end

  def initialize(student_enrollment:, classroom:, steps:, disciplines:, step_score:, conceptual:, exam_rule:, recovery_score:, final_recovery:, dependence:, frequency_percentage: nil)
    @student_enrollment = student_enrollment
    @classroom = classroom
    @steps = Array(steps)
    @disciplines = Array(disciplines)
    @step_score = step_score
    @conceptual = conceptual
    @exam_rule = exam_rule
    @recovery_score = recovery_score
    @final_recovery = final_recovery
    @dependence = dependence
    @frequency_percentage = frequency_percentage
  end

  def abbreviation
    LABEL_ABBREVIATIONS[label] || enrollment_abbreviation
  end

  def label
    return enrollment_label if standing?
    return 'Remanejado' if relocated_from_classroom?
    return enrollment_label if closed?
    return 'Cursando' unless last_step_started?
    return 'Rep. faltas' if frequency_below_minimum?

    labels = discipline_labels
    return enrollment_label if labels.blank?
    return 'Reprovado' if labels.include?('Reprovado')
    return 'Em exame' if labels.include?('Em exame')
    return 'Cursando' if labels.include?('Cursando')
    return 'Aprovado' if labels.all? { |item| item == 'Aprovado' }
    return 'Dependência' if labels.all? { |item| item == 'Dependência' }

    labels.first
  end

  private

  def standing?
    STANDING_STATUSES.include?(status_code)
  end

  def closed?
    CLOSED_STATUSES.include?(status_code)
  end

  def status_code
    @student_enrollment.status.to_i
  end

  def last_step_started?
    last_step = @steps.compact.max_by { |step| step.try(:step_number).to_i }
    return false if last_step.blank? || last_step.try(:start_at).blank?

    last_step.start_at.to_date <= Date.current
  end

  def frequency_below_minimum?
    return false if @frequency_percentage.nil?

    @frequency_percentage.to_f < MINIMUM_FREQUENCY
  end

  def discipline_labels
    @disciplines.map { |discipline| discipline_label(discipline) }.compact
  end

  def discipline_label(discipline)
    return if conceptual?(discipline)

    step_scores = step_scores_for(discipline)
    recoveries = recoveries_for(discipline)
    final_recovery = final_recovery_for(discipline)
    final_average = final_average_for(discipline, step_scores, recoveries, final_recovery)

    DiaryDisciplineSituation.label(
      student_enrollment: @student_enrollment,
      classroom: @classroom,
      steps: @steps,
      final_average: final_average,
      final_recovery: final_recovery,
      uses_conceptual: false,
      dependence: dependence?(discipline),
      step_scores: step_scores,
      step_recoveries: recoveries,
      discipline_id: discipline.id
    )
  end

  def step_scores_for(discipline)
    @steps.map { |step| @step_score.call(discipline, step) }
  end

  def recoveries_for(discipline)
    @steps.each_with_object({}) do |step, recoveries|
      recoveries[step.step_number] = @recovery_score.call(discipline, step)
    end
  end

  def final_average_for(discipline, step_scores, recoveries, final_recovery)
    return unless step_scores.any? { |score| score.is_a?(Numeric) }

    FinalAverageCalculator.new(
      classroom: @classroom,
      exam_rule: @exam_rule,
      step_scores: step_scores,
      step_recoveries: recoveries,
      final_recovery: final_recovery,
      student_id: @student_enrollment.student_id,
      discipline_id: discipline.id,
      steps: @steps
    ).final_average
  end

  def final_recovery_for(discipline)
    @final_recovery.call(discipline)
  end

  def conceptual?(discipline)
    @conceptual.call(discipline)
  end

  def dependence?(discipline)
    @dependence.call(discipline)
  end

  def enrollment_label
    DiaryDisciplineSituation::LABELS[status_code] || 'Cursando'
  end

  def enrollment_abbreviation
    LABEL_ABBREVIATIONS[enrollment_label] || '—'
  end

  def relocated_from_classroom?
    DiaryDisciplineSituation.label(
      student_enrollment: @student_enrollment,
      classroom: @classroom,
      steps: @steps,
      final_average: nil,
      final_recovery: nil
    ) == 'Remanejado'
  end
end
