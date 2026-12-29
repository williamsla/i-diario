# frozen_string_literal: true

# Média do ano usada para não apresentar recuperação final a quem já atingiu
# a média de promoção com notas que estão só no i-Educar.
#
# A etapa sem diário local entra com a média já gravada. Se o aluno entrou
# depois do fim da etapa e essa média ainda não existe, consulta o i-Educar.
# Ano inteiro lançado nesta turma continua na lista do diário.
class FinalRecoveryYearAverage
  def initialize(classroom, discipline)
    @classroom = classroom
    @discipline = discipline
  end

  def without_promoted(students)
    Array(students).reject { |student| above_promotion?(student) }
  end

  def above_promotion?(student)
    student = underlying_student(student)
    return false if steps.blank?

    parts = steps.map { |step| step_part(student, step) }
    return false if parts.any? { |part| part[:score].blank? }
    return false if parts.all? { |part| part[:source] == :local }

    average = round_average(parts.sum { |part| part[:score].to_f } / parts.size)
    threshold = promotion_average_for(student)
    return false if threshold.blank? || threshold.to_f <= 0

    average.to_f >= threshold.to_f
  rescue StandardError => error
    Rails.logger.error(
      "Erro ao conferir a média anual do aluno #{student.try(:id)} na recuperação final: #{error.message}"
    )
    false
  end

  private

  attr_reader :classroom, :discipline

  def underlying_student(student)
    return student.component if student.respond_to?(:component) && student.component.present?

    student
  end

  def step_part(student, step)
    local = calculator_for(student).calculate(
      classroom,
      discipline,
      step,
      ieducar_fallback: false
    )
    return { score: local, source: :local } if local.present?

    stored = stored_ieducar_average(student, step)
    return { score: stored, source: :remote } unless stored.nil?

    # Sem média gravada, consulta o i-Educar só se o aluno entrou depois da etapa.
    return { score: nil, source: :remote } unless joined_classroom_after_step?(student, step)

    remote = calculator_for(student).calculate(
      classroom,
      discipline,
      step,
      ieducar_fallback: true
    )
    { score: remote, source: :remote }
  end

  def joined_classroom_after_step?(student, step)
    StudentEnrollmentClassroom.joined_classroom_after_step?(
      student_id: student.id,
      classroom_id: classroom.id,
      step: step
    )
  end

  def calculator_for(student)
    @calculators ||= {}
    @calculators[student.id] ||= StudentAverageCalculator.new(student)
  end

  def stored_ieducar_average(student, step)
    StudentStepAverage.ieducar_average(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step
    )
  end

  def round_average(score)
    rounded = ScoreRounder.new(classroom, RoundedAvaliations::NUMERICAL_EXAM, steps.last).round(score)
    rounded.nil? ? score : rounded
  end

  def promotion_average_for(student)
    rule = ExamRuleFetcher.fetch(classroom, student) || classroom.try(:first_exam_rule)
    rule&.average_for_promotion
  end

  def steps
    @steps ||= StepsFetcher.new(classroom).steps.to_a
  end
end
