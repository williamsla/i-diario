class StudentDisciplineSituationFromIeducarFetcher
  # Saída da matrícula nesta escola. A situação do componente (Cursando, Aprovado)
  # não substitui a transferência registrada na matrícula da escola antiga.
  ENROLLMENT_EXIT_LABELS = {
    StudentEnrollmentStatus::TRANSFERRED => 'Transferido',
    StudentEnrollmentStatus::RECLASSIFIED => 'Reclassificado',
    StudentEnrollmentStatus::ABANDONMENT => 'Deixou de Frequentar',
    StudentEnrollmentStatus::DECEASED => 'Falecido'
  }.freeze

  def self.by_enrollment(classroom, discipline, enrollments = nil)
    new(classroom, discipline, enrollments).by_enrollment
  end

  def initialize(classroom, discipline, enrollments = nil)
    @classroom = classroom
    @discipline = discipline
    @enrollments = enrollments
  end

  def by_enrollment
    apply_enrollment_exit(remote_labels)
  end

  private

  attr_reader :classroom, :discipline, :enrollments

  def remote_labels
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

  def apply_enrollment_exit(labels)
    Array(enrollments).each do |enrollment|
      code = enrollment.api_code.to_s
      next if code.blank?

      exit_label = ENROLLMENT_EXIT_LABELS[enrollment.status.to_i]
      labels[code] = exit_label if exit_label.present?
    end

    labels
  end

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
