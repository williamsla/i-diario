class StudentDisciplineSituationFromIeducarFetcher
  def self.by_enrollment(classroom, discipline, _enrollments = nil)
    new(classroom, discipline).by_enrollment
  end

  def initialize(classroom, discipline)
    @classroom = classroom
    @discipline = discipline
  end

  def by_enrollment
    return {} if classroom.blank? || discipline.blank?
    return {} if classroom.api_code.blank? || discipline.api_code.blank?

    configuration = IeducarApiConfiguration.current
    return {} if configuration.blank? || configuration.url.blank?

    result = IeducarApi::StudentDisciplineSituations.new(configuration.to_api).fetch(
      school_class_id: classroom.api_code,
      discipline_id: discipline.api_code
    )
    index_situations(result)
  rescue IeducarApi::Base::ApiError, IeducarApi::Base::NetworkException, StandardError => error
    Rails.logger.error "Erro ao buscar situação da disciplina no i-educar: #{error.message}"
    {}
  end

  private

  attr_reader :classroom, :discipline

  def index_situations(result)
    records = result.is_a?(Hash) ? Array(result['data']) : []
    records.each_with_object({}) do |record, labels|
      next unless record.is_a?(Hash)

      code = record['registration_id'].to_s
      next if code.blank?

      labels[code] = record['situation'].to_s
    end
  end
end
