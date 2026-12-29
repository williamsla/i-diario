class StudentsInFinalRecoveryFetcher
  def initialize(ieducar_api_configuration)
    @ieducar_api_configuration = ieducar_api_configuration
  end

  def fetch(classroom_id, discipline_id)
    classroom = Classroom.find(classroom_id)
    discipline = Discipline.find(discipline_id)

    in_exam = merge_students(
      students_from_ieducar(classroom, discipline),
      StudentsInFinalRecoveryFromDiary.new(classroom, discipline).fetch
    )

    promoted = FinalRecoveryYearAverage.new(classroom, discipline).without_promoted(in_exam)
    without_unreachable_recovery(classroom, discipline, promoted)
  end

  private

  def students_from_ieducar(classroom, discipline)
    result = api.fetch(
      classroom_api_code: classroom.api_code,
      discipline_api_code: discipline.api_code
    )

    api_students = result.is_a?(Hash) ? Array(result['alunos']) : []
    students_api_codes = api_students.map { |api_student| api_student['id'] }
    students = Student.where(api_code: students_api_codes).ordered

    students.map do |student|
      needed_score = api_students.find { |api_student|
        api_student['id'].to_s == student.api_code.to_s
      }.try(:[], 'nota_exame').to_f

      decorated_student = StudentInFinalRecoveryDecorator.new(student)
      decorated_student.needed_score = needed_score
      decorated_student
    end
  rescue StandardError => error
    Rails.logger.error(
      "Erro ao buscar alunos em exame no i-Educar da turma #{classroom.try(:id)}: #{error.message}"
    )
    []
  end

  def without_unreachable_recovery(classroom, discipline, students)
    finder = StudentsInFinalRecoveryFromDiary.new(classroom, discipline)
    Array(students).reject { |student| finder.unreachable_recovery?(student_id_of(student)) }
  rescue StandardError => error
    Rails.logger.error(
      "Erro ao conferir se a recuperação ainda alcança a promoção na turma #{classroom.try(:id)}: #{error.message}"
    )
    students
  end

  def merge_students(ieducar_students, diary_students)
    merged = {}

    Array(ieducar_students).each do |student|
      merged[student_id_of(student)] = student
    end

    Array(diary_students).each do |student|
      merged[student_id_of(student)] ||= student
    end

    merged.values.sort_by { |student| student.to_s.upcase }
  end

  def student_id_of(student)
    record = student
    record = student.component if student.respond_to?(:component) && student.component.present?
    record.id
  end

  def api
    IeducarApi::StudentsInFinalRecovery.new(@ieducar_api_configuration.to_api)
  end
end
