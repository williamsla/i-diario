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

    return remote_average if fill_blank_from_ieducar
    return unless allow_remote
    # Diário nesta turma não bloqueia etapa que o aluno não cursou aqui.
    # A média dessa etapa está no i-Educar.
    return if diary_in_classroom? && enrolled_in_step?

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

  def enrolled_in_step?
    return true unless @step.respond_to?(:start_at) && @step.respond_to?(:end_at)

    StudentEnrollmentClassroom.overlaps_classroom_period?(
      student_id: @student.id,
      classroom_id: @classroom.id,
      start_at: @step.start_at,
      end_at: @step.end_at
    )
  end

  # Aluno que já tem diário nesta turma não recebe nota de outra origem
  # numa etapa que ele cursou aqui e o professor deixou sem avaliação.
  def diary_in_classroom?
    student_id = @student.id
    classroom_id = @classroom.id

    DailyNoteStudent.by_student_id(student_id).by_classroom_id(classroom_id).where.not(note: nil).exists? ||
      ConceptualExam.by_student_id(student_id).by_classroom_id(classroom_id)
        .joins(:conceptual_exam_values)
        .where.not(conceptual_exam_values: { value: nil })
        .exists? ||
      RecoveryDiaryRecordStudent.joins(:recovery_diary_record)
        .where(student_id: student_id, recovery_diary_records: { classroom_id: classroom_id })
        .where.not(score: nil)
        .exists?
  end
end
