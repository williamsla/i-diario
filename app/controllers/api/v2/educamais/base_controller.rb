# frozen_string_literal: true

module Api
  module V2
    module Educamais
      class BaseController < ActionController::Base
        include Pundit

        protect_from_forgery with: :null_session

        before_action :authenticate_educamais_jwt!
        around_action :handle_customer
        around_action :set_user_current

        rescue_from Pundit::NotAuthorizedError, with: :render_forbidden
        rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

        private

        attr_reader :jwt_claims

        def authenticate_educamais_jwt!
          secret = EducaMais::Config.jwt_secret
          if secret.blank?
            return render json: { error: 'Educa+ não configurado' }, status: :service_unavailable
          end

          token = bearer_token
          @jwt_claims = EducaMais::JwtToken.decode(token, secret: secret)
          return if @jwt_claims.present?

          render json: { error: 'Token inválido ou expirado' }, status: :unauthorized
        end

        def bearer_token
          auth = request.headers['Authorization'].to_s
          if auth.start_with?('Bearer ')
            return auth.sub(/\ABearer /, '').strip
          end

          request.headers['token'].presence
        end

        def current_user
          @current_user ||= User.find_by(id: jwt_claims[:sub])
          return @current_user if @current_user.present?

          raise ActiveRecord::RecordNotFound, 'Usuário não encontrado'
        end

        def current_unity
          @current_unity ||= resolve_current_unity
        end

        def resolve_current_unity
          requested = educamais_unity_header
          if requested.positive?
            ensure_unity_access!(requested)
            unity = Unity.find_by(id: requested)
            return unity if unity.present?

            raise ActiveRecord::RecordNotFound, 'Escola não encontrada'
          end

          # Sem troca explícita no Educa+, a escola do perfil no diário prevalece
          # (o unity_id do JWT pode estar desatualizado).
          unity = current_user.current_unity
          return unity if unity.present?

          Unity.find_by(id: jwt_claims[:unity_id])
        end

        def educamais_unity_header
          request.headers['X-Educamais-Unity'].to_s.strip.to_i
        end

        def current_school_year
          jwt_claims[:school_year] || current_user.current_school_year || Date.current.year
        end

        def set_user_current
          User.current = current_user
          yield
        ensure
          User.current = nil
        end

        def handle_customer
          entity = Entity.find(jwt_claims[:entity_id])
          entity.using_connection { yield }
        ensure
          Entity.current = nil
        end

        def render_forbidden
          render json: { error: 'Não autorizado' }, status: :forbidden
        end

        def render_not_found
          render json: { error: 'Não encontrado' }, status: :not_found
        end

        # Array JSON sem raiz — evita { grades: [...] } do ActiveModel::Serializers.
        def render_educamais_json(payload)
          render plain: payload.to_json, content_type: 'application/json'
        end

        # CurrentProfile#unities devolve Relation para administrador e Array
        # ([unity]) para coordenador/professor. Esta API precisa de Relation
        # (.ordered / .where) — senão estoura NoMethodError (500).
        # Coordenador: incluir unity_id do JWT — current_unity no User pode estar
        # em branco na API, enquanto context() já cai no JWT e funciona.
        def scoped_unities
          profile = CurrentProfile.new(current_user)
          return Unity.ordered if administrator_access?(profile)

          Unity.where(id: allowed_unity_ids(profile)).ordered
        end

        def administrator_access?(profile = nil)
          profile ||= CurrentProfile.new(current_user)
          profile.user_role&.role_administrator? ||
            current_user.admin? ||
            current_user.administrator?
        rescue StandardError
          current_user.admin?
        end

        def jwt_unity_id
          jwt_claims[:unity_id].to_i
        end

        def allowed_unity_ids(profile = nil)
          ids = [jwt_unity_id, current_user.current_unity_id.to_i]
          begin
            ids << current_user.current_user_role.try(:unity_id).to_i
            ids.concat(current_user.user_roles.filter_map { |user_role| user_role.unity_id.to_i })
            profile ||= CurrentProfile.new(current_user)
            ids.concat(unity_ids_from(profile.unities))
          rescue StandardError => e
            Rails.logger.warn("[educamais] allowed_unity_ids: #{e.class}: #{e.message}")
          end
          ids.select(&:positive?).uniq
        end

        def unity_ids_from(records)
          Array(records).filter_map do |record|
            if record.respond_to?(:id)
              record.id
            elsif record.is_a?(Hash)
              record[:id] || record['id']
            end
          end
        end

        def ensure_unity_access!(unity_id)
          uid = unity_id.to_i
          return if uid.positive? && jwt_unity_id.positive? && uid == jwt_unity_id
          return if administrator_access?
          return if uid.positive? && allowed_unity_ids.include?(uid)

          raise Pundit::NotAuthorizedError
        end
      end
    end
  end
end
