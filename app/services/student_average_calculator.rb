class StudentAverageCalculator
  def initialize(student)
    @student = student
  end

  def calculate(classroom, discipline, step, ieducar_fallback: true, student_only: false)
    student_notes_query = StudentNotesQuery.new(
      student,
      discipline,
      classroom,
      step.start_at,
      step.end_at,
      student_only: student_only
    )
    @daily_note_students = student_notes_query.daily_note_students + student_notes_query.transfer_notes +
      student_notes_query.previous_enrollments_daily_note_students
    test_setting = test_setting(classroom, step)

    @recovery_lowest_note_in_step = student_notes_query.recovery_lowest_note_in_step(step)
    @recovery_diary_records = student_notes_query.recovery_diary_records

    # Sem nota local, a média da etapa já gravada a partir do i-Educar vale.
    # Só consulta a API quando essa média ainda não foi salva.
    if daily_note_students.blank? && recovery_diary_records.blank? && recovery_lowest_note_in_step.blank?
      return nil unless ieducar_fallback

      stored = stored_ieducar_average(classroom, discipline, step)
      return stored unless stored.nil?

      return fetch_average_from_ieducar(classroom, discipline, step)
    end

    result = calculate_average_by_settings(test_setting)

    # Se o cálculo local retornar nil/blank, usar a média já gravada.
    # A API só entra quando essa média ainda não foi salva.
    if result.blank?
      return nil unless ieducar_fallback

      stored = stored_ieducar_average(classroom, discipline, step)
      return stored unless stored.nil?

      return fetch_average_from_ieducar(classroom, discipline, step)
    end

    result = ComplementaryExamCalculator.new(
      [AffectedScoreTypes::STEP_AVERAGE, AffectedScoreTypes::BOTH],
      student.id,
      discipline.id,
      classroom.id,
      step
    ).calculate(result)

    ScoreRounder.new(classroom, RoundedAvaliations::NUMERICAL_EXAM, step).round(result)
  end

  private

  attr_accessor :student, :daily_note_students, :recovery_diary_records, :recovery_lowest_note_in_step

  def weight_sum
    avaliations = []

    daily_note_students.each do |daily_note_student|
      next if avaliation_exempted?(daily_note_student.daily_note.avaliation)

      avaliations << { value: daily_note_student.daily_note.avaliation.weight, avaliation_id: daily_note_student.daily_note.avaliation.id }
    end

    recovery_diary_records.each do |recovery_diary_record|
      next if avaliation_exempted?(recovery_diary_record.avaliation_recovery_diary_record.avaliation)

      avaliations << { value: recovery_diary_record.avaliation_recovery_diary_record.avaliation.weight, avaliation_id: recovery_diary_record.avaliation_recovery_diary_record.avaliation.id }
    end

    weights = extract_weight_avaliations(avaliations)

    weights.reduce(:+)
  end

  def score_sum
    avaliations = []
    @scores = []

    daily_note_students.each do |daily_note_student|
      next if avaliation_exempted?(daily_note_student.daily_note.avaliation)
      next if daily_note_student.note.blank? && daily_note_student.transfer_note.present?

      avaliations << { value: daily_note_student.recovered_note, avaliation_id: daily_note_student.daily_note.avaliation.id }
    end

    recovery_diary_records.each do |recovery_diary_record|
      next if avaliation_exempted?(recovery_diary_record.avaliation_recovery_diary_record.avaliation)

      recovery_student = recovery_diary_record.students.detect { |item| item.student_id == student.id }
      next unless recovery_student && recovery_student.score

      avaliations << {
        value: recovery_student.score,
        avaliation_id: recovery_diary_record.avaliation_recovery_diary_record.avaliation.id
      }
    end

    @scores = extract_note_avaliations(avaliations)
    multiplied_scores = @scores.map { |score| score * 100 }
    total = multiplied_scores.compact.sum
    total/100
  end

  def extract_weight_avaliations(avaliations)
    use_unique_avaliations(avaliations)
  end

  def extract_note_avaliations(avaliations)
    values = use_unique_avaliations(avaliations)

    if recovery_lowest_note_in_step.present?
      lowest_note = nil
      index_lowest_note = 0

      values.each_with_index do |value, index|
        lowest_note = value if lowest_note.nil?

        if value < lowest_note
          index_lowest_note = index
          lowest_note = value
        end
      end

      if recovery_lowest_note_in_step.score.present?
        if recovery_lowest_note_in_step.score > values[index_lowest_note]
          values[index_lowest_note] = recovery_lowest_note_in_step.score
        end
      end
    end

    values
  end

  def use_unique_avaliations(avaliations)
    values = []
    values << 0 if avaliations.blank?
    avaliations.uniq.group_by { |k, v| k[:avaliation_id] }.each do |avaliation|
      value = 0

      if avaliation.last.count > 1
        avaliation.last.each { |array| value = array[:value] if value < array[:value] }
      elsif avaliation.last.last[:value].present?
        value = avaliation.last.last[:value]
      end

      values << value
    end

    values
  end

  def avaliation_exempted?(avaliation)
    @exemption_query ||= StudentAvaliationExemptionQuery.new(student)
    @exemption_query.is_exempted(avaliation)
  end

  def test_setting(classroom, step)
    TestSettingFetcher.current(classroom, step)
  end

  def calculate_average_by_settings(test_setting)
    sum = score_sum
    return if sum.blank?

    weight_sum_value = test_setting.arithmetic_and_sum_calculation_type? ? weight_sum : nil

    ClassCouncilAverageCalculator.average_for(
      test_setting: test_setting,
      score_sum: sum,
      scores_count: @scores.size,
      weight_sum: weight_sum_value
    )
  end

  def enrolled_in_step?(classroom, step)
    return false unless step.respond_to?(:start_at) && step.respond_to?(:end_at)

    StudentEnrollmentClassroom.overlaps_classroom_period?(
      student_id: student.id,
      classroom_id: classroom.id,
      start_at: step.start_at,
      end_at: step.end_at
    )
  end

  def joined_classroom_after_step?(classroom, step)
    StudentEnrollmentClassroom.joined_classroom_after_step?(
      student_id: student.id,
      classroom_id: classroom.id,
      step: step
    )
  end

  def stored_ieducar_average(classroom, discipline, step)
    StudentStepAverage.ieducar_average(
      student: student,
      classroom: classroom,
      discipline: discipline,
      step: step
    )
  rescue StandardError => error
    Rails.logger.error "Erro ao ler média da etapa do aluno #{student.id}: #{error.message}"
    nil
  end

  def fetch_average_from_ieducar(classroom, discipline, step)
    # Quem cursou a etapa nesta turma fica com a nota do diário.
    # A API vale só para quem entrou depois que a etapa acabou.
    return nil unless joined_classroom_after_step?(classroom, step)

    ieducar_api_configuration = ReportQueryCache.fetch(:ieducar_api_configuration) do
      IeducarApiConfiguration.current
    end
    return nil if ieducar_api_configuration.blank?

    cache_key = [:ieducar_student_average, student.id, classroom.id, discipline.id, step.step_number]
    ReportQueryCache.fetch(cache_key) do
      fetcher = StudentAverageFromIeducarFetcher.new(ieducar_api_configuration)
      # Etapa cursada nesta turma usa só a matrícula daqui. Etapa anterior à
      # chegada busca a matrícula do mesmo ano em que a nota foi lançada.
      average = fetcher.fetch(
        student.id,
        classroom.id,
        discipline.id,
        step.step_number,
        include_previous_enrollments: !enrolled_in_step?(classroom, step)
      )
      if average.nil?
        nil
      else
        StudentStepAverage.keep_ieducar!(
          student: student,
          classroom: classroom,
          discipline: discipline,
          step: step,
          average: average
        )
      end
    end
  rescue StandardError => error
    Rails.logger.error "Erro ao buscar média do i-educar para aluno #{student.id}, turma #{classroom.id}, disciplina #{discipline.id}, etapa #{step.step_number}: #{error.message}"
    nil
  end
end
