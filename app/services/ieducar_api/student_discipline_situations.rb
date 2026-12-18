module IeducarApi
  class StudentDisciplineSituations < Base
    CACHE_TTL = 10.minutes

    def fetch(params = {})
      school_class_id = params[:school_class_id]
      discipline_id = params[:discipline_id]

      raise ApiError, 'É necessário informar a turma' if school_class_id.blank?
      raise ApiError, 'É necessário informar a disciplina' if discipline_id.blank?

      cache_key = [
        'ieducar-discipline-situations-v2',
        Entity.current&.id,
        url,
        school_class_id.to_s,
        discipline_id.to_s
      ]
      cached = Rails.cache.read(cache_key)
      return cached unless cached.nil?

      endpoint = "#{url}/api/student-discipline-situations"
      query_params = {
        access_key: access_key,
        secret_key: secret_key,
        school_class_id: school_class_id,
        discipline_id: discipline_id
      }
      request_url = "#{endpoint}?#{query_params.to_query}"

      Rails.logger.info(
        "GET #{endpoint} school_class_id=#{school_class_id} discipline_id=#{discipline_id}"
      )

      result = request_situations(endpoint, request_url)
      Rails.cache.write(cache_key, result, expires_in: CACHE_TTL)
      result
    end

    private

    def request_situations(endpoint, request_url)
      response = RestClient::Request.execute(
        method: :get,
        url: request_url,
        read_timeout: 120,
        open_timeout: 30
      )

      JSON.parse(response)
    rescue SocketError, RestClient::ExceptionWithResponse => error
      if Base::RETRY_NETWORK_ERRORS.any? { |network_error| error.message.to_s.include?(network_error) }
        raise NetworkException, error.message
      end

      raise api_error(endpoint, error)
    rescue StandardError => error
      raise error if error.is_a?(ApiError) || error.is_a?(NetworkException)

      Rails.logger.error "Erro inesperado ao buscar situação da disciplina no i-educar: #{error.message}"
      raise ApiError, error.message
    end

    def api_error(endpoint, error)
      http_code = error.respond_to?(:http_code) ? error.http_code : 'N/A'
      Rails.logger.error(
        "Erro ao acessar API i-Educar - Endpoint: #{endpoint}, HTTP: #{http_code}"
      )

      message = if http_code == 401
                  'Autenticação falhou (HTTP 401). Verifique se access_key e secret_key estão corretos.'
                elsif http_code == 404
                  "Endpoint não encontrado na API do i-Educar. Endpoint: #{endpoint}."
                else
                  "Erro ao acessar API do i-Educar. Endpoint: #{endpoint} (HTTP #{http_code})"
                end

      ApiError.new(message)
    end
  end
end
