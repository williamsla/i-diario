class StudentsInFinalRecoveryFetcher
  CACHE_TTL = 5.minutes

  def initialize(ieducar_api_configuration = nil)
    @ieducar_api_configuration = ieducar_api_configuration
  end

  # A lista sai do diário. Etapa sem nota local usa a média do i-Educar
  # já gravada e, se o aluno entrou depois da etapa, consulta a API.
  # Dashboard e formulário leem o mesmo cache.
  def fetch(classroom_id, discipline_id)
    classroom = Classroom.find(classroom_id)
    discipline = Discipline.find(discipline_id)

    rows = Rails.cache.fetch(cache_key(classroom.id, discipline.id), expires_in: CACHE_TTL) do
      eligible_rows(classroom, discipline)
    end

    hydrate(rows)
  end

  private

  def eligible_rows(classroom, discipline)
    finder = StudentsInFinalRecoveryFromDiary.new(classroom, discipline)
    in_exam = finder.fetch
    promoted = FinalRecoveryYearAverage.new(classroom, discipline).without_promoted(in_exam)
    students = without_unreachable_recovery(finder, promoted)

    students.map do |student|
      {
        id: student_id_of(student),
        needed_score: needed_score_value(student)
      }
    end
  end

  def hydrate(rows)
    rows = Array(rows)
    return [] if rows.blank?

    students_by_id = Student.where(id: rows.map { |row| row[:id] || row['id'] }).index_by(&:id)

    rows.map do |row|
      student_id = row[:id] || row['id']
      student = students_by_id[student_id.to_i]
      next if student.blank?

      decorated = StudentInFinalRecoveryDecorator.new(student)
      decorated.needed_score = row[:needed_score] || row['needed_score']
      decorated
    end.compact.sort_by { |student| student.to_s.upcase }
  end

  def without_unreachable_recovery(finder, students)
    Array(students).reject { |student| finder.unreachable_recovery?(student_id_of(student)) }
  rescue StandardError => error
    Rails.logger.error(
      "Erro ao conferir se a recuperação ainda alcança a promoção: #{error.message}"
    )
    students
  end

  def student_id_of(student)
    record = student
    record = student.component if student.respond_to?(:component) && student.component.present?
    record.id
  end

  def needed_score_value(student)
    return student.needed_score_value if student.respond_to?(:needed_score_value)

    nil
  end

  def cache_key(classroom_id, discipline_id)
    [
      'final-recovery-eligible-students',
      Entity.current&.id,
      classroom_id,
      discipline_id,
      Rails.cache.read(PendingRecordsFinalRecoverySummary.classroom_version_key(classroom_id)).to_i,
      Rails.cache.read(PendingRecordsFinalRecoverySummary.global_version_key).to_i
    ]
  end
end
