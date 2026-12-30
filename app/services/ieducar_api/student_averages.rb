module IeducarApi
  class StudentAverages < Base
    # O i-Educar limita /api a 60 consultas por minuto no IP de origem.
    # Todos os workers do i-Diário saem pelo mesmo IP, então o intervalo
    # precisa ficar abaixo desse teto e ser compartilhado entre processos.
    THROTTLE = Mutex.new
    BASE_INTERVAL = 1.1
    MAX_INTERVAL = 2.0
    MAX_ATTEMPTS = 4
    CACHE_TTL = 10.minutes
    FAILURE_TTL = 2.minutes
    LOCK_TTL = 5.seconds
    LOCK_WAIT = 15
    FAILED = 'failed'

    class << self
      def next_request_at
        @next_request_at ||= Time.at(0)
      end

      def next_request_at=(value)
        @next_request_at = value
      end

      def interval
        @interval ||= BASE_INTERVAL
      end

      def interval=(value)
        @interval = value
      end

      def reset_throttle!
        @next_request_at = Time.at(0)
        @interval = BASE_INTERVAL
      end
    end

    def fetch(params = {})
      registration_id = params[:registration_id]
      discipline_id = params[:discipline_id]
      stage = params[:stage]

      raise ApiError, 'É necessário informar o registration_id' if registration_id.blank?
      raise ApiError, 'É necessário informar o discipline_id' if discipline_id.blank?
      raise ApiError, 'É necessário informar o stage (etapa)' if stage.blank?

      cache_key = score_cache_key(registration_id, discipline_id, stage, params[:school_class_id])
      cached = Rails.cache.read(cache_key)
      return cached unless cached.nil?

      endpoint = "#{url}/api/student-score"
      query_params = {
        access_key: access_key,
        secret_key: secret_key,
        registration_id: registration_id,
        discipline_id: discipline_id,
        stage: stage
      }
      query_params[:school_class_id] = params[:school_class_id] if params[:school_class_id].present?
      request_url = "#{endpoint}?#{query_params.to_query}"

      log_request(endpoint, registration_id, discipline_id, stage)

      result = request_score(endpoint, request_url)
      Rails.cache.write(cache_key, result, expires_in: CACHE_TTL)
      result
    end

    # Todas as etapas da disciplina, para o boletim não repetir uma chamada por etapa.
    # nil quando o endpoint ainda não existe nesta instalação do i-Educar.
    def fetch_by_discipline(params = {})
      registration_id = params[:registration_id]
      discipline_id = params[:discipline_id]

      raise ApiError, 'É necessário informar o registration_id' if registration_id.blank?
      raise ApiError, 'É necessário informar o discipline_id' if discipline_id.blank?

      cache_key = scores_cache_key(registration_id, discipline_id, params[:school_class_id])
      cached = Rails.cache.read(cache_key)
      return cached unless cached.nil?

      failure_key = scores_failure_cache_key(registration_id, discipline_id, params[:school_class_id])
      raise_cached_failure! if Rails.cache.read(failure_key) == FAILED

      bulk = registration_scores(params)
      if bulk
        records = bulk[discipline_id.to_s] || []
        Rails.cache.write(cache_key, records, expires_in: CACHE_TTL)
        Rails.cache.delete(failure_key)
        return records
      end

      endpoint = "#{url}/api/student-scores"
      query_params = {
        access_key: access_key,
        secret_key: secret_key,
        registration_id: registration_id,
        discipline_id: discipline_id
      }
      query_params[:school_class_id] = params[:school_class_id] if params[:school_class_id].present?
      request_url = "#{endpoint}?#{query_params.to_query}"

      log_request(endpoint, registration_id, discipline_id, 'todas')

      records = score_records(request_score(endpoint, request_url))
      Rails.cache.write(cache_key, records, expires_in: CACHE_TTL)
      Rails.cache.delete(failure_key)
      records
    rescue ApiError => error
      return nil if missing_scores_endpoint?(error)

      cache_server_failure(params, error)
      raise
    end

    private

    def log_request(endpoint, registration_id, discipline_id, stage)
      message = "GET #{endpoint} registration_id=#{registration_id} discipline_id=#{discipline_id} stage=#{stage}"
      Rails.logger.info(message)
      Sidekiq.logger.info(message)
    end

    def scores_cache_key(registration_id, discipline_id, school_class_id)
      [
        'ieducar-student-scores',
        Entity.current&.id,
        url,
        registration_id.to_s,
        discipline_id.to_s,
        school_class_id.to_s
      ]
    end

    def registration_scores_cache_key(registration_id, school_class_id)
      [
        'ieducar-student-scores-registration',
        Entity.current&.id,
        url,
        registration_id.to_s,
        school_class_id.to_s
      ]
    end

    def bulk_unsupported_cache_key
      ['ieducar-student-scores-bulk', Entity.current&.id, url]
    end

    # Uma consulta traz todas as disciplinas da matrícula. O i-Educar antigo
    # exige discipline_id; nesse caso a busca segue disciplina a disciplina.
    def registration_scores(params)
      return if Rails.cache.read(bulk_unsupported_cache_key) == FAILED

      registration_id = params[:registration_id]
      school_class_id = params[:school_class_id]
      cache_key = registration_scores_cache_key(registration_id, school_class_id)
      cached = Rails.cache.read(cache_key)
      return cached unless cached.nil?

      failure_key = registration_scores_cache_key(registration_id, school_class_id) + ['failed']
      raise_cached_failure! if Rails.cache.read(failure_key) == FAILED

      endpoint = "#{url}/api/student-scores"
      query_params = {
        access_key: access_key,
        secret_key: secret_key,
        registration_id: registration_id
      }
      query_params[:school_class_id] = school_class_id if school_class_id.present?
      request_url = "#{endpoint}?#{query_params.to_query}"

      log_request(endpoint, registration_id, 'todas', 'todas')

      scores = registration_score_map(request_score(endpoint, request_url))
      return unless scores

      Rails.cache.write(cache_key, scores, expires_in: CACHE_TTL)
      Rails.cache.delete(failure_key)
      scores.each do |discipline_id, records|
        Rails.cache.write(
          scores_cache_key(registration_id, discipline_id, school_class_id),
          records,
          expires_in: CACHE_TTL
        )
      end
      scores
    rescue ApiError => error
      if bulk_unavailable?(error)
        Rails.cache.write(bulk_unsupported_cache_key, FAILED, expires_in: CACHE_TTL)
        return
      end

      if server_failure?(error)
        Rails.cache.write(failure_key, FAILED, expires_in: FAILURE_TTL)
      end

      raise
    end

    def registration_score_map(result)
      return unless result.is_a?(Hash)

      data = result['data']
      return {} if data.blank?
      return unless data.is_a?(Array)

      first = data.first
      return unless first.is_a?(Hash) && (first.key?('stages') || first.key?('discipline_id'))

      data.each_with_object({}) do |item, hash|
        next unless item.is_a?(Hash)

        hash[item['discipline_id'].to_s] = Array(item['stages'])
      end
    end

    def bulk_unavailable?(error)
      message = error.message.to_s
      missing_scores_endpoint?(error) ||
        message.include?('422') ||
        message.include?('Unprocessable')
    end

    def scores_failure_cache_key(registration_id, discipline_id, school_class_id)
      scores_cache_key(registration_id, discipline_id, school_class_id) + ['failed']
    end

    def score_records(result)
      return [] unless result.is_a?(Hash)

      data = result['data']
      return data if data.is_a?(Array)
      return [data] if data.is_a?(Hash)

      []
    end

    def missing_scores_endpoint?(error)
      message = error.message.to_s
      message.include?('404') || message.include?('não encontrado')
    end

    def cache_server_failure(params, error)
      return unless server_failure?(error)

      Rails.cache.write(
        scores_failure_cache_key(params[:registration_id], params[:discipline_id], params[:school_class_id]),
        FAILED,
        expires_in: FAILURE_TTL
      )
    end

    def server_failure?(error)
      message = error.message.to_s
      message.include?('HTTP 500') || message.include?('InternalServerError')
    end

    def raise_cached_failure!
      raise ApiError, 'Erro ao acessar API do i-Educar. Erro: InternalServerError (HTTP 500)'
    end

    def score_cache_key(registration_id, discipline_id, stage, school_class_id)
      [
        'ieducar-student-score',
        Entity.current&.id,
        url,
        registration_id.to_s,
        discipline_id.to_s,
        stage.to_s,
        school_class_id.to_s
      ]
    end

    def request_score(endpoint, request_url)
      attempt = 0

      begin
        attempt += 1
        wait_turn
        response = RestClient::Request.execute(
          method: :get,
          url: request_url,
          read_timeout: 240,
          open_timeout: 30
        )

        JSON.parse(response)
      rescue SocketError, RestClient::ExceptionWithResponse => error
        if RETRY_NETWORK_ERRORS.any? { |network_error| error.message.to_s.include?(network_error) }
          raise NetworkException, error.message
        end

        if rate_limited?(error) && attempt < MAX_ATTEMPTS
          delay = retry_delay(error, attempt)
          Rails.logger.warn(
            "API i-Educar limitou consultas de nota (HTTP 429) em #{endpoint}. " \
            "Nova tentativa #{attempt} de #{MAX_ATTEMPTS - 1} em #{delay}s."
          )
          postpone_requests(delay)
          retry
        end

        raise api_error(endpoint, error)
      rescue StandardError => error
        Rails.logger.error "Erro inesperado ao buscar média do i-educar: #{error.message}"
        raise ApiError, error.message
      end
    end

    def rate_limited?(error)
      error.respond_to?(:http_code) && error.http_code.to_i == 429
    end

    def retry_delay(error, attempt)
      header = retry_after_seconds(error)
      return [[header, 30].min, 1].max if header

      [2**attempt, 8].min
    end

    def retry_after_seconds(error)
      return unless error.respond_to?(:response) && error.response.respond_to?(:headers)

      headers = error.response.headers || {}
      raw = headers[:retry_after] || headers['retry_after'] || headers['Retry-After']
      return if raw.blank?

      seconds = raw.to_i
      seconds.positive? ? seconds : nil
    end

    def wait_turn
      THROTTLE.synchronize do
        loop do
          delay = reserve_slot
          break if delay <= 0

          sleep(delay)
        end
      end
    end

    def postpone_requests(delay)
      THROTTLE.synchronize do
        with_shared_lock do
          self.class.interval = [current_interval * 2, MAX_INTERVAL].min
          write_interval(self.class.interval)
          postponed = Time.current.to_f + delay
          write_next_request_at(postponed) if postponed > current_next_request_at
        end
      end
    end

    def reserve_slot
      with_shared_lock do
        now = Time.current.to_f
        next_at = current_next_request_at
        if next_at > now
          next_at - now
        else
          write_next_request_at(now + current_interval)
          0
        end
      end
    end

    def current_next_request_at
      cached = read_throttle('next_request_at')
      return cached.to_f if cached.present?

      self.class.next_request_at.to_f
    end

    def current_interval
      cached = read_throttle('interval')
      return cached.to_f if cached.present?

      self.class.interval.to_f
    end

    def write_next_request_at(value)
      self.class.next_request_at = Time.at(value)
      write_throttle('next_request_at', value)
    end

    def write_interval(value)
      self.class.interval = value
      write_throttle('interval', value)
    end

    def read_throttle(suffix)
      return unless shared_throttle?

      Rails.cache.read(throttle_cache_key(suffix))
    end

    def write_throttle(suffix, value)
      return unless shared_throttle?

      Rails.cache.write(throttle_cache_key(suffix), value, expires_in: 2.minutes)
    end

    def throttle_cache_key(suffix)
      ['ieducar-student-scores-throttle', url, suffix]
    end

    def shared_throttle?
      Rails.cache.present? && !Rails.cache.is_a?(ActiveSupport::Cache::NullStore)
    end

    def with_shared_lock
      return yield unless shared_throttle?

      token = "#{Process.pid}-#{Thread.current.object_id}-#{rand(1_000_000)}"
      deadline = Time.current + LOCK_WAIT

      loop do
        if Rails.cache.write(throttle_cache_key('lock'), token, unless_exist: true, expires_in: LOCK_TTL)
          begin
            return yield
          ensure
            Rails.cache.delete(throttle_cache_key('lock')) if Rails.cache.read(throttle_cache_key('lock')) == token
          end
        end

        raise ApiError, 'Não foi possível reservar a consulta de nota no i-Educar.' if Time.current > deadline

        sleep(0.05)
      end
    end

    def api_error(endpoint, error)
      http_code = error.respond_to?(:http_code) ? error.http_code : 'N/A'
      error_class_name = error.class.name.split('::').last

      Rails.logger.error(
        "Erro ao acessar API i-Educar - URL: #{url}, Endpoint: #{endpoint}, " \
        "Erro: #{error_class_name}, HTTP: #{http_code}"
      )

      message = if http_code == 401
                  'Autenticação falhou (HTTP 401). Verifique se access_key e secret_key estão corretos.'
                elsif http_code == 404
                  "Endpoint não encontrado na API do i-Educar. Endpoint: #{endpoint}. Verifique se o recurso está disponível nesta versão da API."
                elsif http_code.to_i == 429
                  'A API do i-Educar limitou o número de consultas de nota (HTTP 429). Aguarde alguns instantes e tente novamente.'
                else
                  text = "Erro ao acessar API do i-Educar. URL: #{url}, Erro: #{error_class_name}"
                  text += " (HTTP #{http_code})" if http_code != 'N/A'
                  text += " - #{error.message}" if error.message.present?
                  text
                end

      ApiError.new(message)
    end
  end
end
