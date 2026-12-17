# frozen_string_literal: true

module AvaliationBatchGrades
  # Nota da etapa já lançada no i-Educar para um aluno que não está enturmado.
  # A matrícula desta turma vem primeiro, mesmo inativa. Sem nota nela, usa
  # outra matrícula do aluno no mesmo ano.
  class IeducarNote
    def initialize(fetcher: :default)
      @fetcher = fetcher
    end

    def for_student(student:, classroom_enrollment_ids:, year:, discipline_api_code:, step_number:, classroom_code: nil)
      return if score_fetcher.blank?
      return if student.blank? || discipline_api_code.blank? || step_number.blank?

      score_fetcher.fetch_from_enrollments(
        enrollment_entries(student, classroom_enrollment_ids, year, classroom_code),
        discipline_api_code,
        step_number
      )
    end

    def lookup_for_student(student:, classroom_enrollment_ids:, year:, discipline_api_code:, step_number:, classroom_code: nil)
      return StudentAverageFromIeducarFetcher::Lookup.unknown if score_fetcher.blank?
      return StudentAverageFromIeducarFetcher::Lookup.unknown if student.blank? || discipline_api_code.blank? || step_number.blank?

      entries = enrollment_entries(student, classroom_enrollment_ids, year, classroom_code)
      if score_fetcher.respond_to?(:lookup_from_enrollments)
        score_fetcher.lookup_from_enrollments(entries, discipline_api_code, step_number)
      else
        score = score_fetcher.fetch_from_enrollments(entries, discipline_api_code, step_number)
        score.present? ? StudentAverageFromIeducarFetcher::Lookup.found(score) : StudentAverageFromIeducarFetcher::Lookup.unknown
      end
    end

    def concept_lookup_for_student(student:, classroom_enrollment_ids:, year:, discipline_api_code:, step_number:, classroom_code: nil)
      return StudentAverageFromIeducarFetcher::Lookup.unknown if score_fetcher.blank?
      return StudentAverageFromIeducarFetcher::Lookup.unknown if student.blank? || discipline_api_code.blank? || step_number.blank?
      return StudentAverageFromIeducarFetcher::Lookup.unknown unless score_fetcher.respond_to?(:concept_lookup_from_enrollments)

      score_fetcher.concept_lookup_from_enrollments(
        enrollment_entries(student, classroom_enrollment_ids, year, classroom_code),
        discipline_api_code,
        step_number
      )
    end

    private

    def score_fetcher
      return @resolved_fetcher if defined?(@resolved_fetcher)

      @resolved_fetcher = if @fetcher == :default
                            configuration = IeducarApiConfiguration.current
                            configuration.present? ? StudentAverageFromIeducarFetcher.new(configuration) : nil
                          else
                            @fetcher
                          end
    end

    def enrollment_entries(student, classroom_enrollment_ids, year, classroom_code)
      linked_ids = Array(classroom_enrollment_ids).map(&:to_i).uniq.reject(&:zero?)
      linked = if linked_ids.present?
                 StudentEnrollment.where(id: linked_ids).includes(:student_enrollment_classrooms).to_a
               else
                 []
               end

      others = StudentEnrollment.by_student(student.id).by_year(year).includes(:student_enrollment_classrooms)
      others = others.where.not(id: linked.map(&:id)) if linked.present?

      ordered = linked.sort_by { |enrollment| -enrollment.id } + others.to_a.sort_by { |enrollment| -enrollment.id }
      ordered.uniq.map { |enrollment| [enrollment, classroom_code_for(enrollment, classroom_code)] }
    end

    def classroom_code_for(enrollment, preferred_code)
      codes = enrollment.student_enrollment_classrooms.map { |link| link.classroom_code.presence }.compact
      codes.find { |code| preferred_code.present? && code.to_s == preferred_code.to_s } ||
        codes.max_by { |code| code.to_i }
    end
  end
end
