# frozen_string_literal: true

# Média do ano usada para não apresentar recuperação final a quem já atingiu
# a média de promoção com notas que estão só no i-Educar.
#
# O exame da turma atual não vê a matrícula anterior. A etapa sem diário local
# entra com essa média. Ano inteiro lançado nesta turma continua na lista
# que o i-Educar devolveu.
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

    {
      score: calculator_for(student).calculate(classroom, discipline, step),
      source: :remote
    }
  end

  def calculator_for(student)
    @calculators ||= {}
    @calculators[student.id] ||= StudentAverageCalculator.new(student)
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
