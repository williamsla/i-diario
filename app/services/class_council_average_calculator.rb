# Média numérica da etapa no conselho de classe.
# A conta é a mesma da coluna Etapa do relatório de avaliações numéricas:
# o tipo e o divisor vêm da configuração da etapa (TestSetting), não de uma
# quantidade fixa de avaliações.
class ClassCouncilAverageCalculator
  def initialize(student:, classroom:, discipline:, step:, student_only: false)
    @student = student
    @classroom = classroom
    @discipline = discipline
    @step = step
    @student_only = student_only
  end

  def calculate(allow_remote: true, fill_blank_from_ieducar: false)
    average = local_average
    return average unless average.nil?

    stored = stored_step_average
    return stored unless stored.nil?

    wants_remote = fill_blank_from_ieducar || allow_remote
    return unless wants_remote
    # A API só entra quando o aluno chegou nesta turma depois do fim da etapa.
    return unless joined_classroom_after_step?

    remote_average
  end

  def self.average_for(test_setting:, score_sum:, scores_count:, weight_sum:)
    if test_setting.sum_calculation_type?
      score_sum / test_setting.default_division_weight
    elsif test_setting.arithmetic_and_sum_calculation_type?
      return if weight_sum.blank?
      return if weight_sum.to_d <= 0

      # Somatório com pesos livres, normalizado para a escala 0..10.
      score_sum / (weight_sum / 10.to_d)
    else
      scores_count.zero? ? 0 : score_sum / scores_count
    end
  end

  private

  # Média da etapa gravada a partir do i-Educar, para quem não tem nota local.
  def stored_step_average
    StudentStepAverage.ieducar_average(
      student: @student,
      classroom: @classroom,
      discipline: @discipline,
      step: @step
    )
  rescue StandardError
    nil
  end

  def local_average
    StudentAverageCalculator.new(@student).calculate(
      @classroom,
      @discipline,
      @step,
      **calculator_options(ieducar_fallback: false)
    )
  end

  def remote_average
    StudentAverageCalculator.new(@student).calculate(
      @classroom,
      @discipline,
      @step,
      **calculator_options
    )
  end

  def calculator_options(extra = {})
    extra[:student_only] = true if @student_only
    extra
  end

  def joined_classroom_after_step?
    StudentEnrollmentClassroom.joined_classroom_after_step?(
      student_id: @student.id,
      classroom_id: @classroom.id,
      step: @step
    )
  end
end
