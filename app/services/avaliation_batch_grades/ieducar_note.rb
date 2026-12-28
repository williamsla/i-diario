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

    def concept_lookup_for_student(student:, classroom_enrollment_ids:, year:, discipline_api_code:, step_number:, classroom_code: nil, step: nil)
      return StudentAverageFromIeducarFetcher::Lookup.unknown if score_fetcher.blank?
      return StudentAverageFromIeducarFetcher::Lookup.unknown if student.blank? || discipline_api_code.blank? || step_number.blank?
      return StudentAverageFromIeducarFetcher::Lookup.unknown unless score_fetcher.respond_to?(:concept_lookup_from_enrollments)

      score_fetcher.concept_lookup_from_enrollments(
        enrollment_entries(student, classroom_enrollment_ids, year, classroom_code, step),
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

    def enrollment_entries(student, classroom_enrollment_ids, year, classroom_code, step = nil)
      cache_key = [
        student.id,
        Array(classroom_enrollment_ids).map(&:to_i).uniq.reject(&:zero?).sort,
        year.to_i,
        classroom_code.to_s,
        step.respond_to?(:step_number) ? step.step_number : nil,
        step.respond_to?(:start_at) ? step.start_at.to_s : nil,
        step.respond_to?(:end_at) ? step.end_at.to_s : nil
      ]
      @enrollment_entries_cache ||= {}
      return @enrollment_entries_cache[cache_key] if @enrollment_entries_cache.key?(cache_key)

      linked_ids = cache_key[1]
      linked = if linked_ids.present?
                 StudentEnrollment.where(id: linked_ids).includes(:student_enrollment_classrooms).to_a
               else
                 []
               end

      others = StudentEnrollment.by_student(student.id).by_year(year).includes(:student_enrollment_classrooms)
      others = others.where.not(id: linked.map(&:id)) if linked.present?

      ordered = linked.sort_by { |enrollment| -enrollment.id } + others.to_a.sort_by { |enrollment| -enrollment.id }
      ordered = ordered.uniq
      ordered = enrollments_for_step(ordered, step) if step.present?
      @enrollment_entries_cache[cache_key] = ordered.map { |enrollment| [enrollment, classroom_code_for(enrollment, classroom_code, step)] }
    end

    # Na etapa em que o aluno ainda não estava nesta turma, consulta a
    # enturmação que cruzou o período — em geral a escola anterior.
    def enrollments_for_step(enrollments, step)
      overlapping = enrollments.select { |enrollment| enrollment_overlaps_step?(enrollment, step) }
      overlapping.presence || enrollments
    end

    def classroom_code_for(enrollment, preferred_code, step = nil)
      links = classroom_links_for(enrollment)
      if step.present?
        overlap_codes = links.select { |link| link_overlaps_step?(link, step) }
                             .map { |link| link.classroom_code.presence }
                             .compact
        return overlap_codes.max_by { |code| code.to_i } if overlap_codes.present?
      end

      codes = links.map { |link| link.classroom_code.presence }.compact
      codes.find { |code| preferred_code.present? && code.to_s == preferred_code.to_s } ||
        codes.max_by { |code| code.to_i }
    end

    def classroom_links_for(enrollment)
      @classroom_links_by_enrollment_id ||= {}
      @classroom_links_by_enrollment_id[enrollment.id] ||= StudentEnrollmentClassroom.with_discarded.where(student_enrollment_id: enrollment.id).to_a
    end

    def enrollment_overlaps_step?(enrollment, step)
      classroom_links_for(enrollment).any? { |link| link_overlaps_step?(link, step) }
    end

    def link_overlaps_step?(link, step)
      return false if step.blank? || !step.respond_to?(:start_at) || !step.respond_to?(:end_at)

      joined = parse_date(link.joined_at)
      return false if joined.blank? || joined > step.end_at.to_date

      left = parse_date(link.left_at)
      return false if left.present? && left == joined

      left.blank? || left >= step.start_at.to_date
    end

    def parse_date(value)
      return if value.blank?

      value.to_date
    rescue ArgumentError, TypeError
      nil
    end
  end
end
